// Runs the model that finds the sky with MPSGraph: a U2-Net (Qin and others, 2020), which is
// small networks in the steps of a larger one. Built by hand from the numbers in the ONNX
// file, as in network.m. Most of the numbers have no names that say what they are for, so
// they are taken in the order the file uses them.
#import <Metal/Metal.h>
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>
#import "network.h"
#import "weights.h"

struct FcSkyFinder {
    void *graph, *input, *output, *queue, *in, *out; // retained
};

@interface SkyFinder : NSObject
@property(nonatomic) MPSGraph *graph;
@property(nonatomic) Weights *weights;
@property(nonatomic) NSUInteger convs; // how many there are so far
@property(nonatomic) bool missing;     // some number wasn't in the file
@end

@implementation SkyFinder

- (MPSGraphTensor *)constant:(NSString *)name {
    NSData *data = _weights.data[name];
    if (!data) {
        _missing = true;
        return [_graph constantWithScalar:0 shape:@[ @1, @1, @1, @1 ] dataType:MPSDataTypeFloat32];
    }
    NSArray<NSNumber *> *shape = _weights.shapes[name];
    return [_graph constantWithData:data shape:shape.count == 1 ? @[ @1, shape[0], @1, @1 ] : shape dataType:MPSDataTypeFloat32];
}

- (MPSGraphTensor *)next:(MPSGraphTensor *)x dilation:(NSUInteger)d {
    NSArray<NSString *> *names = _convs < _weights.convs.count ? _weights.convs[_convs] : nil;
    _convs++;
    const NSUInteger size = names.count == 3 ? _weights.shapes[names[1]].lastObject.unsignedIntegerValue : 0;
    if (size != 1 && size != 3) {
        _missing = true;
        return x;
    }
    const NSUInteger pad = size == 3 ? d : 0;
    MPSGraphConvolution2DOpDescriptor *how = [MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:1 strideInY:1 dilationRateInX:d dilationRateInY:d groups:1
        paddingLeft:pad paddingRight:pad paddingTop:pad paddingBottom:pad paddingStyle:MPSGraphPaddingStyleExplicit dataLayout:MPSGraphTensorNamedDataLayoutNCHW weightsLayout:MPSGraphTensorNamedDataLayoutOIHW];
    x = [_graph convolution2DWithSourceTensor:x weightsTensor:[self constant:names[1]] descriptor:how name:nil];
    return [_graph additionWithPrimaryTensor:x secondaryTensor:[self constant:names[2]] name:nil];
}

- (MPSGraphTensor *)bend:(MPSGraphTensor *)x dilation:(NSUInteger)d {
    return [_graph reLUWithTensor:[self next:x dilation:d] name:nil];
}

- (MPSGraphTensor *)half:(MPSGraphTensor *)x {
    return [_graph maxPooling2DWithSourceTensor:x descriptor:[MPSGraphPooling2DOpDescriptor descriptorWithKernelWidth:2 kernelHeight:2 strideInX:2 strideInY:2 paddingStyle:MPSGraphPaddingStyleTF_VALID dataLayout:MPSGraphTensorNamedDataLayoutNCHW] name:nil];
}

- (MPSGraphTensor *)scale:(MPSGraphTensor *)x to:(NSUInteger)side {
    return [_graph resizeTensor:x size:@[ @(side), @(side) ] mode:MPSGraphResizeBilinear centerResult:YES alignCorners:NO layout:MPSGraphTensorNamedDataLayoutNCHW name:nil];
}

- (MPSGraphTensor *)with:(MPSGraphTensor *)x and:(MPSGraphTensor *)y {
    return [_graph concatTensor:x withTensor:y dimension:1 name:nil];
}

// A small network of `depth` levels in itself. A `flat` one looks further around instead of
// getting smaller.
- (MPSGraphTensor *)nested:(MPSGraphTensor *)x depth:(int)depth side:(NSUInteger)side flat:(bool)flat {
    MPSGraphTensor *first = [self bend:x dilation:1];
    NSMutableArray<MPSGraphTensor *> *levels = [NSMutableArray new];
    x = first;
    for (int i = 0; i < depth - 1; i++) {
        if (i > 0 && !flat) x = [self half:x];
        x = [self bend:x dilation:flat ? 1u << i : 1];
        [levels addObject:x];
    }
    x = [self bend:x dilation:flat ? 1u << (depth - 1) : 2];
    for (int i = depth - 2; i >= 0; i--) {
        x = [self bend:[self with:x and:levels[(NSUInteger)i]] dilation:flat ? 1u << i : 1];
        if (i > 0 && !flat) x = [self scale:x to:side >> (i - 1)];
    }
    return [_graph additionWithPrimaryTensor:x secondaryTensor:first name:nil];
}

- (MPSGraphTensor *)network:(MPSGraphTensor *)x {
    static const int depths[] = {7, 6, 5, 4, 4, 4};
    const float mean[] = {0.485f, 0.456f, 0.406f}, spread[] = {0.229f, 0.224f, 0.225f};
    MPSGraphTensor *(^three)(const float *) = ^(const float *v) { return [self.graph constantWithData:[NSData dataWithBytes:v length:3 * sizeof(float)] shape:@[ @1, @3, @1, @1 ] dataType:MPSDataTypeFloat32]; };
    x = [_graph divisionWithPrimaryTensor:[_graph subtractionWithPrimaryTensor:x secondaryTensor:three(mean) name:nil] secondaryTensor:three(spread) name:nil];
    NSMutableArray<MPSGraphTensor *> *down = [NSMutableArray new];
    for (int i = 0; i < 6; i++) {
        if (i > 0) x = [self half:x];
        x = [self nested:x depth:depths[i] side:(NSUInteger)FC_SKY_SIDE >> i flat:i > 3];
        [down addObject:x];
    }
    NSMutableArray<MPSGraphTensor *> *up = [NSMutableArray arrayWithObject:x];
    for (int i = 4; i >= 0; i--) {
        const NSUInteger side = (NSUInteger)FC_SKY_SIDE >> i;
        x = [self nested:[self with:[self scale:x to:side] and:down[(NSUInteger)i]] depth:depths[i] side:side flat:i > 3];
        [up insertObject:x atIndex:0];
    }
    // What each level thinks, and what to make of it.
    MPSGraphTensor *all = nil;
    for (NSUInteger i = 0; i < 6; i++) {
        MPSGraphTensor *one = [self next:up[i] dilation:1];
        if (i > 0) one = [self scale:one to:FC_SKY_SIDE];
        all = all ? [self with:all and:one] : one;
    }
    x = [_graph sigmoidWithTensor:[self next:all dilation:1] name:nil];
    if (_convs != _weights.convs.count) _missing = true;
    return x;
}

@end

static const size_t kPixels = (size_t)FC_SKY_SIDE * FC_SKY_SIDE;

static NSArray<NSNumber *> *shape_of(int channels) { return @[ @1, @(channels), @FC_SKY_SIDE, @FC_SKY_SIDE ]; }

FcSkyFinder *fc_sky_open(int model, const char *path) {
    @autoreleasepool {
        NSData *file = fc_model_read(model, path);
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device || !file) return NULL;
        SkyFinder *b = [SkyFinder new];
        b.graph = [MPSGraph new];
        b.weights = [[Weights alloc] initWithFile:file];
        MPSGraphTensor *input = [b.graph placeholderWithShape:shape_of(3) dataType:MPSDataTypeFloat32 name:nil];
        MPSGraphTensor *output = [b network:input];
        id<MTLBuffer> in = [device newBufferWithLength:3 * kPixels * sizeof(float) options:MTLResourceStorageModeShared];
        id<MTLBuffer> out = [device newBufferWithLength:kPixels * sizeof(float) options:MTLResourceStorageModeShared];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (b.missing || !in || !out || !queue) return NULL;
        FcSkyFinder *n = calloc(1, sizeof *n);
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

bool fc_sky_run(FcSkyFinder *n, const float *in, float *out) {
    @autoreleasepool {
        id<MTLBuffer> from = (__bridge id<MTLBuffer>)n->in, to = (__bridge id<MTLBuffer>)n->out;
        memcpy(from.contents, in, from.length);
        MPSGraphTensorData *given = [[MPSGraphTensorData alloc] initWithMTLBuffer:from shape:shape_of(3) dataType:MPSDataTypeFloat32];
        MPSGraphTensorData *wanted = [[MPSGraphTensorData alloc] initWithMTLBuffer:to shape:shape_of(1) dataType:MPSDataTypeFloat32];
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

void fc_sky_close(FcSkyFinder *n) {
    if (!n) return;
    void *all[] = {n->graph, n->input, n->output, n->queue, n->in, n->out};
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) CFRelease(all[i]);
    free(n);
}
