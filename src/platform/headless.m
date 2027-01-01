// Running without a window, for scripts, assistants and automated checks.
#import <AppKit/AppKit.h>
#import "dialogs.h"
#import "gpu.h"
#import "platform.h"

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
