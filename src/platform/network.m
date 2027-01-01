// Runs the model for AI noise reduction with MPSGraph. The network is a NAFNet (Chen and
// others, 2022), built here by hand from the numbers in the ONNX file, as it only takes ten
// kinds of steps. So the app needs no other library for it.
#import <CommonCrypto/CommonDigest.h>
#import <Metal/Metal.h>
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>
#import "network.h"

// To add one: its numbers here, last, and FC_MODELS. If it isn't built like the others,
// `network:` has to tell them apart as well.
static const FcModel models[FC_MODELS] = {
    {
        .id = "okeinla-1.2",
        .name = "Okeinla 1.2",
        .kind = "Okeinla",
        .version = "1.2",
        .maker = "Ayéda Okambawa",
        .license = "GNU General Public License, version 3 only",
        .about = "For RAW files from cameras with a Bayer sensor. Built on RawNIND by Benoit Brummer and Christophe De Vleeschouwer, and on the network NAFNet.",
        .file = "okeinla-1.2-bayer.onnx",
        .url = "https://huggingface.co/AyedaOk/okeinla/resolve/58c5c5c732d259ac55250bfb05df68e972e4bf1c/onnx/model_bayer.onnx",
        .page = "https://huggingface.co/AyedaOk/okeinla",
        .sha256 = "7ea8dc9e562eb554e11ad808f551bdc8989258e222bb3846c23d21ce8acf9543",
        .size = 117179233,
        .first_norm = 4082,
    },
};

const FcModel *fc_model(int i) { return &models[i]; }

struct FcNetwork {
    void *graph, *input, *output, *queue, *in, *out; // retained
};

// ---- the file

typedef struct {
    const uint8_t *at, *end;
} Bytes;

static bool varint(Bytes *b, uint64_t *out) {
    *out = 0;
    for (int shift = 0; shift < 64 && b->at < b->end; shift += 7) {
        const uint8_t v = *b->at++;
        *out |= (uint64_t)(v & 127) << shift;
        if (v < 128) return true;
    }
    return false;
}

// The next field of a message: its number, and its bytes or value. False at the end, or
// if something is wrong.
static bool field(Bytes *b, uint64_t *number, Bytes *inside, uint64_t *value) {
    uint64_t key;
    if (b->at >= b->end || !varint(b, &key)) return false;
    *number = key >> 3;
    *inside = (Bytes){NULL, NULL};
    *value = 0;
    uint64_t size;
    switch (key & 7) {
        case 0: return varint(b, value);
        case 1: size = 8; break;
        case 2: if (!varint(b, &size)) return false; break;
        case 5: size = 4; break;
        default: return false;
    }
    if (size > (uint64_t)(b->end - b->at)) return false;
    *inside = (Bytes){b->at, b->at + size};
    b->at += size;
    return true;
}

@interface Weights : NSObject
@property(nonatomic) NSData *file;
@property(nonatomic) NSMutableDictionary<NSString *, NSData *> *data;
@property(nonatomic) NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *shapes;
@end

@implementation Weights

- (instancetype)initWithFile:(NSData *)file {
    self = [super init];
    _file = file; // the data points into it
    _data = [NSMutableDictionary new];
    _shapes = [NSMutableDictionary new];
    Bytes model = {file.bytes, (const uint8_t *)file.bytes + file.length}, graph, tensor;
    uint64_t number, value;
    while (field(&model, &number, &graph, &value)) {
        if (number != 7 || !graph.at) continue;
        while (field(&graph, &number, &tensor, &value)) if (number == 5 && tensor.at) [self take:tensor];
    }
    return self;
}

- (void)take:(Bytes)tensor {
    NSMutableArray<NSNumber *> *shape = [NSMutableArray new];
    NSString *name;
    NSData *data;
    uint64_t number, value, type = 0;
    Bytes inside;
    while (field(&tensor, &number, &inside, &value)) {
        if (number == 1 && !inside.at) [shape addObject:@(value)];
        if (number == 1 && inside.at) while (varint(&inside, &value)) [shape addObject:@(value)];
        if (number == 2) type = value;
        if (number == 8 && inside.at) name = [[NSString alloc] initWithBytes:inside.at length:(NSUInteger)(inside.end - inside.at) encoding:NSUTF8StringEncoding];
        if (number == 9 && inside.at) data = [NSData dataWithBytesNoCopy:(void *)inside.at length:(NSUInteger)(inside.end - inside.at) freeWhenDone:NO];
    }
    NSUInteger count = 1;
    for (NSNumber *n in shape) count *= n.unsignedIntegerValue;
    if (!name || type != 1 || data.length != count * sizeof(float)) return;
    _data[name] = data;
    _shapes[name] = shape;
}

@end

static bool is_whole(int model, NSData *file) {
    if (file.length != (NSUInteger)models[model].size) return false;
    uint8_t sum[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(file.bytes, (CC_LONG)file.length, sum);
    char text[2 * CC_SHA256_DIGEST_LENGTH + 1];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) snprintf(text + 2 * i, 3, "%02x", sum[i]);
    return strcmp(text, models[model].sha256) == 0;
}

static NSData *read_file(const char *path) {
    return [NSData dataWithContentsOfURL:[NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil] options:NSDataReadingMappedIfSafe error:nil];
}

bool fc_model_is_whole(int model, const char *path) {
    @autoreleasepool { return is_whole(model, read_file(path)); }
}

// ---- the network

static const int kMiddle = 12;

@interface Builder : NSObject
@property(nonatomic) MPSGraph *graph;
@property(nonatomic) Weights *weights;
@property(nonatomic) int first;    // the number of the first of them
@property(nonatomic) int norms;    // how many there are so far
@property(nonatomic) bool missing; // some number wasn't in the file
@end

@implementation Builder

- (MPSGraphTensor *)constant:(NSString *)name {
    NSData *data = _weights.data[name];
    if (!data) {
        _missing = true;
        return [_graph constantWithScalar:0 shape:@[ @1, @1, @1, @1 ] dataType:MPSDataTypeFloat32];
    }
    NSArray<NSNumber *> *shape = _weights.shapes[name];
    return [_graph constantWithData:data shape:shape.count == 1 ? @[ @1, shape[0], @1, @1 ] : shape dataType:MPSDataTypeFloat32];
}

- (MPSGraphTensor *)conv:(MPSGraphTensor *)x name:(NSString *)name stride:(NSUInteger)stride pad:(NSUInteger)pad groups:(NSUInteger)groups bias:(bool)bias {
    MPSGraphConvolution2DOpDescriptor *how = [MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:stride strideInY:stride dilationRateInX:1 dilationRateInY:1 groups:groups
        paddingLeft:pad paddingRight:pad paddingTop:pad paddingBottom:pad paddingStyle:MPSGraphPaddingStyleExplicit dataLayout:MPSGraphTensorNamedDataLayoutNCHW weightsLayout:MPSGraphTensorNamedDataLayoutOIHW];
    x = [_graph convolution2DWithSourceTensor:x weightsTensor:[self constant:[name stringByAppendingString:@".weight"]] descriptor:how name:nil];
    return bias ? [_graph additionWithPrimaryTensor:x secondaryTensor:[self constant:[name stringByAppendingString:@".bias"]] name:nil] : x;
}

- (MPSGraphTensor *)conv:(MPSGraphTensor *)x name:(NSString *)name {
    return [self conv:x name:name stride:1 pad:0 groups:1 bias:true];
}

// Makes the channels of each pixel alike in mean and spread. Its numbers lost their names
// when the file was made, and only have those of the steps, which count on evenly.
- (MPSGraphTensor *)norm:(MPSGraphTensor *)x {
    NSString *scale = [NSString stringWithFormat:@"onnx::Mul_%d", _first + 6 * _norms];
    NSString *shift = [NSString stringWithFormat:@"onnx::Add_%d", _first + 3 + 6 * _norms];
    _norms++;
    x = [_graph subtractionWithPrimaryTensor:x secondaryTensor:[_graph meanOfTensor:x axes:@[ @1 ] name:nil] name:nil];
    MPSGraphTensor *spread = [_graph meanOfTensor:[_graph squareWithTensor:x name:nil] axes:@[ @1 ] name:nil];
    spread = [_graph squareRootWithTensor:[_graph additionWithPrimaryTensor:spread secondaryTensor:[_graph constantWithScalar:1e-6 dataType:MPSDataTypeFloat32] name:nil] name:nil];
    x = [_graph divisionWithPrimaryTensor:x secondaryTensor:spread name:nil];
    return [_graph additionWithPrimaryTensor:[_graph multiplicationWithPrimaryTensor:x secondaryTensor:[self constant:scale] name:nil] secondaryTensor:[self constant:shift] name:nil];
}

// One half of the channels times the other.
- (MPSGraphTensor *)gate:(MPSGraphTensor *)x {
    NSArray<MPSGraphTensor *> *halves = [_graph splitTensor:x numSplits:2 axis:1 name:nil];
    return [_graph multiplicationWithPrimaryTensor:halves[0] secondaryTensor:halves[1] name:nil];
}

- (MPSGraphTensor *)add:(MPSGraphTensor *)change to:(MPSGraphTensor *)x times:(NSString *)name {
    return [_graph additionWithPrimaryTensor:x secondaryTensor:[_graph multiplicationWithPrimaryTensor:change secondaryTensor:[self constant:name] name:nil] name:nil];
}

- (MPSGraphTensor *)block:(MPSGraphTensor *)x name:(NSString *)name channels:(NSUInteger)channels {
    NSString *(^part)(NSString *) = ^(NSString *p) { return [NSString stringWithFormat:@"%@.%@", name, p]; };
    MPSGraphTensor *y = [self conv:[self norm:x] name:part(@"conv1")];
    y = [self gate:[self conv:y name:part(@"conv2") stride:1 pad:1 groups:2 * channels bias:true]];
    MPSGraphTensor *whole = [self conv:[_graph meanOfTensor:y axes:@[ @2, @3 ] name:nil] name:part(@"channel_attention.1")];
    y = [self conv:[_graph multiplicationWithPrimaryTensor:y secondaryTensor:whole name:nil] name:part(@"conv3")];
    x = [self add:y to:x times:part(@"beta")];
    y = [self conv:[self gate:[self conv:[self norm:x] name:part(@"conv4")]] name:part(@"conv5")];
    return [self add:y to:x times:part(@"gamma")];
}

// Trades channels for pixels: four for two by two.
- (MPSGraphTensor *)spread:(MPSGraphTensor *)x {
    return [_graph depthToSpace2DTensor:x widthAxis:3 heightAxis:2 depthAxis:1 blockSize:2 usePixelShuffleOrder:YES name:nil];
}

- (MPSGraphTensor *)network:(MPSGraphTensor *)x {
    static const int down[] = {2, 2, 4, 8};
    NSUInteger channels = 32;
    x = [self conv:x name:@"intro" stride:1 pad:1 groups:1 bias:true];
    NSMutableArray<MPSGraphTensor *> *skips = [NSMutableArray new];
    for (int i = 0; i < 4; i++) {
        for (int k = 0; k < down[i]; k++) x = [self block:x name:[NSString stringWithFormat:@"encoders.%d.%d", i, k] channels:channels];
        [skips addObject:x];
        x = [self conv:x name:[NSString stringWithFormat:@"downs.%d", i] stride:2 pad:0 groups:1 bias:true];
        channels *= 2;
    }
    for (int k = 0; k < kMiddle; k++) x = [self block:x name:[NSString stringWithFormat:@"middle_blocks.%d", k] channels:channels];
    for (int i = 0; i < 4; i++) {
        x = [self spread:[self conv:x name:[NSString stringWithFormat:@"ups.%d.0", i] stride:1 pad:0 groups:1 bias:false]];
        x = [_graph additionWithPrimaryTensor:x secondaryTensor:skips[3 - i] name:nil];
        channels /= 2;
        for (int k = 0; k < 2; k++) x = [self block:x name:[NSString stringWithFormat:@"decoders.%d.%d", i, k] channels:channels];
    }
    return [self spread:[self conv:x name:@"ending" stride:1 pad:1 groups:1 bias:true]];
}

@end

FcNetwork *fc_network_open(int model, const char *path) {
    @autoreleasepool {
        NSData *file = read_file(path);
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device || !is_whole(model, file)) return NULL;
        Builder *b = [Builder new];
        b.first = models[model].first_norm;
        b.graph = [MPSGraph new];
        b.weights = [[Weights alloc] initWithFile:file];
        NSArray<NSNumber *> *shape = @[ @1, @4, @FC_NETWORK_SIDE, @FC_NETWORK_SIDE ];
        MPSGraphTensor *input = [b.graph placeholderWithShape:shape dataType:MPSDataTypeFloat32 name:nil];
        MPSGraphTensor *output = [b network:input];
        const size_t cells = (size_t)FC_NETWORK_SIDE * FC_NETWORK_SIDE;
        id<MTLBuffer> in = [device newBufferWithLength:4 * cells * sizeof(float) options:MTLResourceStorageModeShared];
        id<MTLBuffer> out = [device newBufferWithLength:12 * cells * sizeof(float) options:MTLResourceStorageModeShared];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (b.missing || !in || !out || !queue) return NULL;
        FcNetwork *n = calloc(1, sizeof *n);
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

bool fc_network_run(FcNetwork *n, const float *in, float *out) {
    @autoreleasepool {
        const size_t cells = (size_t)FC_NETWORK_SIDE * FC_NETWORK_SIDE;
        id<MTLBuffer> from = (__bridge id<MTLBuffer>)n->in, to = (__bridge id<MTLBuffer>)n->out;
        memcpy(from.contents, in, 4 * cells * sizeof(float));
        MPSGraphTensorData *given = [[MPSGraphTensorData alloc] initWithMTLBuffer:from shape:@[ @1, @4, @FC_NETWORK_SIDE, @FC_NETWORK_SIDE ] dataType:MPSDataTypeFloat32];
        MPSGraphTensorData *wanted = [[MPSGraphTensorData alloc] initWithMTLBuffer:to shape:@[ @1, @3, @(2 * FC_NETWORK_SIDE), @(2 * FC_NETWORK_SIDE) ] dataType:MPSDataTypeFloat32];
        MPSCommandBuffer *commands = [MPSCommandBuffer commandBufferFromCommandQueue:(__bridge id<MTLCommandQueue>)n->queue];
        MPSGraphExecutionDescriptor *how = [MPSGraphExecutionDescriptor new];
        __block bool failed = false;
        how.completionHandler = ^(MPSGraphTensorDataDictionary *results, NSError *error) { if (error) failed = true; };
        how.waitUntilCompleted = YES;
        [(__bridge MPSGraph *)n->graph encodeToCommandBuffer:commands feeds:@{(__bridge MPSGraphTensor *)n->input: given} targetOperations:nil resultsDictionary:@{(__bridge MPSGraphTensor *)n->output: wanted} executionDescriptor:how];
        [commands commit];
        [commands waitUntilCompleted];
        if (failed || commands.status != MTLCommandBufferStatusCompleted) return false;
        memcpy(out, to.contents, 12 * cells * sizeof(float));
        return true;
    }
}

void fc_network_close(FcNetwork *n) {
    if (!n) return;
    void *all[] = {n->graph, n->input, n->output, n->queue, n->in, n->out};
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) CFRelease(all[i]);
    free(n);
}
