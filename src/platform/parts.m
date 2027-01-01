// Runs the model that tells the parts of people apart with MPSGraph. It is a small vision
// transformer in the format of TensorFlow Lite. That file lists its steps, and there are only
// eleven kinds of them, so they are built one by one as it says.
#import <Metal/Metal.h>
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>
#import "network.h"
#import "weights.h"

struct FcPartFinder {
    void *graph, *input, *output, *queue, *in, *out; // retained
};

// ---- the file, which is a FlatBuffer. Its sum was checked, so nothing in it is a surprise,
// but what points outside is still taken for missing.

typedef struct {
    const uint8_t *file;
    size_t size, at; // `at` is 0 for what isn't there
} Table;

static uint32_t word(Table t, size_t at) {
    uint32_t v = 0;
    if (at + 4 <= t.size) memcpy(&v, t.file + at, 4);
    return v;
}

// Where a field of a table is, or 0.
static size_t entry(Table t, int field) {
    if (!t.at) return 0;
    const size_t names = t.at - (size_t)(int32_t)word(t, t.at), at = names + 4 + 2 * (size_t)field;
    uint16_t size, offset;
    if (names + 2 > t.size) return 0;
    memcpy(&size, t.file + names, 2);
    if (4 + 2 * (size_t)field >= size || at + 2 > t.size) return 0;
    memcpy(&offset, t.file + at, 2);
    return offset ? t.at + offset : 0;
}

static size_t follow(Table t, size_t at) { return at ? at + word(t, at) : 0; }
static int byte_at(Table t, int field) {
    const size_t at = entry(t, field);
    return at && at < t.size ? (int8_t)t.file[at] : 0;
}
static int32_t int_at(Table t, int field) {
    const size_t at = entry(t, field);
    return at ? (int32_t)word(t, at) : 0;
}
static Table table(Table t, int field) { return (Table){t.file, t.size, follow(t, entry(t, field))}; }
static uint32_t count(Table t, int field) { return word(t, follow(t, entry(t, field)) ?: t.size); }
static int32_t number(Table t, int field, uint32_t i) {
    return i < count(t, field) ? (int32_t)word(t, follow(t, entry(t, field)) + 4 + 4 * (size_t)i) : -1;
}
static Table item(Table t, int field, uint32_t i) {
    return (Table){t.file, t.size, i < count(t, field) ? follow(t, follow(t, entry(t, field)) + 4 + 4 * (size_t)i) : 0};
}

// ---- the network

enum { kAdd = 0, kConv = 3, kDepthwise = 4, kMul = 18, kReshape = 22, kBilinear = 23, kSoftmax = 25, kTranspose = 39, kTransposeConv = 67, kSum = 74, kNearest = 97 };

@interface PartFinder : NSObject
@property(nonatomic) MPSGraph *graph;
@property(nonatomic) NSMutableDictionary<NSNumber *, MPSGraphTensor *> *made;
@property(nonatomic) Table model, steps;
@property(nonatomic) bool missing; // something isn't as it should be
@end

@implementation PartFinder

- (NSArray<NSNumber *> *)shape:(int)i {
    Table t = item(_steps, 0, (uint32_t)i);
    NSMutableArray<NSNumber *> *out = [NSMutableArray new];
    for (uint32_t k = 0; k < count(t, 0); k++) [out addObject:@(number(t, 0, k))];
    return out;
}

// The numbers that are in the file. Nil for what is worked out.
- (NSData *)data:(int)i {
    Table t = item(_steps, 0, (uint32_t)i), b = item(_model, 4, (uint32_t)int_at(t, 2));
    const uint32_t size = b.at ? count(b, 0) : 0;
    size_t wanted = 4;
    for (NSNumber *n in [self shape:i]) wanted *= n.unsignedIntegerValue;
    const size_t at = follow(b, entry(b, 0)) + 4;
    if (!size || size != wanted || at + size > b.size) return nil;
    return [NSData dataWithBytes:b.file + at length:size];
}

- (NSArray<NSNumber *> *)numbers:(int)i {
    NSData *data = [self data:i];
    NSMutableArray<NSNumber *> *out = [NSMutableArray new];
    for (NSUInteger k = 0; k < data.length / 4; k++) [out addObject:@(((const int32_t *)data.bytes)[k])];
    return out;
}

- (MPSGraphTensor *)tensor:(int)i {
    MPSGraphTensor *t = _made[@(i)];
    if (t) return t;
    NSData *data = [self data:i];
    if (!data) {
        _missing = true;
        return [_graph constantWithScalar:0 shape:@[ @1 ] dataType:MPSDataTypeFloat32];
    }
    return _made[@(i)] = [_graph constantWithData:data shape:[self shape:i] dataType:MPSDataTypeFloat32];
}

- (MPSGraphTensor *)bend:(MPSGraphTensor *)x by:(int)how {
    if (how == 0) return x;
    x = [_graph reLUWithTensor:x name:nil];
    if (how == 1) return x;
    if (how != 3) _missing = true;
    return [_graph minimumWithPrimaryTensor:x secondaryTensor:[_graph constantWithScalar:6 dataType:MPSDataTypeFloat32] name:nil];
}

- (void)step:(Table)step kind:(int)kind {
    const int a = number(step, 1, 0), b = number(step, 1, 1), c = number(step, 1, 2), to = number(step, 2, 0);
    Table o = table(step, 4);
    NSArray<NSNumber *> *shape = [self shape:to];
    MPSGraphTensor *x;
    switch (kind) {
        case kAdd: x = [self bend:[_graph additionWithPrimaryTensor:[self tensor:a] secondaryTensor:[self tensor:b] name:nil] by:byte_at(o, 0)]; break;
        case kMul: x = [self bend:[_graph multiplicationWithPrimaryTensor:[self tensor:a] secondaryTensor:[self tensor:b] name:nil] by:byte_at(o, 0)]; break;
        case kReshape: x = [_graph reshapeTensor:[self tensor:a] withShape:shape name:nil]; break;
        case kTranspose: x = [_graph transposeTensor:[self tensor:a] permutation:[self numbers:b] name:nil]; break;
        case kSoftmax: x = [_graph softMaxWithTensor:[self tensor:a] axis:-1 name:nil]; break; // all of them with a beta of 1
        case kSum: x = [_graph reductionSumWithTensor:[self tensor:a] axes:[self numbers:b] name:nil]; break;
        case kBilinear:
        case kNearest:
            x = [_graph resizeTensor:[self tensor:a] size:@[ shape[1], shape[2] ] mode:kind == kBilinear ? MPSGraphResizeBilinear : MPSGraphResizeNearest centerResult:YES alignCorners:NO layout:MPSGraphTensorNamedDataLayoutNHWC name:nil];
            break;
        case kConv:
        case kDepthwise: {
            const bool each = kind == kDepthwise;
            const int across = each ? int_at(o, 5) : int_at(o, 4), down = each ? int_at(o, 6) : int_at(o, 5);
            // One kernel for each channel is stored with the channels last.
            MPSGraphTensor *w = [_graph transposeTensor:[self tensor:b] permutation:each ? @[ @3, @0, @1, @2 ] : @[ @0, @3, @1, @2 ] name:nil];
            MPSGraphConvolution2DOpDescriptor *how = [MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:(NSUInteger)int_at(o, 1) strideInY:(NSUInteger)int_at(o, 2)
                dilationRateInX:(NSUInteger)(across ?: 1) dilationRateInY:(NSUInteger)(down ?: 1) groups:each ? shape[3].unsignedIntegerValue : 1
                paddingStyle:byte_at(o, 0) == 0 ? MPSGraphPaddingStyleTF_SAME : MPSGraphPaddingStyleTF_VALID
                dataLayout:MPSGraphTensorNamedDataLayoutNHWC weightsLayout:MPSGraphTensorNamedDataLayoutOIHW];
            x = [_graph convolution2DWithSourceTensor:[self tensor:a] weightsTensor:w descriptor:how name:nil];
            x = [self bend:[_graph additionWithPrimaryTensor:x secondaryTensor:[self tensor:c] name:nil] by:byte_at(o, each ? 4 : 3)];
            break;
        }
        case kTransposeConv: {
            MPSGraphTensor *w = [_graph transposeTensor:[self tensor:b] permutation:@[ @3, @0, @1, @2 ] name:nil];
            MPSGraphConvolution2DOpDescriptor *how = [MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:(NSUInteger)int_at(o, 1) strideInY:(NSUInteger)int_at(o, 2) dilationRateInX:1 dilationRateInY:1 groups:1
                paddingStyle:MPSGraphPaddingStyleTF_VALID dataLayout:MPSGraphTensorNamedDataLayoutNHWC weightsLayout:MPSGraphTensorNamedDataLayoutOIHW];
            x = [_graph convolutionTranspose2DWithSourceTensor:[self tensor:c] weightsTensor:w outputShape:shape descriptor:how name:nil];
            x = [self bend:[_graph additionWithPrimaryTensor:x secondaryTensor:[self tensor:number(step, 1, 3)] name:nil] by:byte_at(o, 3)];
            break;
        }
        default: _missing = true; return;
    }
    _made[@(to)] = x;
}

- (MPSGraphTensor *)network:(MPSGraphTensor *)input {
    _steps = item(_model, 2, 0);
    // It wants -1 to 1.
    MPSGraphTensor *two = [_graph constantWithScalar:2 dataType:MPSDataTypeFloat32], *one = [_graph constantWithScalar:1 dataType:MPSDataTypeFloat32];
    _made[@(number(_steps, 1, 0))] = [_graph subtractionWithPrimaryTensor:[_graph multiplicationWithPrimaryTensor:input secondaryTensor:two name:nil] secondaryTensor:one name:nil];
    for (uint32_t i = 0; i < count(_steps, 3) && !_missing; i++) {
        Table step = item(_steps, 3, i), code = item(_model, 1, (uint32_t)int_at(step, 0));
        [self step:step kind:MAX(byte_at(code, 0), int_at(code, 3))];
    }
    MPSGraphTensor *out = _made[@(number(_steps, 2, 0))];
    if (!out) _missing = true;
    return _missing ? nil : [_graph softMaxWithTensor:out axis:-1 name:nil];
}

@end

static const size_t kPixels = (size_t)FC_PARTS_SIDE * FC_PARTS_SIDE;

static NSArray<NSNumber *> *shape_of(int channels) { return @[ @1, @FC_PARTS_SIDE, @FC_PARTS_SIDE, @(channels) ]; }

FcPartFinder *fc_parts_open(int model, const char *path) {
    @autoreleasepool {
        NSData *file = fc_model_read(model, path);
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device || file.length < 8) return NULL;
        PartFinder *b = [PartFinder new];
        b.graph = [MPSGraph new];
        b.made = [NSMutableDictionary new];
        Table whole = {file.bytes, file.length, 0};
        whole.at = word(whole, 0);
        b.model = whole;
        MPSGraphTensor *input = [b.graph placeholderWithShape:shape_of(3) dataType:MPSDataTypeFloat32 name:nil];
        MPSGraphTensor *output = [b network:input];
        if (!output || ![output.shape isEqualToArray:shape_of(FC_PARTS)]) return NULL;
        id<MTLBuffer> in = [device newBufferWithLength:3 * kPixels * sizeof(float) options:MTLResourceStorageModeShared];
        id<MTLBuffer> out = [device newBufferWithLength:FC_PARTS * kPixels * sizeof(float) options:MTLResourceStorageModeShared];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        FcPartFinder *n = in && out && queue ? calloc(1, sizeof *n) : NULL;
        if (!n) return NULL;
        n->graph = (void *)CFBridgingRetain(b.graph);
        n->input = (void *)CFBridgingRetain(input);
        n->output = (void *)CFBridgingRetain(output);
        n->queue = (void *)CFBridgingRetain(queue);
        n->in = (void *)CFBridgingRetain(in);
        n->out = (void *)CFBridgingRetain(out);
        return n;
    }
}

bool fc_parts_run(FcPartFinder *n, const float *in, float *out) {
    @autoreleasepool {
        id<MTLBuffer> from = (__bridge id<MTLBuffer>)n->in, to = (__bridge id<MTLBuffer>)n->out;
        memcpy(from.contents, in, from.length);
        MPSGraphTensorData *given = [[MPSGraphTensorData alloc] initWithMTLBuffer:from shape:shape_of(3) dataType:MPSDataTypeFloat32];
        MPSGraphTensorData *wanted = [[MPSGraphTensorData alloc] initWithMTLBuffer:to shape:shape_of(FC_PARTS) dataType:MPSDataTypeFloat32];
        MPSCommandBuffer *commands = [MPSCommandBuffer commandBufferFromCommandQueue:(__bridge id<MTLCommandQueue>)n->queue];
        MPSGraphExecutionDescriptor *how = [MPSGraphExecutionDescriptor new];
        __block bool failed = false;
        how.completionHandler = ^(MPSGraphTensorDataDictionary *results, NSError *error) { if (error) failed = true; };
        how.waitUntilCompleted = YES;
        [(__bridge MPSGraph *)n->graph encodeToCommandBuffer:commands feeds:@{(__bridge MPSGraphTensor *)n->input: given} targetOperations:nil resultsDictionary:@{(__bridge MPSGraphTensor *)n->output: wanted} executionDescriptor:how];
        [commands commit];
        [commands waitUntilCompleted];
        if (failed || commands.status != MTLCommandBufferStatusCompleted) return false;
        memcpy(out, to.contents, to.length);
        return true;
    }
}

void fc_parts_close(FcPartFinder *n) {
    if (!n) return;
    void *all[] = {n->graph, n->input, n->output, n->queue, n->in, n->out};
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) CFRelease(all[i]);
    free(n);
}
