// Drawing with Metal: the picture, the interface, and what goes to a video monitor.
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "gpu.h"
#import "monitoring.h"
#import "platform.h"
#import "view.h"

typedef struct { float size[2]; float scale; float pad; } Screen;

// 16-bit float all the way to the compositor: smooth grey gradients are the
// whole point of this program, and 8 bits visibly band.
const MTLPixelFormat kFormat = MTLPixelFormatRGBA16Float;

id<MTLDevice> device;
id<MTLCommandQueue> queue;
static id<MTLRenderPipelineState> imagePipeline, colorPipeline, uiPipeline;
static id<MTLComputePipelineState> videoRgb, videoYuv;
// What makes the layers of single pixels.
typedef struct { __strong id<MTLComputePipelineState> across, down, reduce, box, enlarge; } LayerPipelines;
static LayerPipelines layerPipelines;
static id<MTLTexture> betweenTexture; // for a narrow blur, kept for the next while there are such layers
static NSUInteger uploads; // counts what changes the picture, for the video monitor
NSPasteboard *pasteboard; // nil for the usual one
static id<MTLTexture> imageTexture, maskTexture, glyphTexture, waveTexture, thumbTexture, tintTexture, paletteTexture, beforeTexture;
static id<MTLTexture> greenTexture, blueTexture; // with imageTexture as red, or nil in monochrome
static id<MTLTexture> layerTextures[FC_LAYERS];
static id<MTLTexture> scopeTextures[FC_SCOPES]; // of pictures in color
static id<MTLBuffer> curveBuffer, beforeCurve, toningBuffer, proofBuffer, colorProof;
static id<MTLBuffer> colorCurves; // for pictures in color, with
static FcColorFinish colorFinish, videoFinish, hdrVideoFinish;
static id<MTLBuffer> colorLook; // and the table of the process
static id<MTLBuffer> filmStock; // and that of the film look
// The same before editing. The scan is only another one if repairs were made.
static FcColorFinish beforeFinish, beforeVideoFinish, beforeHdrFinish;
static id<MTLBuffer> beforeColors, beforeLook;
static id<MTLTexture> beforeScan[3];

// State of the frame being drawn; set only while fc_app_render runs.
static id<MTLRenderCommandEncoder> encoder;
static Screen screen;
// How many times as bright as white what is drawn can get, now and at best.
float room = 1, bestRoom = 1;
float dimmed = 0; // stops, for pictures of the window without one

id<MTLTexture> newTexture(MTLPixelFormat format, NSUInteger w, NSUInteger h, bool mips, MTLTextureUsage usage) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:mips];
    d.storageMode = MTLStorageModeShared;
    d.usage = usage;
    return [device newTextureWithDescriptor:d];
}

static id<MTLComputePipelineState> newCompute(id<MTLLibrary> lib, NSString *name) {
    NSError *error = nil;
    id<MTLFunction> function = [lib newFunctionWithName:name];
    id<MTLComputePipelineState> p = function ? [lib.device newComputePipelineStateWithFunction:function error:&error] : nil;
    if (!p) NSLog(@"Pipeline %@: %@", name, error);
    return p;
}

static LayerPipelines newLayerPipelines(id<MTLLibrary> lib) {
    return (LayerPipelines){newCompute(lib, @"layer_across"), newCompute(lib, @"layer_down"), newCompute(lib, @"layer_reduce"), newCompute(lib, @"layer_box"), newCompute(lib, @"layer_enlarge")};
}

static id<MTLRenderPipelineState> newPipeline(id<MTLLibrary> lib, NSString *vertex, NSString *name, bool blend) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:[vertex stringByAppendingString:@"_vertex"]];
    d.fragmentFunction = [lib newFunctionWithName:[name stringByAppendingString:@"_fragment"]];
    MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
    c.pixelFormat = kFormat;
    if (blend) {
        c.blendingEnabled = YES;
        c.sourceRGBBlendFactor = c.sourceAlphaBlendFactor = MTLBlendFactorOne;
        c.destinationRGBBlendFactor = c.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    }
    NSError *error = nil;
    id<MTLRenderPipelineState> p = [device newRenderPipelineStateWithDescriptor:d error:&error];
    if (!p) NSLog(@"Pipeline %@: %@", name, error);
    return p;
}

bool gpuInit(const char *shaders) {
    device = MTLCreateSystemDefaultDevice();
    if (!device) return false;
    queue = [device newCommandQueue];
    NSError *error = nil;
    id<MTLLibrary> lib = [device newLibraryWithSource:@(shaders) options:nil error:&error];
    if (!lib) {
        NSLog(@"Shaders: %@", error);
        return false;
    }
    imagePipeline = newPipeline(lib, @"image", @"image", false);
    colorPipeline = newPipeline(lib, @"image", @"color", false);
    uiPipeline = newPipeline(lib, @"ui", @"ui", true);
    videoRgb = [device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"video_rgb"] error:&error];
    videoYuv = [device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"video_yuv"] error:&error];
    if (!videoRgb || !videoYuv) NSLog(@"Video: %@", error);
    layerPipelines = newLayerPipelines(lib);
    if (!layerPipelines.across || !layerPipelines.down || !layerPipelines.reduce || !layerPipelines.box || !layerPipelines.enlarge) return false;
    const uint8_t zero = 0;
    fc_upload_waveform(&zero, 1, 1);
    for (int i = 0; i < FC_SCOPES; i++) fc_upload_scope(i, (const uint32_t[]){0}, 1, 1);
    fc_upload_mask(0, (const uint16_t[]){0}, 1, 1);
    for (int i = 0; i < FC_LAYERS; i++) fc_upload_layer(i, NULL, 1, 1);
    thumbTexture = newTexture(MTLPixelFormatR8Unorm, FC_THUMB_SIZE * FC_THUMB_ACROSS, FC_THUMB_SIZE * FC_THUMB_ACROSS, false, MTLTextureUsageShaderRead);
    tintTexture = newTexture(MTLPixelFormatRG8Unorm, FC_TINT_SIZE * FC_THUMB_ACROSS, FC_TINT_SIZE * FC_THUMB_ACROSS, false, MTLTextureUsageShaderRead);
    paletteTexture = newTexture(MTLPixelFormatRGBA8Unorm, 256, FC_THUMB_SLOTS, false, MTLTextureUsageShaderRead);
    static const float untoned[256 * 4];
    fc_upload_toning(untoned, 256 * 4);
    fc_upload_proof(untoned, 256 * 4);
    fc_upload_color_proof(untoned, 4);
    return imagePipeline && colorPipeline && uiPipeline;
}

void drawInto(id<MTLTexture> target, id<MTLCommandBuffer> commands, bool second, float w, float h, float scale) {
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
    encoder = [commands renderCommandEncoderWithDescriptor:pass];
    screen = (Screen){{w, h}, scale, 0};
    fc_app_render(second, w, h, scale);
    [encoder endEncoding];
    encoder = nil;
}

void fc_submit(const FcFrame *f) {
    if (!encoder) return;
    if (f->has_image && imageTexture && greenTexture && blueTexture && colorCurves && colorLook && filmStock) {
        [encoder setRenderPipelineState:colorPipeline];
        [encoder setVertexBytes:&f->image length:sizeof f->image atIndex:0];
        [encoder setVertexBytes:&screen length:sizeof screen atIndex:1];
        // With a split, each side is a picture of its own, up to the line.
        FcImageView left = f->image, right = f->image;
        const bool split = f->image.split > f->image.view[0] && (f->image.proof[0] > 0.5f || beforeColors);
        if (split) left.view[2] = right.view[0] = MIN(f->image.split, f->image.view[2]);
        [encoder setVertexBytes:&right length:sizeof right atIndex:0];
        [encoder setFragmentBytes:&right length:sizeof right atIndex:0];
        [encoder setFragmentTexture:imageTexture atIndex:0];
        [encoder setFragmentTexture:greenTexture atIndex:1];
        [encoder setFragmentTexture:blueTexture atIndex:2];
        [encoder setFragmentTexture:maskTexture atIndex:3];
        for (int i = 0; i < FC_LAYERS; i++) [encoder setFragmentTexture:layerTextures[i] atIndex:4 + i];
        // More than the 4096 bytes that setFragmentBytes takes.
        [encoder setFragmentBuffer:[device newBufferWithBytes:&colorFinish length:sizeof colorFinish options:MTLResourceStorageModeShared] offset:0 atIndex:1];
        [encoder setFragmentBuffer:colorCurves offset:0 atIndex:2];
        [encoder setFragmentBuffer:colorLook offset:0 atIndex:3];
        [encoder setFragmentBuffer:colorProof offset:0 atIndex:4];
        [encoder setFragmentBuffer:filmStock offset:0 atIndex:5];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        if (split) {
            if (left.proof[0] > 0.5f) left.proof[0] = 0; // the edited picture, beside the print
            else {
                left.detail[3] = left.vignette[2] = left.overlay = left.strip[0] = 0;
                [encoder setFragmentBuffer:[device newBufferWithBytes:&beforeFinish length:sizeof beforeFinish options:MTLResourceStorageModeShared] offset:0 atIndex:1];
                [encoder setFragmentBuffer:beforeColors offset:0 atIndex:2];
                [encoder setFragmentBuffer:beforeLook offset:0 atIndex:3];
                if (f->own_before && beforeScan[2]) for (int i = 0; i < 3; i++) [encoder setFragmentTexture:beforeScan[i] atIndex:i];
            }
            [encoder setVertexBytes:&left length:sizeof left atIndex:0];
            [encoder setFragmentBytes:&left length:sizeof left atIndex:0];
            [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        }
    } else if (f->has_image && imageTexture && !greenTexture && curveBuffer) {
        [encoder setRenderPipelineState:imagePipeline];
        [encoder setVertexBytes:&f->image length:sizeof f->image atIndex:0];
        [encoder setVertexBytes:&screen length:sizeof screen atIndex:1];
        [encoder setFragmentBytes:&f->image length:sizeof f->image atIndex:0];
        [encoder setFragmentBuffer:curveBuffer offset:0 atIndex:2];
        [encoder setFragmentBuffer:beforeCurve ?: curveBuffer offset:0 atIndex:3];
        [encoder setFragmentBuffer:toningBuffer offset:0 atIndex:4];
        [encoder setFragmentBuffer:proofBuffer offset:0 atIndex:5];
        [encoder setFragmentTexture:imageTexture atIndex:0];
        [encoder setFragmentTexture:f->own_before && beforeTexture ? beforeTexture : imageTexture atIndex:2];
        [encoder setFragmentTexture:maskTexture atIndex:1];
        for (int i = 0; i < FC_LAYERS; i++) [encoder setFragmentTexture:layerTextures[i] atIndex:3 + i];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    }
    if (!f->count || !glyphTexture) return;
    id<MTLBuffer> list = [device newBufferWithBytes:f->instances length:f->count * sizeof(FcInstance) options:MTLResourceStorageModeShared];
    [encoder setRenderPipelineState:uiPipeline];
    [encoder setVertexBuffer:list offset:0 atIndex:0];
    [encoder setVertexBytes:&screen length:sizeof screen atIndex:1];
    [encoder setFragmentBuffer:list offset:0 atIndex:0];
    [encoder setFragmentBytes:&screen length:sizeof screen atIndex:1];
    [encoder setFragmentTexture:glyphTexture atIndex:0];
    [encoder setFragmentTexture:waveTexture atIndex:1];
    [encoder setFragmentTexture:thumbTexture atIndex:2];
    [encoder setFragmentTexture:paletteTexture atIndex:3];
    [encoder setFragmentTexture:tintTexture atIndex:4];
    for (int i = 0; i < FC_SCOPES; i++) [encoder setFragmentTexture:scopeTextures[i] atIndex:5 + i];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:f->count];
}

static float lightOf(float v) { return copysignf(fabsf(v) <= 0.04045f ? fabsf(v) / 12.92f : powf((fabsf(v) + 0.055f) / 1.055f, 2.4f), v); }
static float toneOf(float v) { return copysignf(fabsf(v) <= 0.0031308f ? fabsf(v) * 12.92f : 1.055f * powf(fabsf(v), 1 / 2.4f) - 0.055f, v); }

/// Pixels of the window, in sRGB with values below 0 and above 1, as Display P3.
static void toDisplayP3(__fp16 *rgba, size_t count) {
    dispatch_apply(64, DISPATCH_APPLY_AUTO, ^(size_t part) {
        for (size_t i = count * part / 64; i < count * (part + 1) / 64; i++) {
            __fp16 *p = rgba + i * 4;
            const float r = lightOf(p[0]), g = lightOf(p[1]), b = lightOf(p[2]);
            p[0] = toneOf(0.8224620f * r + 0.1775380f * g);
            p[1] = toneOf(0.0331942f * r + 0.9668058f * g);
            p[2] = toneOf(0.0170826f * r + 0.0723974f * g + 0.9105199f * b);
        }
    });
}

/// What was drawn, once that is done. `quality` is for JPEG, and 0 makes it a
/// PNG. `region` is in pixels.
NSData *encoded(id<MTLTexture> target, id<MTLCommandBuffer> commands, CGRect region, float quality) {
    [commands commit];
    [commands waitUntilCompleted];
    if (commands.error) { NSLog(@"%@", commands.error); return nil; }
    const size_t w = target.width, h = target.height;
    NSMutableData *half = [NSMutableData dataWithLength:w * h * 8];
    [target getBytes:half.mutableBytes bytesPerRow:w * 8 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    NSMutableData *rgba = [NSMutableData dataWithLength:w * h * 4];
    const __fp16 *src = half.bytes;
    uint8_t *dst = rgba.mutableBytes;
    // What sRGB doesn't have is below 0 or above 1.
    const bool wide = greenTexture && colorFinish.bend[3] > 0;
    if (wide) toDisplayP3(half.mutableBytes, w * h);
    const float dim = exp2f(-dimmed);
    for (size_t i = 0; i < w * h * 4; i++) {
        float v = MAX((float)src[i], 0);
        if (dimmed && i % 4 != 3) {
            v = (v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f)) * dim;
            v = v <= 0.0031308f ? v * 12.92f : 1.055f * powf(v, 1 / 2.4f) - 0.055f;
        }
        dst[i] = (uint8_t)(MIN(v, 1) * 255 + 0.5f);
    }

    CGDataProviderRef data = CGDataProviderCreateWithCFData((__bridge CFDataRef)rgba);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(wide ? kCGColorSpaceDisplayP3 : kCGColorSpaceSRGB);
    CGImageRef image = CGImageCreate(w, h, 8, 32, w * 4, space, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrderDefault, data, NULL, false, kCGRenderingIntentDefault);
    CGImageRef part = CGImageCreateWithImageInRect(image, region);
    NSMutableData *out = [NSMutableData new];
    UTType *type = quality > 0 ? UTTypeJPEG : UTTypePNG;
    CGImageDestinationRef file = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, (__bridge CFStringRef)type.identifier, 1, NULL);
    NSDictionary *how = quality > 0 ? @{(__bridge id)kCGImageDestinationLossyCompressionQuality : @(quality)} : nil;
    if (part) CGImageDestinationAddImage(file, part, (__bridge CFDictionaryRef)how);
    const bool ok = part && CGImageDestinationFinalize(file);
    CFRelease(file);
    CGImageRelease(part);
    CGImageRelease(image);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(data);
    return ok ? out : nil;
}

NSData *pngOf(id<MTLTexture> target, id<MTLCommandBuffer> commands) {
    return encoded(target, commands, CGRectMake(0, 0, target.width, target.height), 0);
}

/// Only the picture, or black without one.
static void drawPicture(id<MTLTexture> target, id<MTLCommandBuffer> commands, const FcImageView *image, bool own_before) {
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
    encoder = [commands renderCommandEncoderWithDescriptor:pass];
    screen = (Screen){{target.width, target.height}, 1, 0};
    if (image) fc_submit(&(FcFrame){.has_image = true, .own_before = own_before, .image = *image});
    [encoder endEncoding];
    encoder = nil;
}

/// Only the picture, as a PNG, or a JPEG with a `quality` above 0.
NSData *pictureData(const FcImageView *image, bool own_before, uint32_t w, uint32_t h, float quality) {
    id<MTLTexture> target = newTexture(kFormat, w, h, false, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    if (!target) return nil;
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    drawPicture(target, commands, image, own_before);
    return encoded(target, commands, CGRectMake(0, 0, w, h), quality);
}

// ---- video ------------------------------------------------------------------

/// How the picture goes on a frame of video, with the room for HDR it has there.
static bool videoPicture(const FcVideo *v, FcImageView *image, bool *own_before) {
    const float now = room, best = bestRoom;
    room = bestRoom = MAX(1, v->peak / FC_WHITE_NITS);
    const bool any = fc_app_video(v->width, v->height, image, own_before);
    room = now;
    bestRoom = best;
    return any;
}

/// Draws a frame and packs it into `out`. `image` is null for a black one.
static void encodeVideo(const FcVideo *v, const FcImageView *image, bool own_before, id<MTLTexture> target, id<MTLBuffer> out, id<MTLCommandBuffer> commands) {
    const FcColorFinish shown = colorFinish, before = beforeFinish;
    colorFinish = v->peak > 0 ? hdrVideoFinish : videoFinish;
    beforeFinish = v->peak > 0 ? beforeHdrFinish : beforeVideoFinish;
    FcVideo how = *v;
    // With the curve of sRGB, the tones are what is sent.
    how.light = greenTexture && (v->peak > 0 || v->gamma > 0);
    if (!how.light) colorFinish.bend[3] = beforeFinish.bend[3] = 0;
    drawPicture(target, commands, image, own_before);
    colorFinish = shown;
    beforeFinish = before;
    id<MTLComputePipelineState> pack = v->rgb ? videoRgb : videoYuv;
    id<MTLComputeCommandEncoder> compute = [commands computeCommandEncoder];
    [compute setComputePipelineState:pack];
    [compute setTexture:target atIndex:0];
    [compute setBytes:&how length:sizeof how atIndex:0];
    [compute setBuffer:out offset:0 atIndex:1];
    [compute dispatchThreads:MTLSizeMake(v->rgb ? v->width : (v->width + 5) / 6, v->height, 1)
        threadsPerThreadgroup:MTLSizeMake(pack.threadExecutionWidth, 8, 1)];
    [compute endEncoding];
}

static id<MTLTexture> videoTarget;
static id<MTLBuffer> videoFrame;
static bool videoBusy, videoMissed; // a frame is on its way, and another was wanted since

/// Sends the picture to the video monitor, if there is one and something in it
/// changed. After the window was drawn, which brings all that is needed up to date.
void sendVideo(void) {
    if (videoBusy) { videoMissed = true; return; }
    bool fresh = false;
    const FcVideo *v = fc_monitor_video(&fresh);
    if (!v || !videoRgb || !videoYuv) return;
    static FcImageView last;
    static bool lastAny, lastOwn;
    static NSUInteger lastUploads;
    FcImageView image;
    memset(&image, 0, sizeof image);
    bool own = false;
    const bool any = videoPicture(v, &image, &own);
    if (!fresh && any == lastAny && own == lastOwn && uploads == lastUploads && !memcmp(&image, &last, sizeof image)) return;
    last = image;
    lastAny = any;
    lastOwn = own;
    lastUploads = uploads;
    const size_t size = (size_t)v->row * v->height;
    if (videoTarget.width != v->width || videoTarget.height != v->height)
        videoTarget = newTexture(kFormat, v->width, v->height, false, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
    if (videoFrame.length != size) videoFrame = [device newBufferWithLength:size options:MTLResourceStorageModeShared];
    if (!videoTarget || !videoFrame) return;
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    encodeVideo(v, any ? &image : NULL, own, videoTarget, videoFrame, commands);
    videoBusy = true;
    id<MTLBuffer> frame = videoFrame;
    [commands addCompletedHandler:^(id<MTLCommandBuffer> c) {
        dispatch_async(dispatch_get_main_queue(), ^{
            fc_monitor_show(frame.contents, size, ^{
                videoBusy = false;
                if (videoMissed) fc_request_redraw();
                videoMissed = false;
            });
        });
    }];
    [commands commit];
}

bool fc_headless_video(const char *path, FcVideo v) {
    @autoreleasepool {
        v.row = v.rgb ? (v.width + 63) / 64 * 256 : (v.width + 47) / 48 * 128;
        FcImageView image;
        bool own = false;
        const bool any = videoPicture(&v, &image, &own);
        id<MTLTexture> target = newTexture(kFormat, v.width, v.height, false, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        id<MTLBuffer> out = [device newBufferWithLength:(size_t)v.row * v.height options:MTLResourceStorageModeShared];
        if (!target || !out || !videoRgb || !videoYuv) return false;
        id<MTLCommandBuffer> commands = [queue commandBuffer];
        encodeVideo(&v, any ? &image : NULL, own, target, out, commands);
        [commands commit];
        [commands waitUntilCompleted];
        return !commands.error && [[NSData dataWithBytesNoCopy:out.contents length:out.length freeWhenDone:NO] writeToFile:@(path) atomically:NO];
    }
}

bool fc_copy_picture(const FcImageView *view, bool own_before, uint32_t w, uint32_t h) {
    @autoreleasepool {
        NSData *png = pictureData(view, own_before, w, h, 0);
        // Older programs only take TIFF.
        NSData *tiff = png ? [NSBitmapImageRep imageRepWithData:png].TIFFRepresentation : nil;
        if (!tiff) return false;
        NSPasteboard *board = pasteboard ?: NSPasteboard.generalPasteboard;
        [board clearContents];
        NSPasteboardItem *item = [NSPasteboardItem new];
        [item setData:png forType:NSPasteboardTypePNG];
        [item setData:tiff forType:NSPasteboardTypeTIFF];
        return [board writeObjects:@[ item ]];
    }
}

static id<MTLTexture> newImage(const void *pixels, uint32_t w, uint32_t h) {
    id<MTLTexture> t = newTexture(MTLPixelFormatR16Float, w, h, true, MTLTextureUsageShaderRead);
    if (!t) return nil;
    [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:pixels bytesPerRow:w * 2];
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit generateMipmapsForTexture:t];
    [blit endEncoding];
    [commands commit];
    return t;
}

bool fc_upload_image(const void *pixels, uint32_t w, uint32_t h) {
    // A new texture each time: the GPU may still be reading the previous one.
    id<MTLTexture> t = newImage(pixels, w, h);
    if (t) {
        imageTexture = t;
        greenTexture = blueTexture = nil;
    }
    uploads++;
    return t != nil;
}

bool fc_upload_colors(const void *red, const void *green, const void *blue, uint32_t w, uint32_t h) {
    uploads++;
    id<MTLTexture> r = newImage(red, w, h), g = newImage(green, w, h), b = newImage(blue, w, h);
    if (!r || !g || !b) return false;
    imageTexture = r;
    greenTexture = g;
    blueTexture = b;
    return true;
}

void fc_upload_color_finish(const FcColorFinish *finish, const FcColorFinish *video, const FcColorFinish *hdr, const float *tables, size_t count) {
    uploads++;
    colorFinish = *finish;
    videoFinish = *video;
    hdrVideoFinish = *hdr;
    colorCurves = [device newBufferWithBytes:tables length:count * sizeof(float) options:MTLResourceStorageModeShared];
}

void fc_upload_color_look(const float *values, size_t count) {
    uploads++;
    colorLook = [device newBufferWithBytes:values length:count * sizeof(float) options:MTLResourceStorageModeShared];
}

void fc_upload_film_stock(const float *values, size_t count) {
    uploads++;
    filmStock = [device newBufferWithBytes:values length:count * sizeof(float) options:MTLResourceStorageModeShared];
}

int fc_test_colors(const char *shaders, const FcImageView *view, const FcColorFinish *finish, const float *tables, size_t count, const float *look, size_t look_count, const float *stock, size_t stock_count, const float *papers, size_t paper_count, const float *in, float *out, size_t n) {
    @autoreleasepool {
        id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
        if (!gpu) return 1;
        NSError *error = nil;
        id<MTLLibrary> lib = [gpu newLibraryWithSource:@(shaders) options:nil error:&error];
        id<MTLFunction> function = [lib newFunctionWithName:@"color_test"];
        id<MTLComputePipelineState> pipeline = function ? [gpu newComputePipelineStateWithFunction:function error:&error] : nil;
        if (!pipeline) {
            NSLog(@"Shaders: %@", error);
            return 2;
        }
        id<MTLBuffer> results = [gpu newBufferWithLength:n * 16 options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> commands = [[gpu newCommandQueue] commandBuffer];
        id<MTLComputeCommandEncoder> compute = [commands computeCommandEncoder];
        [compute setComputePipelineState:pipeline];
        [compute setBuffer:[gpu newBufferWithBytes:finish length:sizeof *finish options:MTLResourceStorageModeShared] offset:0 atIndex:0];
        [compute setBuffer:[gpu newBufferWithBytes:tables length:count * sizeof(float) options:MTLResourceStorageModeShared] offset:0 atIndex:1];
        [compute setBuffer:[gpu newBufferWithBytes:in length:n * 16 options:MTLResourceStorageModeShared] offset:0 atIndex:2];
        [compute setBuffer:results offset:0 atIndex:3];
        [compute setBuffer:[gpu newBufferWithBytes:look length:look_count * sizeof(float) options:MTLResourceStorageModeShared] offset:0 atIndex:4];
        [compute setBytes:view length:sizeof *view atIndex:5];
        [compute setBuffer:[gpu newBufferWithBytes:papers length:paper_count * sizeof(float) options:MTLResourceStorageModeShared] offset:0 atIndex:6];
        [compute setBuffer:[gpu newBufferWithBytes:stock length:stock_count * sizeof(float) options:MTLResourceStorageModeShared] offset:0 atIndex:7];
        [compute dispatchThreads:MTLSizeMake(n, 1, 1) threadsPerThreadgroup:MTLSizeMake(MIN(n, pipeline.maxTotalThreadsPerThreadgroup), 1, 1)];
        [compute endEncoding];
        [commands commit];
        [commands waitUntilCompleted];
        if (commands.error) return 2;
        memcpy(out, results.contents, n * 16);
        return 0;
    }
}

void fc_upload_before_finish(const FcColorFinish *finish, const FcColorFinish *video, const FcColorFinish *hdr, const float *tables, size_t count, const float *look, size_t look_count) {
    uploads++;
    beforeColors = beforeLook = nil;
    if (!finish) return;
    beforeFinish = *finish;
    beforeVideoFinish = *video;
    beforeHdrFinish = *hdr;
    beforeLook = [device newBufferWithBytes:look length:look_count * sizeof(float) options:MTLResourceStorageModeShared];
    if (beforeLook) beforeColors = [device newBufferWithBytes:tables length:count * sizeof(float) options:MTLResourceStorageModeShared];
}

bool fc_upload_before_colors(const void *red, const void *green, const void *blue, uint32_t w, uint32_t h) {
    uploads++;
    for (int i = 0; i < 3; i++) beforeScan[i] = nil; // before making the next, as they are large
    if (!red) return false;
    const void *planes[3] = {red, green, blue};
    for (int i = 0; i < 3; i++) if (!(beforeScan[i] = newImage(planes[i], w, h))) {
        for (int k = 0; k < i; k++) beforeScan[k] = nil;
        return false;
    }
    return true;
}

bool fc_upload_before(const void *pixels, uint32_t w, uint32_t h) {
    uploads++;
    beforeTexture = nil;
    if (pixels) beforeTexture = newImage(pixels, w, h);
    return beforeTexture != nil;
}

void fc_upload_layer(int layer, const void *pixels, uint32_t w, uint32_t h) {
    uploads++;
    const uint16_t none[4] = {0};
    if (!pixels) {
        pixels = none;
        w = h = 1;
        betweenTexture = nil;
    }
    layerTextures[layer] = nil; // before making the next, as they are large
    if (layer != FC_LAYER_BANDS && layer != FC_LAYER_CALM && layer != FC_LAYER_GLOW && layer != FC_LAYER_GLOW_ABOVE) {
        layerTextures[layer] = newImage(pixels, w, h);
        return;
    }
    layerTextures[layer] = newTexture(MTLPixelFormatRGBA16Float, w, h, false, MTLTextureUsageShaderRead);
    [layerTextures[layer] replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:pixels bytesPerRow:w * 8];
}

static void runLayer(id<MTLCommandBuffer> commands, id<MTLComputePipelineState> pipeline, const FcLayerRecipe *recipe, const int32_t step[2], MTLSize group, NSArray<id<MTLTexture>> *textures, id<MTLTexture> to) {
    id<MTLComputeCommandEncoder> compute = [commands computeCommandEncoder];
    [compute setComputePipelineState:pipeline];
    [compute setBytes:recipe length:sizeof *recipe atIndex:0];
    [compute setBytes:step length:2 * sizeof *step atIndex:1];
    [compute setTexture:to atIndex:0];
    for (NSUInteger i = 0; i < textures.count; i++) [compute setTexture:textures[i] atIndex:1 + i];
    [compute dispatchThreads:MTLSizeMake(to.width, to.height, 1) threadsPerThreadgroup:group];
    [compute endEncoding];
}

static id<MTLTexture> passingTexture(id<MTLDevice> gpu, NSUInteger w, NSUInteger h) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:w height:h mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    return [gpu newTextureWithDescriptor:d];
}

// Must do what Layers and InColors in src/pipeline/detail/detail.zig do for exports.
static bool makeLayer(id<MTLCommandBuffer> commands, const LayerPipelines *with, const FcLayerRecipe *recipe, NSArray<id<MTLTexture>> *planes, id<MTLTexture> __strong *kept, id<MTLTexture> to) {
    id<MTLDevice> gpu = commands.device;
    const NSUInteger w = to.width, h = to.height;
    const int32_t across[2] = {1, 0}, down[2] = {0, 1};
    const MTLSize usual = MTLSizeMake(32, 8, 1), line = MTLSizeMake(FC_GROUP_ALONG, FC_GROUP_ASIDE, 1), column = MTLSizeMake(FC_GROUP_ASIDE, FC_GROUP_ALONG, 1);
    if (recipe->reach > 0) {
        id<MTLTexture> between = *kept;
        if (between.width != w || between.height != h) {
            *kept = nil;
            *kept = between = passingTexture(gpu, w, h);
        }
        if (!between) return false;
        runLayer(commands, with->across, recipe, across, line, planes, between);
        runLayer(commands, with->down, recipe, down, column, [planes arrayByAddingObject:between], to);
        return true;
    }
    id<MTLTexture> a = passingTexture(gpu, MAX(1, w / 4), MAX(1, h / 4)), b = passingTexture(gpu, MAX(1, w / 4), MAX(1, h / 4));
    if (!a || !b) return false;
    runLayer(commands, with->reduce, recipe, across, usual, planes, a);
    // Three times even is nearly a bell curve.
    for (int i = 0; i < 3; i++) {
        runLayer(commands, with->box, recipe, across, usual, @[a], b);
        runLayer(commands, with->box, recipe, down, usual, @[b], a);
    }
    runLayer(commands, with->enlarge, recipe, across, usual, [planes arrayByAddingObject:a], to);
    return true;
}

bool fc_make_layer(int layer, const FcLayerRecipe *recipe) {
    uploads++;
    if (!imageTexture) return false;
    // In monochrome the recipe has nothing of the last two.
    NSArray<id<MTLTexture>> *planes = @[imageTexture, greenTexture ?: imageTexture, blueTexture ?: imageTexture];
    // The last one again if it fits. Metal lets frames that still read it finish first.
    id<MTLTexture> t = layerTextures[layer];
    if (!(t.usage & MTLTextureUsageShaderWrite) || t.width != imageTexture.width || t.height != imageTexture.height) {
        layerTextures[layer] = t = nil; // before making the next, as they are large
        t = newTexture(MTLPixelFormatR16Float, imageTexture.width, imageTexture.height, true, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
    }
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    if (!t || !makeLayer(commands, &layerPipelines, recipe, planes, &betweenTexture, t)) return false;
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit generateMipmapsForTexture:t];
    [blit endEncoding];
    // Nothing waits for it here: what is drawn comes after it in the queue.
    [commands addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.error) NSLog(@"Layer: %@", done.error);
    }];
    [commands commit];
    layerTextures[layer] = t;
    return true;
}

int fc_test_layer(const char *shaders, const FcLayerRecipe *recipe, const void *const planes[3], uint32_t w, uint32_t h, void *out) {
    @autoreleasepool {
        id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
        if (!gpu) return 1;
        NSError *error = nil;
        id<MTLLibrary> lib = [gpu newLibraryWithSource:@(shaders) options:nil error:&error];
        if (!lib) {
            NSLog(@"Shaders: %@", error);
            return 2;
        }
        const LayerPipelines with = newLayerPipelines(lib);
        if (!with.across || !with.down || !with.reduce || !with.box || !with.enlarge) return 2;
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR16Float width:w height:h mipmapped:NO];
        d.storageMode = MTLStorageModeShared;
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        NSMutableArray<id<MTLTexture>> *in = [NSMutableArray array];
        for (int i = 0; i < 3; i++) {
            [in addObject:[gpu newTextureWithDescriptor:d]];
            [in[i] replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:planes[i] bytesPerRow:w * 2];
        }
        id<MTLTexture> to = [gpu newTextureWithDescriptor:d];
        id<MTLCommandBuffer> commands = [[gpu newCommandQueue] commandBuffer];
        id<MTLTexture> between = nil;
        if (!makeLayer(commands, &with, recipe, in, &between, to)) return 2;
        [commands commit];
        [commands waitUntilCompleted];
        if (commands.error) return 2;
        [to getBytes:out bytesPerRow:w * 2 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
        return 0;
    }
}

static void updateImage(id<MTLTexture> t, const void *pixels, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    if (!t) return;
    const size_t stride = t.width * 2;
    [t replaceRegion:MTLRegionMake2D(x, y, w, h) mipmapLevel:0 withBytes:(const char *)pixels + y * stride + x * 2 bytesPerRow:stride];
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit generateMipmapsForTexture:t];
    [blit endEncoding];
    [commands commit];
}

void fc_update_image(const void *pixels, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    uploads++;
    updateImage(imageTexture, pixels, x, y, w, h);
}

void fc_update_colors(const void *red, const void *green, const void *blue, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    uploads++;
    updateImage(imageTexture, red, x, y, w, h);
    updateImage(greenTexture, green, x, y, w, h);
    updateImage(blueTexture, blue, x, y, w, h);
}

void fc_upload_curve(const float *values, size_t count) {
    uploads++;
    curveBuffer = [device newBufferWithBytes:values length:count * sizeof(float) options:MTLResourceStorageModeShared];
}

void fc_upload_before_curve(const float *values, size_t count) {
    uploads++;
    beforeCurve = [device newBufferWithBytes:values length:count * sizeof(float) options:MTLResourceStorageModeShared];
}

void fc_upload_toning(const float *values, size_t count) {
    uploads++;
    toningBuffer = [device newBufferWithBytes:values length:count * sizeof(float) options:MTLResourceStorageModeShared];
}

void fc_upload_color_proof(const float *values, size_t count) {
    uploads++;
    colorProof = [device newBufferWithBytes:values length:count * sizeof(float) options:MTLResourceStorageModeShared];
}

void fc_upload_proof(const float *values, size_t count) {
    uploads++;
    proofBuffer = [device newBufferWithBytes:values length:count * sizeof(float) options:MTLResourceStorageModeShared];
}

void fc_upload_mask(uint32_t index, const uint16_t *values, uint32_t w, uint32_t h) {
    uploads++;
    const bool resized = maskTexture.width != w || maskTexture.height != h;
    if (resized || index >= maskTexture.arrayLength) {
        // Only as much memory as there are masks, or up to twice that.
        NSUInteger room = resized ? 1 : maskTexture.arrayLength;
        while (room <= index) room *= 2;
        id<MTLTexture> old = resized ? nil : maskTexture;
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR16Unorm width:w height:h mipmapped:NO];
        d.textureType = MTLTextureType2DArray;
        d.arrayLength = room;
        d.usage = MTLTextureUsageShaderRead;
        maskTexture = [device newTextureWithDescriptor:d];
        if (old) {
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
            [blit copyFromTexture:old sourceSlice:0 sourceLevel:0 toTexture:maskTexture destinationSlice:0 destinationLevel:0 sliceCount:old.arrayLength levelCount:1];
            [blit endEncoding];
            [commands commit];
            [commands waitUntilCompleted]; // or it could undo what is written next
        }
    }
    [maskTexture replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 slice:index withBytes:values bytesPerRow:w * 2 bytesPerImage:0];
}

void fc_upload_waveform(const uint8_t *values, uint32_t w, uint32_t h) {
    waveTexture = newTexture(MTLPixelFormatR8Unorm, w, h, false, MTLTextureUsageShaderRead);
    [waveTexture replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:values bytesPerRow:w];
}

void fc_upload_scope(int which, const uint32_t *pixels, uint32_t w, uint32_t h) {
    scopeTextures[which] = newTexture(MTLPixelFormatRGBA8Unorm, w, h, false, MTLTextureUsageShaderRead);
    [scopeTextures[which] replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:pixels bytesPerRow:w * 4];
}

void fc_upload_thumbnail(uint32_t slot, const uint8_t *pixels, uint32_t w, uint32_t h, const uint8_t *palette, const uint8_t *tints) {
    // Its alpha says whether the slot has tints.
    uint8_t row[256 * 4];
    memcpy(row, palette, sizeof row);
    if (tints) for (size_t i = 0; i < 256; i++) row[i * 4 + 3] = 0;
    [paletteTexture replaceRegion:MTLRegionMake2D(0, slot, 256, 1) mipmapLevel:0 withBytes:row bytesPerRow:256 * 4];
    const NSUInteger x = slot % FC_THUMB_ACROSS, y = slot / FC_THUMB_ACROSS;
    [thumbTexture replaceRegion:MTLRegionMake2D(x * FC_THUMB_SIZE, y * FC_THUMB_SIZE, w, h) mipmapLevel:0 withBytes:pixels bytesPerRow:w];
    if (tints) [tintTexture replaceRegion:MTLRegionMake2D(x * FC_TINT_SIZE, y * FC_TINT_SIZE, FC_TINT_SIZE, FC_TINT_SIZE) mipmapLevel:0 withBytes:tints bytesPerRow:FC_TINT_SIZE * 2];
}

void fc_load_fonts(float scale, const uint32_t *codepoints, size_t count, FcGlyph *out) {
    const size_t size = 2048;
    uint8_t *pixels = calloc(size * size, 1);
    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(pixels, size, size, 8, size, gray, kCGImageAlphaNone);
    CGColorSpaceRelease(gray);
    CGContextSetGrayFillColor(ctx, 1, 1);
    CGContextSetShouldSmoothFonts(ctx, false);
    NSFont *fonts[FC_FONT_COUNT] = {
        [NSFont monospacedDigitSystemFontOfSize:11.5 * scale weight:NSFontWeightRegular],
        [NSFont monospacedDigitSystemFontOfSize:11 * scale weight:NSFontWeightSemibold],
        [NSFont systemFontOfSize:22 * scale weight:NSFontWeightLight],
    };
    CGFloat x = 1, y = 1, row = 0;
    for (size_t f = 0; f < FC_FONT_COUNT; f++) {
        CTFontRef font = (__bridge CTFontRef)fonts[f];
        for (size_t i = 0; i < count; i++) {
            FcGlyph *g = &out[f * count + i];
            *g = (FcGlyph){0};
            unichar ch = (unichar)codepoints[i];
            CGGlyph glyph;
            if (!CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1)) continue;
            CGSize advance;
            CTFontGetAdvancesForGlyphs(font, kCTFontOrientationHorizontal, &glyph, &advance, 1);
            CGRect b = CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationHorizontal, &glyph, NULL, 1);
            g->advance = advance.width / scale;
            if (CGRectIsEmpty(b)) continue;
            CGFloat left = floor(b.origin.x) - 1, bottom = floor(b.origin.y) - 1;
            CGFloat w = ceil(CGRectGetMaxX(b)) + 1 - left, h = ceil(CGRectGetMaxY(b)) + 1 - bottom;
            if (x + w + 1 > size) { x = 1; y += row + 1; row = 0; }
            if (y + h + 1 > size) break;
            row = MAX(row, h);
            // The bitmap is stored top row first; CoreGraphics counts from the bottom.
            CGPoint pen = CGPointMake(x - left, size - y - h - bottom);
            CTFontDrawGlyphs(font, &glyph, &pen, 1, ctx);
            g->u0 = x / size; g->v0 = y / size; g->u1 = (x + w) / size; g->v1 = (y + h) / size;
            g->x = left / scale; g->y = -(bottom + h) / scale; g->w = w / scale; g->h = h / scale;
            x += w + 1;
        }
    }
    CGContextRelease(ctx);
    glyphTexture = newTexture(MTLPixelFormatR8Unorm, size, size, false, MTLTextureUsageShaderRead);
    [glyphTexture replaceRegion:MTLRegionMake2D(0, 0, size, size) mipmapLevel:0 withBytes:pixels bytesPerRow:size];
    free(pixels);
}
