// Reading the small pictures of files, and writing pictures as JPEG and TIFF.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "platform.h"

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

uint8_t *fc_encode_image(const uint16_t *pixels, uint32_t w, uint32_t h, int channels, int format, float quality,
                         const uint8_t *icc, size_t icc_len, size_t *out_len, void **owner) {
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
        if (ok && owner) {
            *out_len = out.length;
            *owner = (void *)CFBridgingRetain(out);
            return out.mutableBytes;
        }
        uint8_t *result = ok ? malloc(out.length) : NULL;
        if (!result) return NULL;
        memcpy(result, out.bytes, out.length);
        *out_len = out.length;
        return result;
    }
}

void fc_encoded_free(void *owner) {
    if (owner) CFRelease(owner);
}
