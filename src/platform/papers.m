// Profiles of printers and papers, and what a picture looks like through one.
#import <AppKit/AppKit.h>
#import <ColorSync/ColorSync.h>
#import "platform.h"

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
