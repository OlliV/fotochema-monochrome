// Runs the model for AI repairs with MPSGraph: LaMa (Suvorov and others, 2021), which fills
// a hole by what is around it. Half of it looks at the picture as waves, so it sees all of
// it at once and can carry on lines and patterns. Built by hand from the numbers in the
// ONNX file, as in network.m.
#import <Metal/Metal.h>
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>
#import "network.h"
#import "weights.h"

struct FcInpainter {
    void *graph, *image, *hole, *output, *queue, *in, *mask, *out; // retained
};

@interface Filler : NSObject
@property(nonatomic) MPSGraph *graph;
@property(nonatomic) Weights *weights;
@property(nonatomic) int next;     // the number of the next step without a name
@property(nonatomic) bool missing; // some number wasn't in the file
@end

// What goes through most of it: details, and the picture as a whole.
typedef struct {
    MPSGraphTensor *local, *global;
} Both;

@implementation Filler

- (MPSGraphTensor *)constant:(NSString *)name {
    NSData *data = _weights.data[name];
    if (!data) {
        _missing = true;
        return [_graph constantWithScalar:0 shape:@[ @1, @1, @1, @1 ] dataType:MPSDataTypeFloat32];
    }
    NSArray<NSNumber *> *shape = _weights.shapes[name];
    return [_graph constantWithData:data shape:shape.count == 1 ? @[ @1, shape[0], @1, @1 ] : shape dataType:MPSDataTypeFloat32];
}

- (MPSGraphTensor *)scalar:(double)v { return [_graph constantWithScalar:v dataType:MPSDataTypeFloat32]; }

- (MPSGraphTensor *)add:(MPSGraphTensor *)a to:(MPSGraphTensor *)b { return [_graph additionWithPrimaryTensor:a secondaryTensor:b name:nil]; }

- (MPSGraphTensor *)times:(MPSGraphTensor *)a by:(MPSGraphTensor *)b { return [_graph multiplicationWithPrimaryTensor:a secondaryTensor:b name:nil]; }

- (MPSGraphTensor *)relu:(MPSGraphTensor *)x { return [_graph reLUWithTensor:x name:nil]; }

// Beyond the edge the picture is mirrored.
- (MPSGraphTensor *)conv:(MPSGraphTensor *)x weight:(NSString *)weight bias:(NSString *)bias stride:(NSUInteger)stride pad:(NSUInteger)pad {
    if (pad > 0) x = [_graph padTensor:x withPaddingMode:MPSGraphPaddingModeReflect leftPadding:@[ @0, @0, @(pad), @(pad) ] rightPadding:@[ @0, @0, @(pad), @(pad) ] constantValue:0 name:nil];
    MPSGraphConvolution2DOpDescriptor *how = [MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:stride strideInY:stride dilationRateInX:1 dilationRateInY:1 groups:1
        paddingStyle:MPSGraphPaddingStyleExplicit dataLayout:MPSGraphTensorNamedDataLayoutNCHW weightsLayout:MPSGraphTensorNamedDataLayoutOIHW];
    x = [_graph convolution2DWithSourceTensor:x weightsTensor:[self constant:weight] descriptor:how name:nil];
    return bias ? [self add:x to:[self constant:bias]] : x;
}

// Those that were put together with the step after them lost their names when the file was
// made, and only have numbers, which count on evenly.
- (MPSGraphTensor *)conv:(MPSGraphTensor *)x stride:(NSUInteger)stride pad:(NSUInteger)pad {
    NSString *weight = [NSString stringWithFormat:@"onnx::Conv_%d", _next];
    NSString *bias = [NSString stringWithFormat:@"onnx::Conv_%d", _next + 1];
    _next += 3;
    return [self conv:x weight:weight bias:bias stride:stride pad:pad];
}

// Each channel by the mean and spread it had when the network learned.
- (MPSGraphTensor *)norm:(MPSGraphTensor *)x name:(NSString *)name {
    NSString *(^part)(NSString *) = ^(NSString *p) { return [NSString stringWithFormat:@"%@.%@", name, p]; };
    x = [_graph subtractionWithPrimaryTensor:x secondaryTensor:[self constant:part(@"running_mean")] name:nil];
    MPSGraphTensor *spread = [_graph squareRootWithTensor:[self add:[self constant:part(@"running_var")] to:[self scalar:1e-5]] name:nil];
    return [self add:[self times:[_graph divisionWithPrimaryTensor:x secondaryTensor:spread name:nil] by:[self constant:part(@"weight")]] to:[self constant:part(@"bias")]];
}

// The picture as waves, mixed for each wave by itself, and back.
- (MPSGraphTensor *)waves:(MPSGraphTensor *)x {
    const NSUInteger channels = x.shape[1].unsignedIntegerValue, h = x.shape[2].unsignedIntegerValue, w = x.shape[3].unsignedIntegerValue;
    MPSGraphFFTDescriptor *there = [MPSGraphFFTDescriptor descriptor], *back = [MPSGraphFFTDescriptor descriptor];
    there.scalingMode = back.scalingMode = MPSGraphFFTScalingModeUnitary;
    back.inverse = YES;
    MPSGraphTensor *f = [_graph realToHermiteanFFTWithTensor:x axes:@[ @2, @3 ] descriptor:there name:nil];
    // The two parts of each channel are next to one another.
    f = [_graph stackTensors:@[ [_graph realPartOfTensor:f name:nil], [_graph imaginaryPartOfTensor:f name:nil] ] axis:2 name:nil];
    f = [_graph reshapeTensor:f withShape:@[ @1, @(2 * channels), @(h), @(w / 2 + 1) ] name:nil];
    f = [self relu:[self conv:f stride:1 pad:0]];
    f = [_graph reshapeTensor:f withShape:@[ @1, @(channels), @2, @(h), @(w / 2 + 1) ] name:nil];
    MPSGraphTensor *real = [_graph squeezeTensor:[_graph sliceTensor:f dimension:2 start:0 length:1 name:nil] axis:2 name:nil];
    MPSGraphTensor *imaginary = [_graph squeezeTensor:[_graph sliceTensor:f dimension:2 start:1 length:1 name:nil] axis:2 name:nil];
    return [_graph HermiteanToRealFFTWithTensor:[_graph complexTensorWithRealTensor:real imaginaryTensor:imaginary name:nil] axes:@[ @2, @3 ] descriptor:back name:nil];
}

- (Both)step:(Both)x name:(NSString *)name {
    NSString *(^part)(NSString *) = ^(NSString *p) { return [NSString stringWithFormat:@"%@.%@", name, p]; };
    MPSGraphTensor *local = [self add:[self conv:x.local weight:part(@"ffc.convl2l.weight") bias:nil stride:1 pad:1] to:[self conv:x.global weight:part(@"ffc.convg2l.weight") bias:nil stride:1 pad:1]];
    MPSGraphTensor *few = [self relu:[self conv:x.global stride:1 pad:0]];
    MPSGraphTensor *global = [self conv:[self add:few to:[self waves:few]] weight:part(@"ffc.convg2g.conv2.weight") bias:nil stride:1 pad:0];
    global = [self add:global to:[self conv:x.local weight:part(@"ffc.convl2g.weight") bias:nil stride:1 pad:1]];
    return (Both){[self relu:[self norm:local name:part(@"bn_l")]], [self relu:[self norm:global name:part(@"bn_g")]]};
}

// Twice as wide and high.
- (MPSGraphTensor *)larger:(MPSGraphTensor *)x number:(int)number channels:(NSUInteger)channels {
    NSString *name = [NSString stringWithFormat:@"model.generator.model.%d", number];
    MPSGraphConvolution2DOpDescriptor *how = [MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:2 strideInY:2 dilationRateInX:1 dilationRateInY:1 groups:1
        paddingLeft:1 paddingRight:1 paddingTop:1 paddingBottom:1 paddingStyle:MPSGraphPaddingStyleExplicit dataLayout:MPSGraphTensorNamedDataLayoutNCHW weightsLayout:MPSGraphTensorNamedDataLayoutOIHW];
    NSArray<NSNumber *> *shape = @[ @1, @(channels), @(2 * x.shape[2].unsignedIntegerValue), @(2 * x.shape[3].unsignedIntegerValue) ];
    x = [_graph convolutionTranspose2DWithSourceTensor:x weightsTensor:[self constant:[name stringByAppendingString:@".weight"]] outputShape:shape descriptor:how name:nil];
    x = [self add:x to:[self constant:[name stringByAppendingString:@".bias"]]];
    return [self relu:[self norm:x name:[NSString stringWithFormat:@"model.generator.model.%d", number + 1]]];
}

- (MPSGraphTensor *)network:(MPSGraphTensor *)image hole:(MPSGraphTensor *)hole {
    MPSGraphTensor *known = [self times:image by:[_graph subtractionWithPrimaryTensor:[self scalar:1] secondaryTensor:hole name:nil]];
    MPSGraphTensor *x = [_graph concatTensors:@[ known, hole ] dimension:1 name:nil];
    x = [self relu:[self conv:x stride:1 pad:3]];
    for (int i = 0; i < 2; i++) x = [self relu:[self conv:x stride:2 pad:1]];
    Both b;
    b.local = [self relu:[self conv:x stride:2 pad:1]];
    b.global = [self relu:[self conv:x stride:2 pad:1]];
    for (int i = 5; i < 23; i++) {
        Both y = [self step:b name:[NSString stringWithFormat:@"model.generator.model.%d.conv1", i]];
        y = [self step:y name:[NSString stringWithFormat:@"model.generator.model.%d.conv2", i]];
        b = (Both){[self add:b.local to:y.local], [self add:b.global to:y.global]};
    }
    x = [_graph concatTensors:@[ b.local, b.global ] dimension:1 name:nil];
    x = [self larger:x number:24 channels:256];
    x = [self larger:x number:27 channels:128];
    x = [self larger:x number:30 channels:64];
    return [_graph sigmoidWithTensor:[self conv:x weight:@"model.generator.model.34.weight" bias:@"model.generator.model.34.bias" stride:1 pad:3] name:nil];
}

@end

static const size_t kPixels = (size_t)FC_INPAINT_SIDE * FC_INPAINT_SIDE;

static NSArray<NSNumber *> *shape_of(int channels) { return @[ @1, @(channels), @FC_INPAINT_SIDE, @FC_INPAINT_SIDE ]; }

FcInpainter *fc_inpainter_open(int model, const char *path) {
    @autoreleasepool {
        NSData *file = fc_model_read(model, path);
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device || !file) return NULL;
        Filler *b = [Filler new];
        b.next = fc_model(model)->first;
        b.graph = [MPSGraph new];
        b.weights = [[Weights alloc] initWithFile:file];
        MPSGraphTensor *image = [b.graph placeholderWithShape:shape_of(3) dataType:MPSDataTypeFloat32 name:nil];
        MPSGraphTensor *hole = [b.graph placeholderWithShape:shape_of(1) dataType:MPSDataTypeFloat32 name:nil];
        MPSGraphTensor *output = [b network:image hole:hole];
        id<MTLBuffer> in = [device newBufferWithLength:3 * kPixels * sizeof(float) options:MTLResourceStorageModeShared];
        id<MTLBuffer> mask = [device newBufferWithLength:kPixels * sizeof(float) options:MTLResourceStorageModeShared];
        id<MTLBuffer> out = [device newBufferWithLength:3 * kPixels * sizeof(float) options:MTLResourceStorageModeShared];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (b.missing || !in || !mask || !out || !queue) return NULL;
        FcInpainter *n = calloc(1, sizeof *n);
        if (!n) return NULL;
        n->graph = (void *)CFBridgingRetain(b.graph);
        n->image = (void *)CFBridgingRetain(image);
        n->hole = (void *)CFBridgingRetain(hole);
        n->output = (void *)CFBridgingRetain(output);
        n->queue = (void *)CFBridgingRetain(queue);
        n->in = (void *)CFBridgingRetain(in);
        n->mask = (void *)CFBridgingRetain(mask);
        n->out = (void *)CFBridgingRetain(out);
        return n;
    }
}

bool fc_inpainter_run(FcInpainter *n, const float *in, const float *hole, float *out) {
    @autoreleasepool {
        id<MTLBuffer> from = (__bridge id<MTLBuffer>)n->in, mask = (__bridge id<MTLBuffer>)n->mask, to = (__bridge id<MTLBuffer>)n->out;
        memcpy(from.contents, in, 3 * kPixels * sizeof(float));
        memcpy(mask.contents, hole, kPixels * sizeof(float));
        MPSGraphTensorData *(^data)(id<MTLBuffer>, int) = ^(id<MTLBuffer> buffer, int channels) {
            return [[MPSGraphTensorData alloc] initWithMTLBuffer:buffer shape:shape_of(channels) dataType:MPSDataTypeFloat32];
        };
        MPSCommandBuffer *commands = [MPSCommandBuffer commandBufferFromCommandQueue:(__bridge id<MTLCommandQueue>)n->queue];
        MPSGraphExecutionDescriptor *how = [MPSGraphExecutionDescriptor new];
        __block bool failed = false;
        how.completionHandler = ^(MPSGraphTensorDataDictionary *results, NSError *error) { if (error) failed = true; };
        how.waitUntilCompleted = YES;
        [(__bridge MPSGraph *)n->graph encodeToCommandBuffer:commands
                                                       feeds:@{(__bridge MPSGraphTensor *)n->image: data(from, 3), (__bridge MPSGraphTensor *)n->hole: data(mask, 1)}
                                            targetOperations:nil
                                           resultsDictionary:@{(__bridge MPSGraphTensor *)n->output: data(to, 3)}
                                         executionDescriptor:how];
        [commands commit];
        [commands waitUntilCompleted];
        if (failed || commands.status != MTLCommandBufferStatusCompleted) return false;
        memcpy(out, to.contents, 3 * kPixels * sizeof(float));
        return true;
    }
}

void fc_inpainter_close(FcInpainter *n) {
    if (!n) return;
    void *all[] = {n->graph, n->image, n->hole, n->output, n->queue, n->in, n->mask, n->out};
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) CFRelease(all[i]);
    free(n);
}
