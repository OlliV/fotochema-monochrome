#import <AppKit/AppKit.h>
#import <ColorSync/ColorSync.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <PDFKit/PDFKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <fcntl.h>
#import <sys/stat.h>
#import "monitoring.h"
#import "platform.h"
#import "text_keys.h"

typedef struct { float size[2]; float scale; float pad; } Screen;

// 16-bit float all the way to the compositor: smooth grey gradients are the
// whole point of this program, and 8 bits visibly band.
static const MTLPixelFormat kFormat = MTLPixelFormatRGBA16Float;

static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static id<MTLRenderPipelineState> imagePipeline, colorPipeline, uiPipeline;
static id<MTLComputePipelineState> videoRgb, videoYuv;
// What makes the layers of single pixels.
typedef struct { __strong id<MTLComputePipelineState> across, down, reduce, box, enlarge; } LayerPipelines;
static LayerPipelines layerPipelines;
static id<MTLTexture> betweenTexture; // for a narrow blur, kept for the next while there are such layers
static NSUInteger uploads; // counts what changes the picture, for the video monitor
static NSPasteboard *pasteboard; // nil for the usual one
static id<MTLTexture> imageTexture, maskTexture, glyphTexture, waveTexture, thumbTexture, tintTexture, paletteTexture, beforeTexture;
static id<MTLTexture> greenTexture, blueTexture; // with imageTexture as red, or nil in monochrome
static id<MTLTexture> layerTextures[FC_LAYERS];
static id<MTLTexture> scopeTextures[FC_SCOPES]; // of pictures in color
static id<MTLBuffer> curveBuffer, beforeCurve, toningBuffer, proofBuffer, colorProof;
static id<MTLBuffer> colorCurves; // for pictures in color, with
static FcColorFinish colorFinish, videoFinish, hdrVideoFinish;
static id<MTLBuffer> colorLook; // and the table of the process
// The same before editing. The scan is only another one if repairs were made.
static FcColorFinish beforeFinish, beforeVideoFinish, beforeHdrFinish;
static id<MTLBuffer> beforeColors, beforeLook;
static id<MTLTexture> beforeScan[3];

// State of the frame being drawn; set only while fc_app_render runs.
static id<MTLRenderCommandEncoder> encoder;
static Screen screen;
// How many times as bright as white what is drawn can get, now and at best.
static float room = 1, bestRoom = 1;
static float dimmed = 0; // stops, for pictures of the window without one

// ---- GPU --------------------------------------------------------------------

static id<MTLTexture> newTexture(MTLPixelFormat format, NSUInteger w, NSUInteger h, bool mips, MTLTextureUsage usage) {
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

static bool gpuInit(const char *shaders) {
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

static void drawInto(id<MTLTexture> target, id<MTLCommandBuffer> commands, bool second, float w, float h, float scale) {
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
    if (f->has_image && imageTexture && greenTexture && blueTexture && colorCurves && colorLook) {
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
static NSData *encoded(id<MTLTexture> target, id<MTLCommandBuffer> commands, CGRect region, float quality) {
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

static NSData *pngOf(id<MTLTexture> target, id<MTLCommandBuffer> commands) {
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
static NSData *pictureData(const FcImageView *image, bool own_before, uint32_t w, uint32_t h, float quality) {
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
static void sendVideo(void) {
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

int fc_test_colors(const char *shaders, const FcImageView *view, const FcColorFinish *finish, const float *tables, size_t count, const float *look, size_t look_count, const float *papers, size_t paper_count, const float *in, float *out, size_t n) {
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
    if (layer != FC_LAYER_BANDS && layer != FC_LAYER_CALM) {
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

// Must do what Layers and InColors in src/tools/detail.zig do for exports.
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

// ---- view -------------------------------------------------------------------

@interface EditorView : NSView <CALayerDelegate>
@property(nonatomic) BOOL dirty;
@property(nonatomic) NSCursor *cursor;
@end

static EditorView *view;        // the program
static EditorView *pictureView; // only the picture, over a whole screen, while that is wanted
static bool pictureCovers;      // it is on the program's screen, and all there is to see

/// Where dialogs belong.
static NSWindow *front(void) { return pictureCovers ? pictureView.window : view.window; }
/// One of the two has the keyboard, and no dialog or other window.
static bool haveKeys(void) { return view.window.keyWindow || pictureView.window.keyWindow; }

@implementation EditorView {
    CAMetalLayer *_metal;
    CADisplayLink *_link;
    NSTimer *_roomTimer; // while showing HDR
    BOOL _wideColor; // while showing colors that sRGB lacks
    CGFloat _drawnRoom;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    _cursor = NSCursor.arrowCursor;
    self.wantsLayer = YES;
    self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
    [self registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp | NSTrackingInVisibleRect | NSTrackingCursorUpdate
        owner:self userInfo:nil]];
    return self;
}

- (CALayer *)makeBackingLayer {
    _metal = [CAMetalLayer layer];
    _metal.device = device;
    _metal.pixelFormat = kFormat;
    _metal.delegate = self;
    // Tell the compositor what our values mean; it converts to the display profile.
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    _metal.colorspace = space;
    CGColorSpaceRelease(space);
    return _metal;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [_link invalidate];
    _link = [self displayLinkWithTarget:self selector:@selector(tick)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowDidChangeOcclusionStateNotification object:nil];
    if (self.window)
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(visibilityChanged) name:NSWindowDidChangeOcclusionStateNotification object:self.window];
    [self resized];
}

- (void)visibilityChanged { self.dirty = YES; }

/// macOS makes room for HDR little by little, and changes it with the
/// brightness of the screen, without telling.
- (void)setHdr:(BOOL)on {
    if (on == (_roomTimer != nil)) return;
    [_roomTimer invalidate];
    _roomTimer = nil;
    if (on) {
        __weak EditorView *weak = self;
        _roomTimer = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) {
            EditorView *v = weak;
            if (v && fabs(v.window.screen.maximumExtendedDynamicRangeColorComponentValue - v->_drawnRoom) > 0.01) v.dirty = YES;
        }];
        [NSRunLoop.mainRunLoop addTimer:_roomTimer forMode:NSRunLoopCommonModes];
    }
    _metal.wantsExtendedDynamicRangeContent = on;
    [self chooseSpace];
}

- (void)setWideColor:(BOOL)on {
    if (on == _wideColor) return;
    _wideColor = on;
    [self chooseSpace];
}

/// Values below 0 and above 1 only mean something in the extended one.
- (void)chooseSpace {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(_wideColor || _roomTimer ? kCGColorSpaceExtendedSRGB : kCGColorSpaceSRGB);
    _metal.colorspace = space;
    CGColorSpaceRelease(space);
    self.dirty = YES;
}

- (void)setDirty:(BOOL)dirty {
    _dirty = dirty;
    if (dirty) _link.paused = NO;
    if (dirty && self == view) pictureView.dirty = YES; // they show the same
}

- (void)tick {
    if (_dirty && !(self == view && pictureCovers)) [self drawNow:NO];
    else _link.paused = YES; // nothing to do: let the CPU and GPU sleep
}

- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self resized]; }
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; [self resized]; }

- (void)resized {
    if (!self.window) return;
    CGFloat scale = self.window.backingScaleFactor;
    _metal.contentsScale = scale;
    _metal.drawableSize = CGSizeMake(self.bounds.size.width * scale, self.bounds.size.height * scale);
    // While the user resizes, draw in step with the window edge so nothing
    // stretches. Otherwise wait for the display link: a frame presented in the
    // transaction that creates the window is silently lost.
    if (self.inLiveResize) [self drawNow:YES];
    else self.dirty = YES;
}

- (void)displayLayer:(CALayer *)layer { self.dirty = YES; }

- (void)drawNow:(BOOL)synchronous {
    if (_metal.drawableSize.width < 1 || _metal.drawableSize.height < 1) return;
    @autoreleasepool {
        _metal.presentsWithTransaction = synchronous;
        id<CAMetalDrawable> drawable = [_metal nextDrawable];
        if (!drawable) return;
        _dirty = NO;
        id<MTLCommandBuffer> commands = [queue commandBuffer];
        NSScreen *on = self.window.screen;
        _drawnRoom = on.maximumExtendedDynamicRangeColorComponentValue;
        room = MAX(1, _drawnRoom);
        bestRoom = MAX(1, on.maximumPotentialExtendedDynamicRangeColorComponentValue);
        drawInto(drawable.texture, commands, self == pictureView && !pictureCovers, self.bounds.size.width, self.bounds.size.height, _metal.contentsScale);
        room = bestRoom = 1;
        if (synchronous) {
            [commands commit];
            [commands waitUntilScheduled];
            [drawable present];
        } else {
            [commands presentDrawable:drawable];
            [commands commit];
        }
        if (self == view || pictureCovers) sendVideo();
    }
}

// ---- input

static __weak EditorView *eventView; // where the last one was
static bool penErases; // the end of the pen that came near last is its eraser

static uint32_t modifiers(NSEvent *e) {
    NSEventModifierFlags m = e.modifierFlags;
    return (m & NSEventModifierFlagShift ? FC_MOD_SHIFT : 0) | (m & NSEventModifierFlagCommand ? FC_MOD_CMD : 0) |
           (m & NSEventModifierFlagOption ? FC_MOD_ALT : 0);
}

/// What the pen is doing, for events that come from one.
static void addPen(NSEvent *e, FcEvent *out) {
    const NSEventType t = e.type;
    if (t != NSEventTypeLeftMouseDown && t != NSEventTypeLeftMouseUp && t != NSEventTypeLeftMouseDragged && t != NSEventTypeMouseMoved) return;
    if (e.subtype != NSEventSubtypeTabletPoint) return;
    // Without the right driver a pen may never tell its pressure, and has to
    // work as a mouse then.
    static bool tells;
    if (e.pressure > 0) tells = true;
    out->pen = tells;
    out->eraser = penErases;
    out->pressure = e.pressure;
}

- (void)send:(int)type event:(NSEvent *)e fill:(void (^)(FcEvent *))fill {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    FcEvent out = {.type = type, .x = p.x, .y = p.y, .mods = modifiers(e), .second = self == pictureView && !pictureCovers, .at = e.timestamp};
    addPen(e, &out);
    if (fill) fill(&out);
    eventView = self;
    fc_app_event(&out);
    view.dirty = YES;
}

- (void)mouseMoved:(NSEvent *)e { if (haveKeys()) [self send:FC_EVENT_MOVE event:e fill:nil]; }
- (void)mouseDragged:(NSEvent *)e { [self send:FC_EVENT_MOVE event:e fill:nil]; }
- (void)mouseExited:(NSEvent *)e { [self send:FC_EVENT_LEAVE event:e fill:nil]; }
- (void)rightMouseDown:(NSEvent *)e {
    fc_end_text();
    [self send:FC_EVENT_MENU event:e fill:nil];
}
- (void)mouseDown:(NSEvent *)e {
    if (e.modifierFlags & NSEventModifierFlagControl) return [self rightMouseDown:e];
    fc_end_text(); // a click elsewhere keeps what was typed
    [self send:FC_EVENT_DOWN event:e fill:^(FcEvent *o) { o->clicks = (int)e.clickCount; }];
}
- (void)mouseUp:(NSEvent *)e { [self send:FC_EVENT_UP event:e fill:nil]; }
- (void)magnifyWithEvent:(NSEvent *)e { [self send:FC_EVENT_MAGNIFY event:e fill:^(FcEvent *o) { o->magnify = e.magnification; }]; }
- (void)scrollWheel:(NSEvent *)e {
    CGFloat k = e.hasPreciseScrollingDeltas ? 1 : 12;
    [self send:FC_EVENT_SCROLL event:e fill:^(FcEvent *o) { o->dx = e.scrollingDeltaX * k; o->dy = e.scrollingDeltaY * k; }];
}
- (void)sendKey:(NSEvent *)e type:(int)type {
    NSString *s = e.charactersIgnoringModifiers.lowercaseString;
    if (!s.length) return;
    uint32_t key = [s characterAtIndex:0];
    if (key == 3) key = FC_KEY_ENTER; // keypad
    // Keyboard events carry no useful pointer position of their own.
    NSPoint p = [self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
    [self send:type event:e fill:^(FcEvent *o) { o->key = key; o->x = p.x; o->y = p.y; }];
}
- (void)keyDown:(NSEvent *)e { if (!e.isARepeat) [self sendKey:e type:FC_EVENT_KEY]; }
- (void)keyUp:(NSEvent *)e { [self sendKey:e type:FC_EVENT_KEY_UP]; }
// The pointer may show what a held key would do, before it moves.
- (void)flagsChanged:(NSEvent *)e {
    NSPoint p = [self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
    [self send:FC_EVENT_MOVE event:e fill:^(FcEvent *o) { o->x = p.x; o->y = p.y; }];
}
- (void)cursorUpdate:(NSEvent *)e { if (haveKeys()) [view.cursor set]; }

// ---- drag and drop

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return NSDragOperationCopy; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    NSURL *url = [NSURL URLFromPasteboard:info.draggingPasteboard];
    if (!url.isFileURL) return NO;
    fc_app_open(url.fileSystemRepresentation);
    self.dirty = YES;
    return YES;
}
@end

// ---- text field

@interface TextField : NSTextField <NSTextFieldDelegate>
@property BOOL cancelled, entered;
@end

static TextField *textField;

@implementation TextField
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    return (self.currentEditor && textKey(self.currentEditor, e)) || [super performKeyEquivalent:e];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)text doCommandBySelector:(SEL)command {
    if (command != @selector(cancelOperation:)) return NO;
    self.cancelled = YES;
    [self.window makeFirstResponder:self.superview];
    return YES;
}
- (void)controlTextDidEndEditing:(NSNotification *)n {
    if (textField != self) return;
    textField = nil;
    fc_app_text(self.cancelled ? NULL : self.stringValue.UTF8String, self.entered || [n.userInfo[@"NSTextMovement"] integerValue] == NSTextMovementReturn);
    view.dirty = YES;
    // Not while the window is still busy changing what has the keyboard.
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = self.window;
        NSResponder *now = window.firstResponder;
        BOOL mine = now == window || now == self || now == self.currentEditor;
        [self removeFromSuperview];
        if (mine && !textField) [window makeFirstResponder:view];
    });
}
@end

void fc_edit_text(const char *text, float x, float y, float w, float h) {
    if (!view) return;
    NSRect frame = NSMakeRect(x, y, w, h);
    if (textField) {
        if (!NSEqualRects(textField.frame, frame)) textField.frame = frame;
        return;
    }
    TextField *field = [[TextField alloc] initWithFrame:frame];
    field.delegate = field;
    field.stringValue = @(text) ?: @"";
    field.font = [NSFont systemFontOfSize:12];
    field.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    field.textColor = NSColor.whiteColor;
    field.backgroundColor = [NSColor colorWithSRGBRed:0.07 green:0.07 blue:0.07 alpha:1];
    field.bezeled = NO;
    field.focusRingType = NSFocusRingTypeNone;
    field.usesSingleLineMode = YES;
    field.cell.scrollable = YES;
    textField = field;
    [view addSubview:field];
    [view.window makeFirstResponder:field]; // which selects everything
}

void fc_end_text(void) {
    if (textField) [view.window makeFirstResponder:view];
}

void fc_type_text(const char *text) {
    if (!textField) return fc_app_text(text, true);
    textField.stringValue = @(text) ?: @"";
    textField.entered = YES;
    fc_end_text();
}

int fc_user_busy(void) {
    if (!view) return FC_USER_FREE;
    if (view.window.attachedSheet || pictureView.window.attachedSheet || NSApp.modalWindow) return FC_USER_ASKED;
    if (NSApp.active && NSEvent.pressedMouseButtons) return FC_USER_DRAGS;
    if (textField) return FC_USER_TYPES;
    return fc_fields_open() ? FC_USER_FILLS_IN : FC_USER_FREE;
}

bool fc_window_listens(void) {
    if (!view) return true;
    // A menu that is open has the run loop to itself.
    return NSApp.active && haveKeys() && fc_user_busy() == FC_USER_FREE && ![NSRunLoop.mainRunLoop.currentMode isEqualToString:NSEventTrackingRunLoopMode];
}

// ---- services ---------------------------------------------------------------

void fc_request_redraw(void) { view.dirty = YES; }

void fc_show_wide_color(bool on) {
    [view setWideColor:on];
    [pictureView setWideColor:on];
}

void fc_show_hdr(bool on) {
    [view setHdr:on];
    [pictureView setHdr:on];
}

float fc_hdr_room(float *best) {
    *best = bestRoom;
    return room;
}

void fc_request_redraw_in(double seconds) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ view.dirty = YES; });
}

void fc_wake(void) {
    if (!view) return; // headless runs poll instead
    dispatch_async(dispatch_get_main_queue(), ^{
        fc_app_wake();
        view.dirty = YES;
    });
}

static NSOpenPanel *raw_panel(void) {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    NSMutableArray<UTType *> *types = [NSMutableArray arrayWithObject:UTTypeRAWImage];
    for (NSString *ext in @[ @"3fr", @"fff", @"dng", @"tif" ]) {
        UTType *t = [UTType typeWithFilenameExtension:ext];
        if (t) [types addObject:t];
    }
    panel.allowedContentTypes = types;
    return panel;
}

void fc_show_open_dialog(void) {
    if (!view) return;
    // Leave the current event handler before running the panel.
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = raw_panel();
        panel.canChooseDirectories = YES; // to browse it
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            fc_app_open(panel.URL.fileSystemRepresentation);
            view.dirty = YES;
        }];
    });
}

// ---- file browser

bool fc_load_preview(const char *path, float *pixels, uint32_t max, uint32_t *width, uint32_t *height, int *turns) {
    @autoreleasepool {
        NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
        CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        if (!source) return false;
        NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
        switch ([info[(id)kCGImagePropertyOrientation] intValue]) {
        case 3: *turns = 2; break;
        case 6: *turns = 1; break;
        case 8: *turns = 3; break;
        default: *turns = 0;
        }
        NSDictionary *options = @{
            (id)kCGImageSourceCreateThumbnailFromImageIfAbsent : @YES, // rare, and slower
            (id)kCGImageSourceThumbnailMaxPixelSize : @(max),
            (id)kCGImageSourceCreateThumbnailWithTransform : @NO,
            (id)kCGImageSourceShouldCache : @NO,
        };
        CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
        CFRelease(source);
        if (!image) return false;
        const size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
        bool ok = w > 0 && h > 0 && w <= max && h <= max;
        if (ok) {
            CGColorSpaceRef linear = CGColorSpaceCreateWithName(kCGColorSpaceLinearGray);
            CGContextRef ctx = CGBitmapContextCreate(pixels, w, h, 32, w * 4, linear, (CGBitmapInfo)kCGImageAlphaNone | kCGBitmapFloatComponents | kCGBitmapByteOrder32Little);
            CGColorSpaceRelease(linear);
            ok = ctx != NULL;
            if (ok) {
                CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
                CGContextRelease(ctx);
            }
        }
        CGImageRelease(image);
        *width = (uint32_t)w;
        *height = (uint32_t)h;
        return ok;
    }
}

bool fc_file_info(const char *path, int64_t *modified, uint64_t *size, bool *offline) {
    struct stat s;
    if (stat(path, &s) != 0) return false;
    *modified = (int64_t)s.st_mtimespec.tv_sec * 1000000000 + s.st_mtimespec.tv_nsec;
    *size = (uint64_t)s.st_size;
    if (offline) *offline = (s.st_flags & SF_DATALESS) != 0;
    return true;
}

bool fc_same_file(const char *a, const char *b) {
    struct stat x, y;
    return stat(a, &x) == 0 && stat(b, &y) == 0 && x.st_dev == y.st_dev && x.st_ino == y.st_ino;
}

static NSProgress *download;

void fc_follow_download(const char *path) {
    static id subscriber;
    if (subscriber) [NSProgress removeSubscriber:subscriber];
    subscriber = nil;
    download = nil;
    if (!path) return;
    NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
    subscriber = [NSProgress addSubscriberForFileURL:url withPublishingHandler:^NSProgressUnpublishingHandler(NSProgress *p) {
        download = p;
        return ^{
            if (download == p) download = nil;
        };
    }];
}

float fc_download_share(void) {
    return download && !download.indeterminate ? (float)download.fractionCompleted : -1;
}

void fc_display_name(const char *name, char *out, size_t size) {
    @autoreleasepool {
        NSString *s = [NSFileManager.defaultManager stringWithFileSystemRepresentation:name length:strlen(name)];
        if (![s.precomposedStringWithCanonicalMapping getCString:out maxLength:size encoding:NSUTF8StringEncoding]) out[0] = 0;
    }
}

void fc_watch_folder(const char *path) {
    static dispatch_source_t watch;
    if (watch) dispatch_source_cancel(watch);
    watch = nil;
    const int fd = open(path, O_EVTONLY);
    if (fd < 0) return;
    watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)fd, DISPATCH_VNODE_WRITE, dispatch_get_main_queue());
    dispatch_source_set_cancel_handler(watch, ^{ close(fd); });
    dispatch_source_set_event_handler(watch, ^{
        // Changes tend to come in bursts; wait for the last.
        static NSTimer *timer;
        [timer invalidate];
        timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:NO block:^(NSTimer *t) { fc_app_folder_changed(); }];
    });
    dispatch_resume(watch);
}

void fc_cache_folder(char *out, size_t size) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *app = NSBundle.mainBundle.bundleIdentifier ?: @"fotochema-monochrome";
    if (![[caches URLByAppendingPathComponent:[app stringByAppendingPathComponent:@"thumbnails"]] getFileSystemRepresentation:out maxLength:size]) out[0] = 0;
}

void fc_support_folder(const char *name, char *out, size_t size) {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    if (![[[support URLByAppendingPathComponent:@"Fotochema Monochrome"] URLByAppendingPathComponent:@(name)] getFileSystemRepresentation:out maxLength:size]) out[0] = 0;
}

// ---- printer profiles

static ColorSyncProfileRef open_paper(NSURL *url) {
    ColorSyncProfileRef profile = ColorSyncProfileCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!profile) return NULL;
    NSData *kind = nil, *header = CFBridgingRelease(ColorSyncProfileCopyHeader(profile));
    if (header.length >= 16) kind = [header subdataWithRange:NSMakeRange(12, 4)];
    // The header comes in the byte order of this machine.
    const uint32_t printer = 'prtr';
    if (kind && memcmp(kind.bytes, &printer, 4) == 0) return profile;
    CFRelease(profile);
    return NULL;
}

typedef struct { FcPaper *out; size_t max, count; } Papers;
static bool add_paper(CFDictionaryRef dictionary, void *into) {
    Papers *p = into;
    NSDictionary *info = (__bridge NSDictionary *)dictionary;
    NSURL *url = info[(__bridge id)kColorSyncProfileURL];
    NSString *name = info[(__bridge id)kColorSyncProfileDescription];
    if (![info[(__bridge id)kColorSyncProfileClass] isEqual:(__bridge id)kColorSyncSigOutputClass] || !url.isFileURL) return true;
    if (p->count == p->max) return false;
    FcPaper *out = &p->out[p->count];
    if (![url getFileSystemRepresentation:out->path maxLength:sizeof out->path]) return true;
    if (!name.length || ![name getCString:out->name maxLength:sizeof out->name encoding:NSUTF8StringEncoding])
        strlcpy(out->name, url.lastPathComponent.UTF8String, sizeof out->name);
    p->count++;
    return true;
}

size_t fc_installed_papers(FcPaper *out, size_t max) {
    @autoreleasepool {
        Papers p = {out, max, 0};
        uint32_t seed = 0;
        ColorSyncIterateInstalledProfilesWithOptions(add_paper, &seed, &p, (__bridge CFDictionaryRef) @{(__bridge id)kColorSyncWaitForCacheReply : @YES}, NULL);
        return p.count;
    }
}

bool fc_paper_name(const char *path, char *name, size_t size) {
    @autoreleasepool {
        NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
        ColorSyncProfileRef profile = open_paper(url);
        if (!profile) return false;
        NSString *title = CFBridgingRelease(ColorSyncProfileCopyDescriptionString(profile));
        CFRelease(profile);
        if (!title.length || ![title getCString:name maxLength:size encoding:NSUTF8StringEncoding]) strlcpy(name, url.lastPathComponent.UTF8String, size);
        return true;
    }
}

static void choose_file(int command, const char *message, NSArray<NSString *> *extensions) {
    if (!view) return;
    NSString *text = @(message);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        NSMutableArray<UTType *> *types = [NSMutableArray new];
        for (NSString *ext in extensions) {
            UTType *t = [UTType typeWithFilenameExtension:ext];
            if (t) [types addObject:t];
        }
        panel.allowedContentTypes = types;
        panel.message = text;
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            fc_app_menu(command, panel.URL.fileSystemRepresentation);
            view.dirty = YES;
        }];
    });
}

void fc_choose_paper(int command, const char *message) { choose_file(command, message, @[ @"icc", @"icm" ]); }
void fc_choose_process(int command, const char *message) { choose_file(command, message, @[ @"dcp", @"cube", @"xmp", @"fcchart" ]); }

static NSDictionary *step(ColorSyncProfileRef profile, CFStringRef intent, CFStringRef way) {
    return @{
        (__bridge id)kColorSyncProfile : (__bridge id)profile,
        (__bridge id)kColorSyncRenderingIntent : (__bridge id)intent,
        (__bridge id)kColorSyncTransformTag : (__bridge id)way,
    };
}

bool fc_proof(const char *path, bool relative, bool wide, const float *rgb, size_t count, float *out, float *white) {
    @autoreleasepool {
        ColorSyncProfileRef paper = open_paper([NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil]);
        if (!paper) return false;
        ColorSyncProfileRef screen_ = ColorSyncProfileCreateWithName(wide ? kColorSyncDisplayP3Profile : kColorSyncSRGBProfile);
        // Three numbers of 16.16 bits after eight bytes, big-endian.
        NSData *tag = CFBridgingRelease(ColorSyncProfileCopyTag(paper, CFSTR("wtpt")));
        const uint8_t *b = tag.bytes;
        for (int i = 0; i < 3; i++) white[i] = tag.length < 20 ? 0 : (int32_t)((uint32_t)b[8 + i * 4] << 24 | b[9 + i * 4] << 16 | b[10 + i * 4] << 8 | b[11 + i * 4]) / 65536.0f;
        CFStringRef into = relative ? kColorSyncRenderingIntentRelative : kColorSyncRenderingIntentPerceptual;
        ColorSyncTransformRef transform = screen_ ? ColorSyncTransformCreate((__bridge CFArrayRef) @[
            step(screen_, into, kColorSyncTransformDeviceToPCS),
            step(paper, into, kColorSyncTransformPCSToDevice),
            step(paper, kColorSyncRenderingIntentRelative, kColorSyncTransformDeviceToPCS),
            step(screen_, kColorSyncRenderingIntentRelative, kColorSyncTransformPCSToDevice),
        ], NULL) : NULL;
        bool ok = false;
        if (transform) {
            const ColorSyncDataLayout layout = kColorSyncByteOrder32Little | kColorSyncAlphaNone;
            NSData *in = [NSData dataWithBytes:rgb length:count * 3 * sizeof(float)];
            ok = ColorSyncTransformConvert(transform, count, 1, out, kColorSync32BitFloat, layout, in.length, in.bytes, kColorSync32BitFloat, layout, in.length, NULL);
            CFRelease(transform);
        }
        if (screen_) CFRelease(screen_);
        CFRelease(paper);
        return ok;
    }
}

// ---- lens profiles

void fc_choose_raw(int command, const char *message, const char *start) {
    if (!view) return;
    NSString *text = @(message), *from = @(start);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = raw_panel();
        panel.message = text;
        if (from.length) panel.directoryURL = [NSURL fileURLWithPath:from isDirectory:YES];
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            fc_app_menu(command, panel.URL.fileSystemRepresentation);
            view.dirty = YES;
        }];
    });
}

void fc_choose_folder(int command, const char *message, const char *start) {
    if (!view) return;
    NSString *text = @(message), *from = @(start);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.canChooseDirectories = YES;
        panel.canChooseFiles = NO;
        panel.message = text;
        panel.prompt = @"Use Folder";
        if (from.length) panel.directoryURL = [NSURL fileURLWithPath:from isDirectory:YES];
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            fc_app_menu(command, panel.URL.fileSystemRepresentation);
            view.dirty = YES;
        }];
    });
}

void fc_get_setting(const char *key, char *out, size_t size) {
    NSString *value = [NSUserDefaults.standardUserDefaults stringForKey:@(key)] ?: @"";
    if (![value getCString:out maxLength:size encoding:NSUTF8StringEncoding]) out[0] = 0;
}

static bool keeps_settings;
void fc_keep_settings(void) { keeps_settings = true; }

void fc_set_setting(const char *key, const char *value) {
    if (!keeps_settings) return;
    [NSUserDefaults.standardUserDefaults setObject:@(value) forKey:@(key)];
}

void fc_set_setting_for_run(const char *key, const char *value) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *run = [[defaults volatileDomainForName:NSArgumentDomain] mutableCopy] ?: [NSMutableDictionary new];
    run[@(key)] = @(value);
    [defaults setVolatileDomain:run forName:NSArgumentDomain];
}

static NSMenu *submenu(NSMenu *menu, NSMutableDictionary<NSString *, NSMenu *> *known, NSString *key, const char *title) {
    NSMenu *found = known[key];
    if (found) return found;
    NSString *name = @(title) ?: @"?";
    NSMenuItem *holder = [menu addItemWithTitle:name action:nil keyEquivalent:@""];
    found = [[NSMenu alloc] initWithTitle:name];
    holder.submenu = found;
    known[key] = found;
    return found;
}

void fc_popup_menu(const FcMenuItem *items, size_t count, float x, float y) {
    if (!view || fc_assistant_is_acting()) {
        for (size_t i = 0; i < count; i++) {
            const FcMenuItem it = items[i];
            if (!it.title) { fprintf(stderr, "  --\n"); continue; }
            fprintf(stderr, "  %d %s%s%s%s%s\n", it.command, it.group ?: "", it.group ? " > " : "", it.title, it.checked ? " [checked]" : "", it.disabled ? " [disabled]" : "");
        }
        return;
    }
    NSMenu *menu = [NSMenu new];
    NSMutableDictionary<NSString *, NSMenu *> *known = [NSMutableDictionary new];
    for (size_t i = 0; i < count; i++) {
        const FcMenuItem it = items[i];
        if (!it.title) { [menu addItem:NSMenuItem.separatorItem]; continue; }
        NSMenu *target = menu;
        if (it.group) {
            NSString *key = [NSString stringWithFormat:@"%s", it.group];
            target = submenu(menu, known, key, it.group);
            if (it.subgroup) target = submenu(target, known, [key stringByAppendingFormat:@"\n%s", it.subgroup], it.subgroup);
        }
        NSMenuItem *item = [target addItemWithTitle:@(it.title) ?: @"?" action:@selector(menuChoice:) keyEquivalent:@""];
        item.target = NSApp.delegate;
        item.tag = it.command;
        item.state = it.checked;
        if (it.disabled) item.action = nil; // which AppKit shows as disabled
        if (it.value) item.representedObject = [NSData dataWithBytes:it.value length:strlen(it.value) + 1];
    }
    // Leave the current event handler before the menu takes over.
    dispatch_async(dispatch_get_main_queue(), ^{
        EditorView *in = eventView.window.visible ? eventView : view;
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(x, y) inView:in];
    });
}

// ---- export

// Copied from the app.
static NSMutableArray<NSString *> *presetNames;
static NSMutableData *presetOptions;
static NSMutableIndexSet *presetsFixed;

// The options of the export dialog. Remembers the last choice.
@interface ExportOptions : NSObject <NSTextFieldDelegate>
@property(nonatomic) NSView *box;
@property(nonatomic) NSButton *ok;  // enabled while the options can be used
@property(nonatomic) NSPopUpButton *preset, *format, *resize, *sharpen, *strength, *color, *gamut, *jxlHdr, *place, *insert, *existing;
@property(nonatomic) NSButton *lossless, *hdr, *enlarge, *chooseFolder, *inSubfolder;
@property(nonatomic) NSSlider *quality;
@property(nonatomic) NSTextField *qualityLabel, *size, *unit, *folderLabel, *subfolder, *pattern, *example, *presetNote;
@property(nonatomic) NSGridRow *folderRow;
@property(nonatomic) NSString *folder;             // for FC_PLACE_FOLDER
@property(nonatomic) NSArray<NSButton *> *include; // in the order of the FC_INCLUDE_ bits
@property(nonatomic) NSString *chosen;             // preset, nil once something was changed
@property(nonatomic) NSString *base;               // preset the options started from, changed or not
@property(nonatomic) NSInteger unitShown;
@property(nonatomic) BOOL keeps; // in the Settings window: every change is remembered at once
@end

static __weak ExportOptions *openOptions;
static ExportOptions *exportDefaults; // shown in the Settings window

static void copyText(char *to, size_t size, NSString *s) {
    const char *utf8 = s.UTF8String ?: "";
    size_t n = strlen(utf8);
    if (n >= size) {
        n = size - 1;
        while (n > 0 && ((unsigned char)utf8[n] & 0xc0) == 0x80) n--; // not in the middle of a character
    }
    memcpy(to, utf8, n);
    to[n] = 0;
}

@implementation ExportOptions
- (NSPopUpButton *)popup:(NSArray<NSString *> *)titles {
    NSPopUpButton *p = [NSPopUpButton new];
    [p addItemsWithTitles:titles];
    p.target = self;
    p.action = @selector(changed:);
    return p;
}
- (NSTextField *)field:(CGFloat)width {
    NSTextField *f = [NSTextField textFieldWithString:@""];
    [f.widthAnchor constraintEqualToConstant:width].active = YES;
    f.delegate = self;
    return f;
}
- (instancetype)init {
    self = [super init];
    NSUserDefaults *saved = NSUserDefaults.standardUserDefaults;
    [saved registerDefaults:@{@"exportFormat" : @(FC_FORMAT_TIFF), @"exportQuality" : @90, @"exportLossless" : @NO, @"exportInclude" : @7,
                              @"exportSize" : @2048, @"exportHdr" : @YES, @"exportStrength" : @1, @"exportSubfolder" : @"Exports", @"exportPattern" : @"{name}"}];
    _preset = [NSPopUpButton new];
    _preset.target = self;
    _preset.action = @selector(choosePreset:);

    _place = [self popup:@[ @"Choose folder later", @"Same folder as the RAW", @"Specific folder" ]]; // in FC_PLACE order
    _folderLabel = [NSTextField labelWithString:@""];
    _folderLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [_folderLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_folderLabel.widthAnchor constraintLessThanOrEqualToConstant:280].active = YES;
    _chooseFolder = [NSButton buttonWithTitle:@"Choose…" target:self action:@selector(pickFolder:)];
    _inSubfolder = [NSButton checkboxWithTitle:@"Put in subfolder:" target:self action:@selector(changed:)];
    _subfolder = [self field:180];
    _pattern = [self field:230];
    _insert = [NSPopUpButton new];
    _insert.pullsDown = YES;
    [_insert addItemWithTitle:@"Insert"];
    const char *token, *what;
    for (size_t i = 0; fc_app_export_token(i, &token, &what); i++) {
        NSMenuItem *item = [_insert.menu addItemWithTitle:[NSString stringWithFormat:@"%s   {%s}", what, token] action:nil keyEquivalent:@""];
        item.representedObject = [NSString stringWithFormat:@"{%s}", token];
    }
    _insert.target = self;
    _insert.action = @selector(insertToken:);
    _example = [NSTextField wrappingLabelWithString:@""];
    _example.textColor = NSColor.secondaryLabelColor;
    _example.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [_example.widthAnchor constraintEqualToConstant:350].active = YES;
    _existing = [self popup:@[ @"Add a number to the new one", @"Replace it", @"Skip the picture", @"Ask each time" ]]; // in FC_EXISTING order

    _format = [self popup:@[ @"TIFF, 16-bit", @"JPEG XL, 16-bit", @"JPEG" ]]; // in FC_FORMAT order
    _lossless = [NSButton checkboxWithTitle:@"Lossless" target:self action:@selector(changed:)];
    _quality = [NSSlider sliderWithValue:90 minValue:30 maxValue:99 target:self action:@selector(changed:)];
    [_quality.widthAnchor constraintEqualToConstant:170].active = YES;
    _qualityLabel = [NSTextField labelWithString:@"99"];
    [_qualityLabel.widthAnchor constraintEqualToConstant:24].active = YES;
    _resize = [self popup:@[ @"Full size", @"Long edge", @"Short edge", @"Megapixels", @"Percent" ]]; // in FC_RESIZE order
    _size = [NSTextField textFieldWithString:@""];
    [_size.widthAnchor constraintEqualToConstant:60].active = YES;
    _size.target = self;
    _size.action = @selector(changed:);
    NSNumberFormatter *number = [NSNumberFormatter new];
    number.numberStyle = NSNumberFormatterDecimalStyle;
    number.usesGroupingSeparator = NO;
    number.maximumFractionDigits = 1;
    number.minimum = @0.1;
    number.maximum = @65500;
    _size.formatter = number;
    _unit = [NSTextField labelWithString:@"px"];
    _enlarge = [NSButton checkboxWithTitle:@"Enlarge if smaller" target:self action:@selector(changed:)];
    _sharpen = [self popup:@[ @"None", @"Screen", @"Matte paper", @"Glossy paper" ]]; // in FC_SHARPEN order
    _strength = [self popup:@[ @"Low", @"Standard", @"High" ]];

    _color = [self popup:@[ @"Only if toned", @"Always greyscale" ]]; // in FC_COLOR order
    _gamut = [self popup:@[ @"sRGB", @"Display P3" ]]; // in FC_GAMUT order
    _gamut.toolTip = @"Of pictures in color. Those in monochrome are always in sRGB.";

    _hdr = [NSButton checkboxWithTitle:@"For pictures that have it on" target:self action:@selector(changed:)];
    _jxlHdr = [self popup:@[ @"None", @"Gain map, which macOS doesn’t show", @"In HDR only" ]]; // in FC_JXL_HDR order

    NSMutableArray *include = [NSMutableArray new];
    for (NSString *title in @[ @"Camera and caption", @"Location", @"Copyright" ]) [include addObject:[NSButton checkboxWithTitle:title target:self action:@selector(changed:)]];
    _include = include;

    NSTextField *(^name)(NSString *) = ^(NSString *s) { return [NSTextField labelWithString:s]; };
    NSStackView *(^row)(NSArray *) = ^(NSArray *views) {
        NSStackView *s = [NSStackView stackViewWithViews:views];
        s.alignment = NSLayoutAttributeFirstBaseline;
        s.detachesHiddenViews = YES;
        return s;
    };
    _presetNote = [NSTextField wrappingLabelWithString:@""];
    _presetNote.textColor = NSColor.secondaryLabelColor;
    _presetNote.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [_presetNote.widthAnchor constraintEqualToConstant:350].active = YES;
    NSTextField *(^heading)(NSString *) = ^(NSString *s) {
        NSTextField *t = [NSTextField labelWithString:s];
        t.font = [NSFont boldSystemFontOfSize:NSFont.smallSystemFontSize];
        t.textColor = NSColor.secondaryLabelColor;
        return t;
    };
    NSGridView *grid = [NSGridView gridViewWithViews:@[
        @[ name(@"Preset:"), _preset ],
        @[ NSGridCell.emptyContentView, _presetNote ],
        @[ NSGridCell.emptyContentView, heading(@"WHERE FILES GO") ],
        @[ name(@"Export to:"), _place ],
        @[ NSGridCell.emptyContentView, row(@[ _folderLabel, _chooseFolder ]) ],
        @[ NSGridCell.emptyContentView, row(@[ _inSubfolder, _subfolder ]) ],
        @[ name(@"File name:"), row(@[ _pattern, _insert ]) ],
        @[ NSGridCell.emptyContentView, _example ],
        @[ name(@"If it exists:"), _existing ],
        @[ NSGridCell.emptyContentView, heading(@"FILES") ],
        @[ name(@"Format:"), row(@[ _format, _lossless ]) ],
        @[ name(@"Quality:"), row(@[ _quality, _qualityLabel ]) ],
        @[ name(@"Color:"), _color ],
        @[ name(@"Color space:"), _gamut ],
        @[ name(@"HDR:"), row(@[ _hdr, _jxlHdr ]) ],
        @[ name(@"Size:"), row(@[ _resize, _size, _unit, _enlarge ]) ],
        @[ name(@"Sharpen for:"), row(@[ _sharpen, _strength ]) ],
        @[ name(@"Metadata:"), row(include) ],
    ]];
    _folderRow = [grid rowAtIndex:4];
    [grid rowAtIndex:2].topPadding = [grid rowAtIndex:9].topPadding = 12;
    [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    grid.rowAlignment = NSGridRowAlignmentFirstBaseline;
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    _box = [NSView new];
    _box.translatesAutoresizingMaskIntoConstraints = NO;
    [_box addSubview:grid];
    [NSLayoutConstraint activateConstraints:@[
        [grid.topAnchor constraintEqualToAnchor:_box.topAnchor constant:14],
        [grid.bottomAnchor constraintEqualToAnchor:_box.bottomAnchor constant:-14],
        [grid.centerXAnchor constraintEqualToAnchor:_box.centerXAnchor],
        [grid.leadingAnchor constraintGreaterThanOrEqualToAnchor:_box.leadingAnchor constant:20],
        [grid.widthAnchor constraintEqualToConstant:470],
        [_box.widthAnchor constraintEqualToConstant:520],
    ]];
    [self reload];
    return self;
}
- (void)reload {
    NSUserDefaults *saved = NSUserDefaults.standardUserDefaults;
    const float size = [saved floatForKey:@"exportSize"];
    FcExportOptions o = {
        .format = (int)[saved integerForKey:@"exportFormat"],
        .quality = [saved floatForKey:@"exportQuality"],
        .lossless = [saved boolForKey:@"exportLossless"],
        .include = (int)[saved integerForKey:@"exportInclude"],
        .resize = (int)[saved integerForKey:@"exportResize"],
        .size = size > 0 ? size : 2048,
        .enlarge = [saved boolForKey:@"exportEnlarge"],
        .sharpen = (int)[saved integerForKey:@"exportSharpen"],
        .strength = (int)[saved integerForKey:@"exportStrength"],
        .color = (int)[saved integerForKey:@"exportColor"],
        .gamut = (int)[saved integerForKey:@"exportGamut"],
        .hdr = [saved boolForKey:@"exportHdr"],
        .jxl_hdr = (int)[saved integerForKey:@"exportJxlHdr"],
        .place = (int)[saved integerForKey:@"exportPlace"],
        .in_subfolder = [saved boolForKey:@"exportInSubfolder"],
        .existing = (int)[saved integerForKey:@"exportExisting"],
    };
    copyText(o.folder, sizeof o.folder, [saved stringForKey:@"exportFolder"]);
    copyText(o.subfolder, sizeof o.subfolder, [saved stringForKey:@"exportSubfolder"]);
    copyText(o.pattern, sizeof o.pattern, [saved stringForKey:@"exportPattern"]);
    [self show:o];
    _chosen = [saved stringForKey:@"exportPreset"];
    _base = [saved stringForKey:@"exportBase"] ?: _chosen;
    [self listPresets];
}
static void choose(NSPopUpButton *p, NSInteger i) { [p selectItemAtIndex:MIN(MAX(i, 0), p.numberOfItems - 1)]; }
- (void)show:(FcExportOptions)o {
    choose(_format, o.format);
    _lossless.state = o.lossless;
    _quality.doubleValue = o.quality;
    choose(_resize, o.resize);
    _unitShown = _resize.indexOfSelectedItem;
    _size.floatValue = o.size;
    _enlarge.state = o.enlarge;
    choose(_sharpen, o.sharpen);
    choose(_strength, o.strength);
    choose(_color, o.color);
    choose(_gamut, o.gamut);
    _hdr.state = o.hdr;
    choose(_jxlHdr, o.jxl_hdr);
    for (NSUInteger i = 0; i < _include.count; i++) _include[i].state = o.include >> i & 1;
    choose(_place, o.place);
    _folder = @(o.folder) ?: @"";
    _inSubfolder.state = o.in_subfolder;
    _subfolder.stringValue = @(o.subfolder) ?: @"";
    _pattern.stringValue = @(o.pattern) ?: @"";
    choose(_existing, o.existing);
    [self update:nil];
}
- (FcExportOptions)options {
    [_size validateEditing];
    int bits = 0;
    for (NSUInteger i = 0; i < _include.count; i++) bits |= (_include[i].state == NSControlStateValueOn) << i;
    FcExportOptions o = {
        .format = (int)_format.indexOfSelectedItem,
        .quality = _quality.floatValue,
        .lossless = _lossless.state == NSControlStateValueOn,
        .include = bits,
        .resize = (int)_resize.indexOfSelectedItem,
        .size = _size.floatValue > 0 ? _size.floatValue : 2048,
        .enlarge = _enlarge.state == NSControlStateValueOn,
        .sharpen = (int)_sharpen.indexOfSelectedItem,
        .strength = (int)_strength.indexOfSelectedItem,
        .color = (int)_color.indexOfSelectedItem,
        .gamut = (int)_gamut.indexOfSelectedItem,
        .hdr = _hdr.state == NSControlStateValueOn,
        .jxl_hdr = (int)_jxlHdr.indexOfSelectedItem,
        .place = (int)_place.indexOfSelectedItem,
        .in_subfolder = _inSubfolder.state == NSControlStateValueOn,
        .existing = (int)_existing.indexOfSelectedItem,
    };
    copyText(o.folder, sizeof o.folder, _folder);
    copyText(o.subfolder, sizeof o.subfolder, _subfolder.stringValue);
    copyText(o.pattern, sizeof o.pattern, _pattern.stringValue);
    return o;
}
// Where files go and their names aren't part of the presets that come with the app.
- (bool)aboutPlace:(id)sender {
    return sender == _place || sender == _inSubfolder || sender == _subfolder || sender == _pattern || sender == _existing || sender == _insert || sender == _chooseFolder;
}
- (bool)chosenIsFixed {
    const NSUInteger at = _chosen ? [presetNames indexOfObject:_chosen] : NSNotFound;
    return at != NSNotFound && [presetsFixed containsIndex:at];
}
- (void)changed:(id)sender {
    if (!([self aboutPlace:sender] && [self chosenIsFixed])) _chosen = nil;
    if (sender == _resize) {
        // Pixels mean nothing as megapixels, so begin with something sensible.
        const NSInteger now = _resize.indexOfSelectedItem;
        const bool pixels = now == FC_RESIZE_LONG || now == FC_RESIZE_SHORT, were = _unitShown == FC_RESIZE_LONG || _unitShown == FC_RESIZE_SHORT;
        if (now != FC_RESIZE_OFF && now != _unitShown && !(pixels && were)) _size.floatValue = pixels ? 2048 : now == FC_RESIZE_PERCENT ? 50 : 12;
        if (now != FC_RESIZE_OFF) _unitShown = now;
    }
    if (sender == _place && _place.indexOfSelectedItem == FC_PLACE_FOLDER && !_folder.length) [self pickFolder:sender];
    [self update:sender];
    [self listPresets];
    if (_keeps) [self remember];
}
- (void)controlTextDidChange:(NSNotification *)note {
    [self changed:note.object];
}
- (void)insertToken:(id)sender {
    NSString *token = _insert.selectedItem.representedObject;
    if (!token) return;
    NSText *editor = _pattern.currentEditor;
    if (editor) [editor insertText:token];
    else _pattern.stringValue = [_pattern.stringValue stringByAppendingString:token];
    [self changed:_insert];
}
- (void)pickFolder:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.canCreateDirectories = YES;
    panel.prompt = @"Choose";
    if (_folder.length) panel.directoryURL = [NSURL fileURLWithPath:_folder isDirectory:YES];
    if ([panel runModal] == NSModalResponseOK) {
        _folder = @(panel.URL.fileSystemRepresentation);
        if (![self chosenIsFixed]) _chosen = nil;
    } else if (!_folder.length) {
        choose(_place, FC_PLACE_LATER);
    }
    [self update:sender];
    [self listPresets];
    if (_keeps) [self remember];
}
- (void)update:(id)sender {
    const NSInteger f = _format.indexOfSelectedItem, r = _resize.indexOfSelectedItem;
    _lossless.hidden = f != FC_FORMAT_JXL;
    _quality.enabled = f == FC_FORMAT_JPEG || (f == FC_FORMAT_JXL && !_lossless.state);
    _qualityLabel.stringValue = _quality.enabled ? [NSString stringWithFormat:@"%.0f", _quality.doubleValue] : @"–";
    _size.hidden = _unit.hidden = r == FC_RESIZE_OFF;
    _enlarge.hidden = r == FC_RESIZE_OFF || r == FC_RESIZE_PERCENT;
    if (r == FC_RESIZE_PERCENT) _enlarge.state = NSControlStateValueOff;
    _unit.stringValue = r == FC_RESIZE_PERCENT ? @"%" : r == FC_RESIZE_MEGAPIXELS ? @"MP" : @"px";
    _jxlHdr.hidden = f != FC_FORMAT_JXL;
    _hdr.hidden = f == FC_FORMAT_JXL;
    _hdr.enabled = f == FC_FORMAT_JPEG;
    _gamut.enabled = _color.indexOfSelectedItem != FC_COLOR_NEVER;
    _strength.hidden = _sharpen.indexOfSelectedItem == FC_SHARPEN_OFF;
    _folderRow.hidden = _place.indexOfSelectedItem != FC_PLACE_FOLDER;
    _folderLabel.stringValue = _folder.length ? [_folder stringByAbbreviatingWithTildeInPath] : @"No folder chosen";
    _subfolder.enabled = _inSubfolder.state == NSControlStateValueOn;
    const FcExportOptions o = self.options;
    char example[1024];
    const bool usable = fc_app_export_example(&o, example, sizeof example);
    _example.stringValue = @(example) ?: @"";
    _example.textColor = usable ? NSColor.secondaryLabelColor : NSColor.systemRedColor;
    _ok.enabled = usable;
}
// ---- presets
- (void)listPresets {
    if (_chosen && ![presetNames containsObject:_chosen]) _chosen = nil;
    if (_base && ![presetNames containsObject:_base]) _base = nil;
    NSMenu *menu = [NSMenu new];
    if (!_chosen) [menu addItemWithTitle:_base ? [NSString stringWithFormat:@"%@ (changed)", _base] : @"Custom" action:nil keyEquivalent:@""];
    for (NSUInteger i = 0; i < presetNames.count; i++) {
        if (i > 0 && [presetsFixed containsIndex:i - 1] && ![presetsFixed containsIndex:i]) [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *item = [menu addItemWithTitle:presetNames[i] action:nil keyEquivalent:@""];
        item.tag = i + 1;
    }
    [menu addItem:NSMenuItem.separatorItem];
    const NSUInteger base = _base ? [presetNames indexOfObject:_base] : NSNotFound;
    const bool own = base != NSNotFound && ![presetsFixed containsIndex:base];
    if (own && !_chosen) [menu addItemWithTitle:[NSString stringWithFormat:@"Update “%@”", _base] action:nil keyEquivalent:@""].tag = -3;
    [menu addItemWithTitle:@"Save as Preset…" action:nil keyEquivalent:@""].tag = -1;
    if (own) [menu addItemWithTitle:[NSString stringWithFormat:@"Delete “%@”…", _base] action:nil keyEquivalent:@""].tag = -2;
    const NSUInteger at = _chosen ? [presetNames indexOfObject:_chosen] : NSNotFound;
    _preset.menu = menu;
    if (_chosen) [_preset selectItemWithTag:at + 1]; else [_preset selectItemAtIndex:0];
    // Those that come with the app have only the files; one's own has both.
    if (at != NSNotFound && [presetsFixed containsIndex:at]) _presetNote.stringValue = @"Sets only what is under Files. Where files go stays as it is.";
    else if (_chosen) _presetNote.stringValue = @"Keeps everything below, where files go and the files.";
    else if (own) _presetNote.stringValue = [NSString stringWithFormat:@"Changed since “%@” was chosen. Update saves everything below into it.", _base];
    else _presetNote.stringValue = @"Save as Preset keeps everything below, where files go and the files.";
}
// Shows a preset. Those that come with the app leave the place and names alone.
- (void)showPreset:(NSUInteger)at {
    FcExportOptions o = ((const FcExportOptions *)presetOptions.bytes)[at];
    if ([presetsFixed containsIndex:at]) {
        const FcExportOptions now = self.options;
        o.place = now.place;
        memcpy(o.folder, now.folder, sizeof o.folder);
        o.in_subfolder = now.in_subfolder;
        memcpy(o.subfolder, now.subfolder, sizeof o.subfolder);
        memcpy(o.pattern, now.pattern, sizeof o.pattern);
        o.existing = now.existing;
    }
    [self show:o];
}
- (void)choosePreset:(id)sender {
    const NSInteger tag = _preset.selectedItem.tag;
    if (tag > 0) {
        _chosen = _base = presetNames[tag - 1];
        [self showPreset:tag - 1];
    }
    [self listPresets]; // the menu shows the preset again, rather than the action
    if (tag == -1) [self savePreset];
    if (tag == -2) [self deletePreset];
    if (tag == -3) [self updatePreset];
    if (_keeps) [self remember];
}
- (void)savePreset {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Save these export settings as a preset";
    alert.informativeText = @"To change a preset you have, use Update in the menu instead.";
    [alert addButtonWithTitle:@"Save"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 230, 24)];
    field.placeholderString = @"Name";
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSString *name = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length) return;
    FcExportOptions o = self.options;
    const char *why = fc_app_export_preset(name.UTF8String, &o, false);
    if (why) return [self complain:@(why)];
    for (NSString *n in presetNames) if ([n caseInsensitiveCompare:name] == NSOrderedSame) _chosen = _base = n;
    [self listPresets];
    if (_keeps) [self remember];
}
- (void)updatePreset {
    FcExportOptions o = self.options;
    NSString *name = _base;
    const char *why = fc_app_export_preset(name.UTF8String, &o, true);
    if (why) return [self complain:@(why)];
    _chosen = _base = name;
    [self listPresets];
    if (_keeps) [self remember];
}
- (void)deletePreset {
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"Delete the preset “%@”?", _base];
    alert.informativeText = @"It is moved to the Trash.";
    [alert addButtonWithTitle:@"Delete"].hasDestructiveAction = YES;
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    const char *why = fc_app_export_preset(_base.UTF8String, NULL, false);
    if (why) [self complain:@(why)];
}
- (void)complain:(NSString *)why {
    NSAlert *alert = [NSAlert new];
    alert.messageText = why;
    [alert runModal];
}
- (void)remember {
    const FcExportOptions o = self.options;
    NSUserDefaults *saved = NSUserDefaults.standardUserDefaults;
    [saved setInteger:o.format forKey:@"exportFormat"];
    [saved setDouble:o.quality forKey:@"exportQuality"];
    [saved setBool:o.lossless forKey:@"exportLossless"];
    [saved setInteger:o.include forKey:@"exportInclude"];
    [saved setInteger:o.resize forKey:@"exportResize"];
    [saved setFloat:o.size forKey:@"exportSize"];
    [saved setBool:o.enlarge forKey:@"exportEnlarge"];
    [saved setInteger:o.sharpen forKey:@"exportSharpen"];
    [saved setInteger:o.strength forKey:@"exportStrength"];
    [saved setInteger:o.color forKey:@"exportColor"];
    [saved setInteger:o.gamut forKey:@"exportGamut"];
    [saved setBool:o.hdr forKey:@"exportHdr"];
    [saved setInteger:o.jxl_hdr forKey:@"exportJxlHdr"];
    [saved setInteger:o.place forKey:@"exportPlace"];
    [saved setObject:@(o.folder) forKey:@"exportFolder"];
    [saved setBool:o.in_subfolder forKey:@"exportInSubfolder"];
    [saved setObject:@(o.subfolder) forKey:@"exportSubfolder"];
    [saved setObject:@(o.pattern) forKey:@"exportPattern"];
    [saved setInteger:o.existing forKey:@"exportExisting"];
    [saved setObject:_chosen forKey:@"exportPreset"];
    [saved setObject:_base forKey:@"exportBase"];
    fc_app_colors_chosen();
}
@end

void fc_export_presets(const FcExportPreset *presets, size_t count) {
    presetNames = [NSMutableArray new];
    presetOptions = [NSMutableData new];
    presetsFixed = [NSMutableIndexSet new];
    for (size_t i = 0; i < count; i++) {
        [presetNames addObject:@(presets[i].name) ?: @"?"];
        [presetOptions appendBytes:&presets[i].options length:sizeof presets[i].options];
        if (presets[i].fixed) [presetsFixed addIndex:i];
    }
    [openOptions listPresets];
    [exportDefaults listPresets];
}

NSView *fc_export_defaults_view(void) {
    if (!exportDefaults) exportDefaults = [ExportOptions new];
    return exportDefaults.box;
}
void fc_export_defaults_reload(void) { [exportDefaults reload]; }
void fc_export_defaults_keep(void) { exportDefaults.keeps = YES; }

bool fc_headless_export(const char *path, const char *preset) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 300) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
        window.releasedWhenClosed = NO;
        window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        ExportOptions *options = [ExportOptions new];
        const NSUInteger at = [presetNames indexOfObject:@(preset)];
        if (at != NSNotFound) {
            options.chosen = presetNames[at];
            [options showPreset:at];
            [options listPresets];
        }
        NSView *content = options.box;
        window.contentView = content;
        [content layoutSubtreeIfNeeded];
        NSBitmapImageRep *image = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
        [window.appearance performAsCurrentDrawingAppearance:^{
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:image];
            [NSColor.windowBackgroundColor setFill];
            NSRectFill(content.bounds);
            [content cacheDisplayInRect:content.bounds toBitmapImageRep:image];
        }];
        return [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(path) atomically:YES];
    }
}

static bool asks; // headless, but with somebody to answer

void fc_choose(const char *title, const char *message, int command, const char *first, const char *first_value, const char *second, const char *second_value) {
    if ((!view && asks) || fc_assistant_is_acting()) {
        fprintf(stderr, "Asks: %s\n%s\n  menu:%d,%s  %s\n  menu:%d,%s  %s\n", title, message, command, first_value, first, command, second_value, second);
        return;
    }
    if (!view) return fc_app_menu(command, first_value);
    NSString *what = @(title), *why = @(message), *one = @(first), *other = @(second);
    NSString *one_value = @(first_value), *other_value = @(second_value);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *alert = [NSAlert new];
        alert.messageText = what;
        alert.informativeText = why;
        [alert addButtonWithTitle:one];
        [alert addButtonWithTitle:other];
        [alert addButtonWithTitle:@"Cancel"];
        [alert beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r == NSAlertFirstButtonReturn) fc_app_menu(command, one_value.UTF8String);
            else if (r == NSAlertSecondButtonReturn) fc_app_menu(command, other_value.UTF8String);
            view.dirty = YES;
        }];
    });
}

bool fc_can_ask(void) { return view || asks; }

void fc_confirm(const char *title, const char *message, const char *action) {
    if (!view && asks) {
        fprintf(stderr, "Asks: %s\n%s\n  cmd:confirmed  %s\n", title, message, action);
        return;
    }
    if (!view) return fc_app_command(FC_CMD_CONFIRMED);
    NSString *what = @(title), *why = @(message), *yes = @(action);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *alert = [NSAlert new];
        alert.messageText = what;
        alert.informativeText = why;
        [alert addButtonWithTitle:yes].hasDestructiveAction = YES;
        [alert addButtonWithTitle:@"Cancel"];
        [alert beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSAlertFirstButtonReturn) return;
            fc_app_command(FC_CMD_CONFIRMED);
            view.dirty = YES;
        }];
    });
}

void fc_inform(const char *title, const char *message) {
    if (!view || fc_assistant_is_working()) {
        printf("%s\n%s\n", title, message);
        fflush(stdout);
        return;
    }
    NSString *what = @(title), *why = @(message);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *alert = [NSAlert new];
        alert.messageText = what;
        alert.informativeText = why;
        [alert addButtonWithTitle:@"OK"];
        [alert beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            (void)r;
            view.dirty = YES;
        }];
    });
}

// Some folders in the cloud have a Trash of their own that doesn't work. From
// there a file is first moved to this disk, and then to the Trash of the Mac.
static BOOL trashFromHere(NSURL *url, NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *folder = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    if (![files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSURL *here = [folder URLByAppendingPathComponent:url.lastPathComponent isDirectory:NO];
    BOOL moved = [files moveItemAtURL:url toURL:here error:error];
    BOOL done = moved && [files trashItemAtURL:here resultingItemURL:nil error:error];
    // Never leave the only copy where nobody would look for it.
    if (moved && !done && ![files moveItemAtURL:here toURL:url error:nil]) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError userInfo:@{
            NSLocalizedDescriptionKey: [NSString stringWithFormat:@"It could not be moved to the Trash or put back, and is now at %@.", here.path] }];
        return NO;
    }
    rmdir(folder.fileSystemRepresentation); // only if it is empty
    return done;
}

bool fc_trash(const char *path, char *why, size_t size) {
    @autoreleasepool {
        NSFileManager *files = NSFileManager.defaultManager;
        NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
        NSError *error = nil;
        if ([files trashItemAtURL:url resultingItemURL:nil error:&error] && ![files fileExistsAtPath:url.path]) return true;
        if (error) NSLog(@"Not moved to the Trash directly: %@", error);
        error = nil;
        if (trashFromHere(url, &error)) return true;
        if (error) NSLog(@"Not moved to the Trash: %@", error);
        if (why && size > 0) strlcpy(why, error.localizedDescription.UTF8String ?: "", size);
        return false;
    }
}

void fc_show_in_finder(const char *const *paths, size_t count) {
    @autoreleasepool {
        NSMutableArray<NSURL *> *urls = [NSMutableArray new];
        for (size_t i = 0; i < count; i++) {
            if (!view) fprintf(stderr, "Show in Finder: %s\n", paths[i]);
            [urls addObject:[NSURL fileURLWithFileSystemRepresentation:paths[i] isDirectory:NO relativeToURL:nil]];
        }
        if (view && urls.count) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:urls];
    }
}

void fc_copy_text(const char *text) {
    if (!view) { fprintf(stderr, "Copied: %s\n", text); return; }
    @autoreleasepool {
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:@(text) ?: @"" forType:NSPasteboardTypeString];
    }
}

// The window of the export options, as a sheet.
@interface ExportSheet : NSWindow
@end
@implementation ExportSheet
- (void)cancelExport:(id)sender {
    [self.sheetParent endSheet:self returnCode:NSModalResponseCancel];
}
- (void)confirmExport:(id)sender {
    [self makeFirstResponder:nil]; // takes what is being typed
    [self.sheetParent endSheet:self returnCode:NSModalResponseOK];
}
@end

// Asks for the folder when the options leave it for later.
static void exportToChosenFolder(NSString *directory, FcExportOptions o) {
    static NSURL *last; // this session's choice wins over the RAW's folder
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.canCreateDirectories = YES;
    panel.directoryURL = last ?: [NSURL fileURLWithPath:directory isDirectory:YES];
    panel.message = @"Choose a folder for the exported files.";
    panel.prompt = @"Export";
    [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        last = panel.URL;
        fc_app_export(panel.URL.fileSystemRepresentation, &o);
        view.dirty = YES;
    }];
}

void fc_show_export_dialog(const char *directory, const char *message) {
    if (!view) return;
    NSString *dir = @(directory), *text = @(message);
    dispatch_async(dispatch_get_main_queue(), ^{
        ExportOptions *options = [ExportOptions new];
        openOptions = options;
        ExportSheet *sheet = [[ExportSheet alloc] initWithContentRect:NSMakeRect(0, 0, 520, 400) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
        sheet.releasedWhenClosed = NO;
        NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:nil action:nil];
        cancel.keyEquivalent = @"\e";
        NSButton *ok = [NSButton buttonWithTitle:@"Export" target:nil action:nil];
        ok.keyEquivalent = @"\r";
        options.ok = ok;
        cancel.target = ok.target = sheet;
        cancel.action = @selector(cancelExport:);
        ok.action = @selector(confirmExport:);
        NSStackView *buttons = [NSStackView stackViewWithViews:@[ cancel, ok ]];
        NSMutableArray *views = [NSMutableArray new];
        if (text.length) {
            NSTextField *title = [NSTextField labelWithString:text];
            title.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
            [views addObject:title];
        }
        [views addObjectsFromArray:@[ options.box, buttons ]];
        NSStackView *content = [NSStackView stackViewWithViews:views];
        content.orientation = NSUserInterfaceLayoutOrientationVertical;
        content.alignment = NSLayoutAttributeCenterX;
        content.edgeInsets = NSEdgeInsetsMake(16, 0, 16, 0);
        content.spacing = 4;
        [buttons.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20].active = YES;
        sheet.contentView = content;
        [options update:nil];
        [content layoutSubtreeIfNeeded];
        [sheet setContentSize:content.fittingSize];
        [front() beginSheet:sheet completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return; // `options` stays alive through this block
            [options remember];
            const FcExportOptions o = options.options;
            if (o.place == FC_PLACE_LATER) return exportToChosenFolder(dir, o);
            fc_app_export("", &o);
            view.dirty = YES;
        }];
    });
}

static NSAlert *existingAlert(NSString *path, bool batch, bool more) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"“%@” is already in “%@”", path.lastPathComponent, path.stringByDeletingLastPathComponent.lastPathComponent];
    alert.informativeText = @"Add a number to the new file to keep both, or replace the one that is there.";
    [alert addButtonWithTitle:@"Add a Number"];
    [alert addButtonWithTitle:@"Replace"].hasDestructiveAction = YES;
    if (batch) [alert addButtonWithTitle:@"Skip"];
    [alert addButtonWithTitle:batch ? @"Stop Exporting" : @"Cancel"].keyEquivalent = @"\e";
    if (more) {
        alert.showsSuppressionButton = YES;
        alert.suppressionButton.title = @"Do the same for the rest of this export";
    }
    return alert;
}

void fc_ask_existing(const char *path, bool batch, bool more) {
    if (!view) {
        fprintf(stderr, "%s is there already, so the export was stopped. Say what to do with exportanswer first\n", path);
        return fc_app_existing(-1, false);
    }
    NSString *file = @(path) ?: @"";
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *alert = existingAlert(file, batch, more);
        [NSApp requestUserAttention:NSInformationalRequest]; // the export waits
        [alert beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            const int answer = r == NSAlertFirstButtonReturn ? FC_EXISTING_NUMBER : r == NSAlertSecondButtonReturn ? FC_EXISTING_REPLACE
                : r == NSAlertThirdButtonReturn && batch ? FC_EXISTING_SKIP : -1;
            fc_app_existing(answer, more && alert.suppressionButton.state == NSControlStateValueOn);
            view.dirty = YES;
        }];
    });
}

bool fc_headless_ask_existing(const char *path, bool batch) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSAlert *alert = existingAlert(@"/Scans/Roll 12/Exports/B0002669.jpg", batch, batch);
        alert.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        [alert layout];
        NSView *content = alert.window.contentView;
        NSBitmapImageRep *image = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
        [alert.window.appearance performAsCurrentDrawingAppearance:^{
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:image];
            [NSColor.windowBackgroundColor setFill];
            NSRectFill(content.bounds);
            [content cacheDisplayInRect:content.bounds toBitmapImageRep:image];
        }];
        return [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(path) atomically:YES];
    }
}

uint8_t *fc_encode_image(const uint16_t *pixels, uint32_t w, uint32_t h, int channels, int format, float quality,
                         const uint8_t *icc, size_t icc_len, size_t *out_len) {
    @autoreleasepool {
        const size_t count = (size_t)w * h * channels;
        const bool jpeg = format == FC_FORMAT_JPEG;
        NSData *samples;
        if (jpeg) {
            NSMutableData *bytes = [NSMutableData dataWithLength:count];
            uint8_t *dst = bytes.mutableBytes;
            for (size_t i = 0; i < count; i++) dst[i] = (uint8_t)((pixels[i] * 255u + 32767u) / 65535u);
            samples = bytes;
        } else {
            samples = [NSData dataWithBytesNoCopy:(void *)pixels length:count * 2 freeWhenDone:NO];
        }
        CGColorSpaceRef space = CGColorSpaceCreateWithICCData((__bridge CFDataRef)[NSData dataWithBytes:icc length:icc_len]);
        CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)samples);
        const size_t depth = jpeg ? 8 : 16;
        const CGBitmapInfo info = (CGBitmapInfo)kCGImageAlphaNone | (jpeg ? kCGBitmapByteOrderDefault : kCGBitmapByteOrder16Little);
        CGImageRef image = space ? CGImageCreate(w, h, depth, depth * channels, w * channels * depth / 8, space, info, provider, NULL, false, kCGRenderingIntentDefault) : NULL;
        NSMutableData *out = [NSMutableData data];
        CGImageDestinationRef file = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out,
            (__bridge CFStringRef)(jpeg ? UTTypeJPEG : UTTypeTIFF).identifier, 1, NULL);
        bool ok = false;
        if (image && file) {
            NSDictionary *properties = jpeg ? @{(id)kCGImageDestinationLossyCompressionQuality : @(quality / 100)} : @{};
            CGImageDestinationAddImage(file, image, (__bridge CFDictionaryRef)properties);
            ok = CGImageDestinationFinalize(file);
        }
        if (file) CFRelease(file);
        CGImageRelease(image);
        CGDataProviderRelease(provider);
        CGColorSpaceRelease(space);
        uint8_t *result = ok ? malloc(out.length) : NULL;
        if (!result) return NULL;
        memcpy(result, out.bytes, out.length);
        *out_len = out.length;
        return result;
    }
}

// ---- contact sheets and single prints

static CGImageRef pdfImage(const FcPdfImage *m, CGColorSpaceRef grey, CGColorSpaceRef rgb) {
    const size_t channels = m->channels == 3 ? 3 : 1;
    const size_t length = (size_t)m->width * m->height * channels * 2;
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, m->pixels, length, NULL);
    const CGBitmapInfo info = (CGBitmapInfo)kCGImageAlphaNone | kCGBitmapByteOrder16Little;
    CGImageRef image = CGImageCreate(m->width, m->height, 16, 16 * channels, m->width * channels * 2, channels == 3 ? rgb : grey,
                                     info, provider, NULL, true, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    return image;
}

static void pdfText(CGContextRef pdf, const FcPdfText *t, float height) {
    CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, t->size, NULL);
    CGColorRef color = CGColorCreateGenericGray(t->grey, 1);
    NSDictionary *attributes = @{(id)kCTFontAttributeName : (__bridge id)font, (id)kCTForegroundColorAttributeName : (__bridge id)color};
    NSAttributedString *text = [[NSAttributedString alloc] initWithString:@(t->text) attributes:attributes];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)text);
    if (t->width > 0 && CTLineGetTypographicBounds(line, NULL, NULL, NULL) > t->width) {
        NSAttributedString *dots = [[NSAttributedString alloc] initWithString:@"…" attributes:attributes];
        CTLineRef token = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)dots);
        CTLineRef shorter = CTLineCreateTruncatedLine(line, t->width, kCTLineTruncationMiddle, token);
        CFRelease(token);
        if (shorter) {
            CFRelease(line);
            line = shorter;
        }
    }
    const double w = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
    const double x = t->x - (t->alignment == 1 ? w / 2 : t->alignment == 2 ? w : 0);
    CGContextSetTextMatrix(pdf, CGAffineTransformIdentity);
    CGContextSetTextPosition(pdf, x, height - t->y);
    CTLineDraw(line, pdf);
    CFRelease(line);
    CGColorRelease(color);
    CFRelease(font);
}

bool fc_write_pdf(const char *path, float width, float height, const FcPdfPage *pages, size_t count,
                  const uint8_t *grey_icc, size_t grey_len, const uint8_t *rgb_icc, size_t rgb_len, const char *title) {
    @autoreleasepool {
        CGRect media = CGRectMake(0, 0, width, height);
        NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
        NSDictionary *info = @{(id)kCGPDFContextTitle : @(title), (id)kCGPDFContextCreator : @"Fotochema Monochrome"};
        CGContextRef pdf = CGPDFContextCreateWithURL((__bridge CFURLRef)url, &media, (__bridge CFDictionaryRef)info);
        if (!pdf) return false;
        CGColorSpaceRef grey = CGColorSpaceCreateWithICCData((__bridge CFDataRef)[NSData dataWithBytes:grey_icc length:grey_len]);
        CGColorSpaceRef rgb = CGColorSpaceCreateWithICCData((__bridge CFDataRef)[NSData dataWithBytes:rgb_icc length:rgb_len]);
        bool ok = grey && rgb;
        for (size_t p = 0; ok && p < count; p++) {
            CGPDFContextBeginPage(pdf, NULL);
            CGContextSetInterpolationQuality(pdf, kCGInterpolationHigh);
            for (size_t i = 0; i < pages[p].image_count; i++) {
                const FcPdfImage *m = &pages[p].images[i];
                CGImageRef image = pdfImage(m, grey, rgb);
                if (!image) {
                    ok = false;
                    continue;
                }
                CGRect at = CGRectMake(m->rect[0], height - m->rect[3], m->rect[2] - m->rect[0], m->rect[3] - m->rect[1]);
                CGContextDrawImage(pdf, at, image);
                CGImageRelease(image);
                if (m->keyline > 0) {
                    // Just outside the picture, so none of it is covered.
                    CGContextSetGrayStrokeColor(pdf, 0, 1);
                    CGContextSetLineWidth(pdf, m->keyline);
                    CGContextStrokeRect(pdf, CGRectInset(at, -m->keyline / 2, -m->keyline / 2));
                }
            }
            for (size_t i = 0; i < pages[p].text_count; i++) pdfText(pdf, &pages[p].texts[i], height);
            CGPDFContextEndPage(pdf);
        }
        CGPDFContextClose(pdf);
        CGContextRelease(pdf);
        CGColorSpaceRelease(grey);
        CGColorSpaceRelease(rgb);
        if (!ok) unlink(path);
        return ok;
    }
}

void fc_print_pdf(const char *path, const char *title, float width, float height) {
    if (!view) {
        printf("Would print %s on paper of %.0f by %.0f points\n", path, width, height);
        return;
    }
    NSString *file = @(path), *name = @(title);
    dispatch_async(dispatch_get_main_queue(), ^{
        PDFDocument *document = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:file]];
        if (!document) return;
        NSPrintInfo *info = [NSPrintInfo.sharedPrintInfo copy];
        info.orientation = width > height ? NSPaperOrientationLandscape : NSPaperOrientationPortrait;
        info.paperSize = NSMakeSize(width, height);
        info.topMargin = info.bottomMargin = info.leftMargin = info.rightMargin = 0;
        info.horizontallyCentered = info.verticallyCentered = NO;
        NSPrintOperation *operation = [document printOperationForPrintInfo:info scalingMode:kPDFPrintPageScaleNone autoRotate:NO];
        operation.jobTitle = name;
        operation.showsPrintPanel = YES;
        operation.showsProgressPanel = YES;
        [operation runOperationModalForWindow:front() delegate:nil didRunSelector:NULL contextInfo:NULL];
    });
}

void fc_choose_save(int command, const char *message, const char *name, const char *start) {
    if (!view) return;
    NSString *text = @(message), *file = @(name), *from = @(start);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSSavePanel *panel = [NSSavePanel savePanel];
        panel.message = text;
        panel.nameFieldStringValue = file;
        panel.allowedContentTypes = @[ UTTypePDF ];
        if (from.length) panel.directoryURL = [NSURL fileURLWithPath:from isDirectory:YES];
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            fc_app_menu(command, panel.URL.fileSystemRepresentation);
            view.dirty = YES;
        }];
    });
}

void fc_save_soon(void) {
    if (!view) return; // headless runs save only when told to
    static NSTimer *timer;
    [timer invalidate];
    timer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:NO block:^(NSTimer *t) { fc_app_save(); }];
}

void fc_set_title(const char *title, const char *path) {
    view.window.title = @(title);
    view.window.representedURL = path ? [NSURL fileURLWithPath:@(path)] : nil;
}

void fc_set_cursor(int cursor) {
    if (!view) return;
    NSCursor *c;
    NSCursorFrameResizeDirections all = NSCursorFrameResizeDirectionsAll;
    switch (cursor) {
    case FC_CURSOR_CROSSHAIR: c = NSCursor.crosshairCursor; break;
    case FC_CURSOR_HAND: c = NSCursor.openHandCursor; break;
    case FC_CURSOR_GRAB: c = NSCursor.closedHandCursor; break;
    case FC_CURSOR_EW: c = [NSCursor frameResizeCursorFromPosition:NSCursorFrameResizePositionRight inDirections:all]; break;
    case FC_CURSOR_NS: c = [NSCursor frameResizeCursorFromPosition:NSCursorFrameResizePositionTop inDirections:all]; break;
    case FC_CURSOR_NWSE: c = [NSCursor frameResizeCursorFromPosition:NSCursorFrameResizePositionTopLeft inDirections:all]; break;
    case FC_CURSOR_NESW: c = [NSCursor frameResizeCursorFromPosition:NSCursorFrameResizePositionTopRight inDirections:all]; break;
    case FC_CURSOR_ROTATE: {
        static NSCursor *rotate;
        if (!rotate) {
            NSImage *symbol = [NSImage imageWithSystemSymbolName:@"arrow.triangle.2.circlepath" accessibilityDescription:nil];
            symbol = [symbol imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[ NSColor.whiteColor ]]];
            rotate = [[NSCursor alloc] initWithImage:symbol hotSpot:NSMakePoint(symbol.size.width / 2, symbol.size.height / 2)];
        }
        c = rotate;
        break;
    }
    default: c = NSCursor.arrowCursor;
    }
    if (view.cursor == c) return;
    view.cursor = c;
    [c set];
}

// ---- application ------------------------------------------------------------

// ---- full screen: a window of its own for the picture, so that the program's
// stays as it is. It may be on another screen, beside the program.

/// The screen chosen for it by name, or nil for the one the program is on.
static NSScreen *chosenScreen(void) {
    NSString *name = [NSUserDefaults.standardUserDefaults stringForKey:@"pictureScreen"];
    if (name.length) for (NSScreen *s in NSScreen.screens) if ([s.localizedName isEqualToString:name]) return s;
    return nil;
}

@interface PictureWindow : NSWindow
@end

@implementation PictureWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
- (void)performClose:(id)sender { fc_app_command(FC_CMD_FULLSCREEN); }
- (BOOL)validateMenuItem:(NSMenuItem *)item { return item.action == @selector(performClose:) || [super validateMenuItem:item]; }
- (void)becomeKeyWindow { [super becomeKeyWindow]; fc_app_second_has_keys(true); }
- (void)resignKeyWindow { [super resignKeyWindow]; fc_app_second_has_keys(false); }
- (NSRect)constrainFrameRect:(NSRect)frame toScreen:(NSScreen *)s { return frame; }
@end

/// Nothing of the system is to be seen on that screen while the program is in
/// front, but other programs are never kept from it.
static void yieldPicture(void) {
    const bool shown = pictureView && NSApp.active;
    // The menu bar still comes when the pointer goes to the top.
    if (!(NSApp.currentSystemPresentationOptions & NSApplicationPresentationFullScreen))
        NSApp.presentationOptions = shown && pictureCovers ? NSApplicationPresentationAutoHideDock | NSApplicationPresentationAutoHideMenuBar : NSApplicationPresentationDefault;
    // Beside the program its menu bar has to stay, so be above that of the other screen.
    pictureView.window.level = shown && !pictureCovers ? NSMainMenuWindowLevel + 1 : NSNormalWindowLevel;
}

static void placePicture(NSScreen *on) {
    NSRect frame = on.frame;
    frame.size.height -= on.safeAreaInsets.top; // beside the camera nothing can be seen
    [pictureView.window setFrame:frame display:YES];
}

static void closePicture(void) {
    if (!pictureView) return;
    NSWindow *window = pictureView.window;
    EditorView *closed = pictureView;
    dispatch_async(dispatch_get_main_queue(), ^{ (void)closed.dirty; }); // it may be what is handling the key
    const bool hadKeys = window.keyWindow || pictureCovers;
    pictureView = nil;
    pictureCovers = false;
    yieldPicture();
    [window orderOut:nil];
    window.contentView = nil; // which ends its display link
    if (hadKeys && NSApp.active) [view.window makeKeyAndOrderFront:nil];
    view.dirty = YES;
}

bool fc_set_fullscreen(bool on) {
    if (!view) { // script runs
        char name[8];
        fc_get_setting("pictureScreen", name, sizeof name);
        return on && name[0];
    }
    closePicture();
    if (!on) return false;
    NSScreen *home = view.window.screen ?: NSScreen.mainScreen;
    NSScreen *screen = chosenScreen() ?: home;
    PictureWindow *window = [[PictureWindow alloc] initWithContentRect:screen.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    window.excludedFromWindowsMenu = YES;
    window.animationBehavior = NSWindowAnimationBehaviorNone;
    window.backgroundColor = NSColor.blackColor;
    // Also where the user made the program itself full screen.
    window.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorFullScreenDisallowsTiling;
    window.title = view.window.title;
    EditorView *v = [[EditorView alloc] initWithFrame:NSMakeRect(0, 0, screen.frame.size.width, screen.frame.size.height)];
    pictureCovers = [screen isEqual:home];
    pictureView = v;
    window.contentView = v;
    [window makeFirstResponder:v];
    placePicture(screen);
    yieldPicture();
    if (pictureCovers) {
        [NSCursor setHiddenUntilMouseMoves:YES];
        [window makeKeyAndOrderFront:nil];
    } else [window orderFront:nil]; // the tools are in the other
    view.dirty = YES;
    return !pictureCovers;
}

@interface AppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation>
@end

@implementation AppDelegate
/// The screens the picture can have, by the names the system gives them.
- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    NSScreen *chosen = chosenScreen();
    NSString *name = [NSUserDefaults.standardUserDefaults stringForKey:@"pictureScreen"];
    NSMenuItem *same = [menu addItemWithTitle:@"Same Screen as the Program" action:@selector(pictureScreen:) keyEquivalent:@""];
    same.representedObject = @"";
    same.state = !name.length;
    [menu addItem:NSMenuItem.separatorItem];
    for (NSScreen *s in NSScreen.screens) {
        NSMenuItem *item = [menu addItemWithTitle:s.localizedName action:@selector(pictureScreen:) keyEquivalent:@""];
        item.representedObject = s.localizedName;
        item.state = [s isEqual:chosen];
    }
    if (name.length && !chosen) [menu addItemWithTitle:[name stringByAppendingString:@" (not connected)"] action:nil keyEquivalent:@""].state = NSControlStateValueOn;
}
- (void)pictureScreen:(NSMenuItem *)item {
    if (pictureView) fc_app_command(FC_CMD_FULLSCREEN);
    [NSUserDefaults.standardUserDefaults setObject:item.representedObject forKey:@"pictureScreen"];
    fc_app_command(FC_CMD_FULLSCREEN);
}
/// One was connected, disconnected or changed.
- (void)applicationDidChangeScreenParameters:(NSNotification *)n {
    if (!pictureView) return;
    NSScreen *home = view.window.screen ?: NSScreen.mainScreen;
    NSScreen *on = pictureCovers ? home : chosenScreen();
    if (on && [on isEqual:home] == pictureCovers) return placePicture(on);
    closePicture();
    fc_app_left_fullscreen();
}
/// The program's window lies behind the picture, and can't have the keyboard there.
- (void)windowDidBecomeKey:(NSNotification *)n {
    if (n.object == view.window && pictureCovers) dispatch_async(dispatch_get_main_queue(), ^{
        if (pictureCovers && view.window.keyWindow) [pictureView.window makeKeyAndOrderFront:nil];
    });
}
- (void)windowWillClose:(NSNotification *)n {
    if (n.object != view.window) return;
    closePicture();
    fc_app_left_fullscreen();
}
- (void)applicationDidResignActive:(NSNotification *)n { yieldPicture(); }
- (void)command:(NSMenuItem *)item {
    if (![self isAvailable:(int)item.tag]) return;
    fc_app_command((int)item.tag);
    view.dirty = YES;
}
/// While the Settings window is in front, only what changes no picture and no file,
/// as a shortcut pressed there is hardly meant for the picture behind it.
- (BOOL)isAvailable:(int)command {
    if (!fc_settings_have_keys()) return YES;
    switch (command) {
    case FC_CMD_GRID: case FC_CMD_LOUPE: case FC_CMD_EDIT: case FC_CMD_PRINT_PAGE:
    case FC_CMD_FIT: case FC_CMD_ACTUAL: case FC_CMD_ZOOM_IN: case FC_CMD_ZOOM_OUT:
    case FC_CMD_SPLIT: case FC_CMD_PROOF: case FC_CMD_CLIPPING: case FC_CMD_ZONES:
    case FC_CMD_FULLSCREEN: case FC_CMD_BROWSER: case FC_CMD_RESET_PANELS:
    case FC_CMD_NEXT: case FC_CMD_PREVIOUS: case FC_CMD_INSPECT: case FC_CMD_KEYS:
        return YES;
    default:
        return NO;
    }
}
- (void)menuChoice:(NSMenuItem *)item {
    NSData *value = item.representedObject;
    fc_app_menu((int)item.tag, value.bytes);
    view.dirty = YES;
}
- (void)open:(id)sender { fc_show_open_dialog(); }
- (void)settings:(id)sender { fc_show_settings(); }
- (BOOL)validateMenuItem:(NSMenuItem *)item { return item.action != @selector(command:) || ([self isAvailable:(int)item.tag] && fc_app_command_enabled((int)item.tag)); }
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
- (void)applicationDidBecomeActive:(NSNotification *)n {
    yieldPicture();
    fc_app_folder_changed();
    fc_monitor_use(); // another program may have let go of it
    fc_app_color_panel_use(); // likewise
}
// Not while there may be something typed in the other window.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (!fc_fields_open()) return NSTerminateNow;
    fc_attend_fields();
    return NSTerminateCancel;
}
- (BOOL)windowShouldClose:(NSWindow *)w {
    if (!fc_fields_open()) return YES;
    fc_attend_fields();
    return NO;
}
- (void)applicationWillTerminate:(NSNotification *)n {
    fc_end_text(); // keeps what was typed
    fc_monitor_end();
    fc_app_quit();
}
- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app { return YES; }
- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    if (!urls.firstObject.isFileURL) return;
    fc_app_open(urls.firstObject.fileSystemRepresentation);
    view.dirty = YES;
}
@end

static NSMenu *addMenu(NSMenu *bar, NSString *title) {
    NSMenuItem *holder = [bar addItemWithTitle:title action:nil keyEquivalent:@""];
    holder.submenu = [[NSMenu alloc] initWithTitle:title];
    return holder.submenu;
}

static void addCommand(NSMenu *menu, NSString *title, int command, NSString *key, NSEventModifierFlags mods) {
    NSMenuItem *item = [menu addItemWithTitle:title action:@selector(command:) keyEquivalent:key];
    item.keyEquivalentModifierMask = mods;
    item.tag = command;
}

static void buildMenus(void) {
    const NSEventModifierFlags cmd = NSEventModifierFlagCommand, shift = NSEventModifierFlagShift;
    NSMenu *bar = [NSMenu new];
    NSMenu *app = addMenu(bar, @"Fotochema Monochrome");
    [app addItemWithTitle:@"About Fotochema Monochrome" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Settings…" action:@selector(settings:) keyEquivalent:@","];
    [app addItem:NSMenuItem.separatorItem];
    NSApp.servicesMenu = addMenu(app, @"Services");
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Hide Fotochema Monochrome" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"].keyEquivalentModifierMask = cmd | NSEventModifierFlagOption;
    [app addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Quit Fotochema Monochrome" action:@selector(terminate:) keyEquivalent:@"q"];

    NSMenu *file = addMenu(bar, @"File");
    [file addItemWithTitle:@"Open…" action:@selector(open:) keyEquivalent:@"o"];
    addCommand(file, @"Export…", FC_CMD_EXPORT, @"e", cmd);
    addCommand(file, @"Save Print as PDF…", FC_CMD_SAVE_PDF, @"", 0);
    addCommand(file, @"Print…", FC_CMD_PRINT, @"p", cmd);
    [file addItem:NSMenuItem.separatorItem];
    addCommand(file, @"Next Picture", FC_CMD_NEXT, @"", 0);
    addCommand(file, @"Previous Picture", FC_CMD_PREVIOUS, @"", 0);
    NSMenu *rate = addMenu(file, @"Rating");
    for (int i = 0; i <= 5; i++) {
        NSString *stars = i ? [@"" stringByPaddingToLength:i withString:@"★" startingAtIndex:0] : @"None";
        addCommand(rate, [stars stringByAppendingFormat:@"  (key %d)", i], FC_CMD_RATE_0 + i, @"", 0);
    }
    [file addItem:NSMenuItem.separatorItem];
    addCommand(file, @"Reject or Keep  (key X)", FC_CMD_REJECT, @"", 0);
    addCommand(file, @"Delete Rejected Pictures…", FC_CMD_TRASH_REJECTED, @"", 0);
    [file addItem:NSMenuItem.separatorItem];
    addCommand(file, @"Delete Saved Edits…", FC_CMD_TRASH_EDITS, @"", 0);
    addCommand(file, @"Move to Trash…", FC_CMD_TRASH, [NSString stringWithFormat:@"%C", (unichar)NSBackspaceCharacter], cmd);
    [file addItem:NSMenuItem.separatorItem];
    [file addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];

    NSMenu *edit = addMenu(bar, @"Edit");
    addCommand(edit, @"Undo", FC_CMD_UNDO, @"z", cmd);
    addCommand(edit, @"Redo", FC_CMD_REDO, @"z", cmd | shift);
    [edit addItem:NSMenuItem.separatorItem];
    addCommand(edit, @"Copy Settings…", FC_CMD_COPY, @"c", cmd);
    addCommand(edit, @"Paste Settings", FC_CMD_PASTE, @"v", cmd);
    addCommand(edit, @"Copy Preview", FC_CMD_COPY_PICTURE, @"", 0);
    [edit addItem:NSMenuItem.separatorItem];
    addCommand(edit, @"Select All", FC_CMD_SELECT_ALL, @"a", cmd);
    addCommand(edit, @"Search Library…", FC_CMD_SEARCH, @"f", cmd | NSEventModifierFlagOption);

    NSMenu *image = addMenu(bar, @"Image");
    addCommand(image, @"New Version", FC_CMD_VERSION_NEW, @"'", cmd);
    addCommand(image, @"Delete Version…", FC_CMD_VERSION_DELETE, @"", 0);
    addCommand(image, @"Edit Metadata…", FC_CMD_INFO, @"i", cmd | shift);
    addCommand(image, @"Show RAW Metadata", FC_CMD_INSPECT, @"i", cmd | NSEventModifierFlagOption);
    addCommand(image, @"Measure as One Roll…", FC_CMD_ROLL, @"", 0);
    addCommand(image, @"Judge Exposure and Development…", FC_CMD_DEVELOPMENT, @"", 0);
    addCommand(image, @"Find Distortion of Taking Lens", FC_CMD_BEND, @"", 0);
    addCommand(image, @"Save Preset…", FC_CMD_PRESET_SAVE, @"n", cmd | shift);
    addCommand(image, @"Save as Default…", FC_CMD_DEFAULT_SAVE, @"", 0);
    addCommand(image, @"Reset Default to Factory Settings…", FC_CMD_DEFAULT_RESET, @"", 0);
    [image addItem:NSMenuItem.separatorItem];
    addCommand(image, @"Invert Negative", FC_CMD_INVERT, @"i", cmd);
    addCommand(image, @"Auto Levels", FC_CMD_AUTO, @"u", cmd);
    addCommand(image, @"Reset Grade", FC_CMD_RESET_GRADE, @"r", cmd | shift);
    [image addItem:NSMenuItem.separatorItem];
    addCommand(image, @"Heal Dust and Scratches  (key H)", FC_CMD_HEAL, @"", 0);
    addCommand(image, @"New Gradient Mask  (key M)", FC_CMD_MASK_LINEAR, @"", 0);
    addCommand(image, @"New Radial Mask  (Shift M)", FC_CMD_MASK_RADIAL, @"", 0);
    addCommand(image, @"New Brush Mask  (key K)", FC_CMD_MASK_BRUSH, @"", 0);
    addCommand(image, @"Show or Hide Mask in Red  (key O)", FC_CMD_MASK_OVERLAY, @"", 0);
    [image addItem:NSMenuItem.separatorItem];
    addCommand(image, @"Crop", FC_CMD_CROP, @"k", cmd);
    addCommand(image, @"Flip Horizontal", FC_CMD_FLIP_H, @"h", cmd | shift);
    addCommand(image, @"Flip Vertical", FC_CMD_FLIP_V, @"v", cmd | shift);
    addCommand(image, @"Rotate Clockwise", FC_CMD_ROTATE_CW, @"]", cmd);
    addCommand(image, @"Rotate Counterclockwise", FC_CMD_ROTATE_CCW, @"[", cmd);

    NSMenu *viewMenu = addMenu(bar, @"View");
    addCommand(viewMenu, @"Grid  (key G)", FC_CMD_GRID, @"", 0);
    addCommand(viewMenu, @"Loupe  (key E)", FC_CMD_LOUPE, @"", 0);
    addCommand(viewMenu, @"Edit  (key D)", FC_CMD_EDIT, @"", 0);
    addCommand(viewMenu, @"Print", FC_CMD_PRINT_PAGE, @"", 0);
    [viewMenu addItem:NSMenuItem.separatorItem];
    addCommand(viewMenu, @"Zoom to Fit", FC_CMD_FIT, @"0", cmd);
    addCommand(viewMenu, @"Actual Pixels", FC_CMD_ACTUAL, @"1", cmd);
    addCommand(viewMenu, @"Zoom In", FC_CMD_ZOOM_IN, @"=", cmd);
    addCommand(viewMenu, @"Zoom Out", FC_CMD_ZOOM_OUT, @"-", cmd);
    [viewMenu addItem:NSMenuItem.separatorItem];
    addCommand(viewMenu, @"Before and After  (key Y)", FC_CMD_SPLIT, @"", 0);
    addCommand(viewMenu, @"Proof for Paper  (key P)", FC_CMD_PROOF, @"", 0);
    addCommand(viewMenu, @"Show Clipping  (key J)", FC_CMD_CLIPPING, @"", 0);
    addCommand(viewMenu, @"Show Zones  (key Shift J)", FC_CMD_ZONES, @"", 0);
    addCommand(viewMenu, @"Enable HDR  (key Shift P)", FC_CMD_HDR, @"", 0);
    addCommand(viewMenu, @"Picture in Full Screen", FC_CMD_FULLSCREEN, @"f", cmd);
    addMenu(viewMenu, @"Full Screen Picture On").delegate = (AppDelegate *)NSApp.delegate;
    addCommand(viewMenu, @"File Browser", FC_CMD_BROWSER, @"b", cmd);
    addCommand(viewMenu, @"Reset Panel Layout", FC_CMD_RESET_PANELS, @"", 0);

    NSMenu *window = addMenu(bar, @"Window");
    [window addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    NSApp.windowsMenu = window;
    NSMenu *help = addMenu(bar, @"Help");
    // Opens the help book named in Info.plist, made from docs/guide.md.
    [help addItemWithTitle:@"Fotochema Monochrome Help" action:@selector(showHelp:) keyEquivalent:@"?"];
    addCommand(help, @"Keyboard Shortcuts  (key ?)", FC_CMD_KEYS, @"", 0);
    NSApp.helpMenu = help;
    NSApp.mainMenu = bar;
}

void fc_run(const char *shaders) {
    @autoreleasepool {
        // main has already dealt with the command line; without this, AppKit
        // would open the same file a second time.
        [NSUserDefaults.standardUserDefaults registerDefaults:@{@"NSTreatUnknownArgumentsAsOpen" : @"NO"}];
        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
        static AppDelegate *delegate;
        delegate = [AppDelegate new];
        NSApp.delegate = delegate;
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        if (!gpuInit(shaders)) {
            NSAlert *alert = [NSAlert new];
            alert.messageText = @"Fotochema Monochrome needs a Metal-capable GPU";
            [alert runModal];
            return;
        }
        buildMenus();
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1440, 900)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
            backing:NSBackingStoreBuffered defer:NO];
        window.releasedWhenClosed = NO;
        window.title = @"Fotochema Monochrome";
        window.titlebarAppearsTransparent = YES;
        window.backgroundColor = [NSColor colorWithSRGBRed:0.11 green:0.11 blue:0.11 alpha:1];
        window.contentMinSize = NSMakeSize(900, 560);
        window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
        view = [[EditorView alloc] initWithFrame:window.contentLayoutRect];
        window.contentView = view;
        window.delegate = delegate;
        [window center];
        window.frameAutosaveName = @"editor";
        [window makeKeyAndOrderFront:nil];
        [window makeFirstResponder:view];
        // Which end of a pen it is gets told only when it comes near, to any window.
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskTabletProximity | NSEventMaskMouseMoved | NSEventMaskLeftMouseDown handler:^NSEvent *(NSEvent *e) {
            if (e.type == NSEventTypeTabletProximity || e.subtype == NSEventSubtypeTabletProximity) penErases = e.enteringProximity && e.pointingDeviceType == NSPointingDeviceTypeEraser;
            return e;
        }];
        [NSApp activate];
        // A file given on the command line may have finished loading before the
        // view existed to be told about it.
        fc_app_wake();
        fc_monitor_begin();
        view.dirty = YES;
        [NSApp run];
    }
}

// ---- headless rendering, for automated checks --------------------------------

bool fc_headless_init(const char *shaders) {
    pasteboard = [NSPasteboard pasteboardWithUniqueName]; // leave the user's alone
    return gpuInit(shaders);
}

bool fc_headless_render(const char *path, float w, float h, float scale) {
    @autoreleasepool {
        id<MTLTexture> target = newTexture(kFormat, w * scale, h * scale, false, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        id<MTLCommandBuffer> commands = [queue commandBuffer];
        drawInto(target, commands, false, w, h, scale);
        if (!path) { // only for what drawing brings up to date
            [commands commit];
            [commands waitUntilCompleted]; // textures may be written to next
            return !commands.error;
        }
        NSData *png = pngOf(target, commands);
        return [png writeToFile:@(path) atomically:NO];
    }
}

/// `data` as memory to be freed with free().
static uint8_t *handOver(NSData *data, size_t *size) {
    uint8_t *out = data.length ? malloc(data.length) : NULL;
    if (out) memcpy(out, data.bytes, data.length);
    *size = out ? data.length : 0;
    return out;
}

uint8_t *fc_headless_jpeg(float w, float h, float scale, const float *region, float quality, size_t *size) {
    @autoreleasepool {
        id<MTLTexture> target = newTexture(kFormat, w * scale, h * scale, false, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        *size = 0;
        if (!target) return NULL;
        id<MTLCommandBuffer> commands = [queue commandBuffer];
        drawInto(target, commands, false, w, h, scale);
        const CGRect part = CGRectMake(region[0] * scale, region[1] * scale, (region[2] - region[0]) * scale, (region[3] - region[1]) * scale);
        return handOver(encoded(target, commands, CGRectIntegral(part), quality), size);
    }
}

uint8_t *fc_headless_picture(const FcImageView *image, bool own_before, uint32_t w, uint32_t h, float quality, size_t *size) {
    @autoreleasepool {
        return handOver(pictureData(image, own_before, w, h, quality), size);
    }
}

void fc_headless_ask(void) { asks = true; }

void fc_headless_dim(float stops) {
    dimmed = MAX(0, stops);
    room = bestRoom = exp2f(dimmed);
}

bool fc_headless_clip(const char *path) {
    @autoreleasepool {
        return [[pasteboard dataForType:NSPasteboardTypePNG] writeToFile:@(path) atomically:NO];
    }
}
