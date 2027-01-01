// What draws with Metal, for the other files that show or save it.
#pragma once
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import "platform.h"

extern const MTLPixelFormat kFormat;
extern id<MTLDevice> device;
extern id<MTLCommandQueue> queue;
extern NSPasteboard *pasteboard; // nil for the usual one
// How many times as bright as white what is drawn can get, now and at best.
extern float room, bestRoom;
extern float dimmed; // stops, for pictures of the window without one

id<MTLTexture> newTexture(MTLPixelFormat format, NSUInteger w, NSUInteger h, bool mips, MTLTextureUsage usage);
bool gpuInit(const char *shaders);
void drawInto(id<MTLTexture> target, id<MTLCommandBuffer> commands, bool second, float w, float h, float scale);
NSData *encoded(id<MTLTexture> target, id<MTLCommandBuffer> commands, CGRect region, float quality);
NSData *pngOf(id<MTLTexture> target, id<MTLCommandBuffer> commands);
NSData *pictureData(const FcImageView *image, bool own_before, uint32_t w, uint32_t h, float quality);
void sendVideo(void);
