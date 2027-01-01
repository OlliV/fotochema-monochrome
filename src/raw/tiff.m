#include "tiff.h"

#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#include <strings.h>

// ---- what kind it is

typedef struct {
    FILE *f;
    bool big; // the byte order
} Reader;

static uint32_t number(const Reader *r, const uint8_t *p, int n) {
    uint32_t v = 0;
    for (int i = 0; i < n; i++) v |= (uint32_t)p[i] << 8 * (r->big ? n - 1 - i : i);
    return v;
}

// Numbers in a directory: where they are, or the only one itself.
typedef struct {
    uint32_t count, bytes, value;
} List;

typedef struct {
    uint32_t width, height, photometric;
    bool dng;
    uint32_t inside[8]; // where the directories in it are
    uint32_t insides;
    List starts, sizes; // of the strips or tiles
    uint32_t next;
} Directory;

static bool readDirectory(const Reader *r, uint32_t at, Directory *d) {
    *d = (Directory){.photometric = UINT32_MAX};
    uint8_t b[12];
    if (fseeko(r->f, at, SEEK_SET) != 0 || fread(b, 1, 2, r->f) != 2) return false;
    const uint32_t entries = number(r, b, 2);
    uint32_t far = 0;
    for (uint32_t i = 0; i < entries; i++) {
        if (fread(b, 1, 12, r->f) != 12) return false;
        const uint32_t type = number(r, b + 2, 2), count = number(r, b + 4, 4);
        const uint32_t value = number(r, b + 8, type == 3 ? 2 : 4);
        switch (number(r, b, 2)) {
        case 256: d->width = value; break;
        case 257: d->height = value; break;
        case 262: d->photometric = value; break;
        case 273: case 324: d->starts = (List){count, type == 3 ? 2 : 4, value}; break;
        case 279: case 325: d->sizes = (List){count, type == 3 ? 2 : 4, value}; break;
        case 330:
            d->insides = count < 8 ? count : 8;
            if (count == 1) d->inside[0] = value;
            else far = value;
            break;
        case 50706: d->dng = true; break;
        }
    }
    if (fread(b, 1, 4, r->f) == 4) d->next = number(r, b, 4);
    if (far) {
        uint8_t list[32];
        if (fseeko(r->f, far, SEEK_SET) != 0 || fread(list, 4, d->insides, r->f) != d->insides) d->insides = 0;
        for (uint32_t i = 0; i < d->insides; i++) d->inside[i] = number(r, list + i * 4, 4);
    }
    return true;
}

static bool itemAt(const Reader *r, const List *l, uint32_t i, uint32_t *out) {
    uint8_t b[4];
    *out = l->value;
    if (l->count == 1) return true;
    // Two short ones fit where the place of more would be, which `value` has half of.
    if (l->count * l->bytes <= 4) return false;
    if (fseeko(r->f, (off_t)l->value + (off_t)i * l->bytes, SEEK_SET) != 0 || fread(b, l->bytes, 1, r->f) != 1) return false;
    *out = number(r, b, (int)l->bytes);
    return true;
}

// Whether the file ends before the picture does, which macOS doesn't tell.
static bool cutShort(const void *bytes, size_t size) {
    Reader r = {.f = fmemopen((void *)bytes, size, "rb")};
    if (!r.f) return false;
    uint8_t b[8];
    Directory d;
    bool cut = false;
    if (fread(b, 1, 8, r.f) == 8) {
        r.big = b[0] == 'M';
        if (number(&r, b + 2, 2) == 42 && readDirectory(&r, number(&r, b + 4, 4), &d) && d.starts.count == d.sizes.count)
            for (uint32_t i = 0; i < d.starts.count && !cut; i++) {
                uint32_t start, length;
                if (!itemAt(&r, &d.starts, i, &start) || !itemAt(&r, &d.sizes, i, &length)) break;
                cut = (uint64_t)start + length > size;
            }
    }
    fclose(r.f);
    return cut;
}

static bool measured(const Directory *d) {
    return d->dng || d->photometric == 32803 || d->photometric == 34892; // color filters, linear
}

static FcTiffKind kindOf(Reader *r, bool *colored) {
    uint8_t b[8];
    if (fread(b, 1, 8, r->f) != 8 || b[0] != b[1] || (b[0] != 'I' && b[0] != 'M')) return FC_TIFF_NOT;
    r->big = b[0] == 'M';
    const uint32_t version = number(r, b + 2, 2);
    if (version == 43) return FC_TIFF_FINISHED; // for more than 4 GB, which no camera writes
    if (version != 42) return FC_TIFF_NOT;
    Directory first = {0}, d, e;
    uint32_t at = number(r, b + 4, 4);
    for (int i = 0; i < 16 && at; i++, at = d.next) {
        if (!readDirectory(r, at, &d)) break;
        if (i == 0) first = d;
        if (measured(&d)) return FC_TIFF_RAW;
        for (uint32_t k = 0; k < d.insides; k++)
            if (readDirectory(r, d.inside[k], &e) && measured(&e)) return FC_TIFF_RAW;
    }
    if (!first.width || !first.height) return FC_TIFF_NOT;
    if (colored) *colored = first.photometric > 1; // 0 and 1 are grey
    if (first.width <= 640 && first.height <= 640 && fseeko(r->f, 0, SEEK_END) == 0 &&
        ftello(r->f) > (off_t)first.width * first.height * 16) return FC_TIFF_MAYBE;
    return FC_TIFF_FINISHED;
}

FcTiffKind fc_tiff_kind(const char *path, bool *colored) {
    // Others are TIFFs inside as well, such as NEFs and Flextight's, but always RAWs.
    const char *dot = strrchr(path, '.');
    if (!dot || (strcasecmp(dot, ".tif") != 0 && strcasecmp(dot, ".tiff") != 0)) return FC_TIFF_NOT;
    Reader r = {.f = fopen(path, "rb")};
    if (!r.f) return FC_TIFF_NOT;
    const FcTiffKind kind = kindOf(&r, colored);
    fclose(r.f);
    return kind;
}

// ---- the picture

static void copyText(char *to, size_t size, id from) {
    if ([from isKindOfClass:NSString.class]) {
        NSString *s = [from stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        // Never half a character.
        while (s.length && [s lengthOfBytesUsingEncoding:NSUTF8StringEncoding] >= size) s = [s substringToIndex:s.length - 1];
        strlcpy(to, s.UTF8String ?: "", size);
    }
}

static float numberIn(id from) {
    if ([from isKindOfClass:NSArray.class]) from = [from firstObject];
    return [from isKindOfClass:NSNumber.class] ? [from floatValue] : 0;
}

static void describe(NSDictionary *all, FcRawInfo *info) {
    NSDictionary *tiff = all[(id)kCGImagePropertyTIFFDictionary], *exif = all[(id)kCGImagePropertyExifDictionary], *gps = all[(id)kCGImagePropertyGPSDictionary];
    switch ([all[(id)kCGImagePropertyOrientation] intValue]) {
    case 3: info->orientation = 2; break;
    case 6: info->orientation = 1; break;
    case 8: info->orientation = 3; break;
    }
    copyText(info->make, sizeof info->make, tiff[(id)kCGImagePropertyTIFFMake]);
    copyText(info->model, sizeof info->model, tiff[(id)kCGImagePropertyTIFFModel]);
    // Many name the maker in both.
    const size_t n = strlen(info->make);
    if (n && strncasecmp(info->make, info->model, n) != 0) snprintf(info->camera, sizeof info->camera, "%s %s", info->make, info->model);
    else strlcpy(info->camera, info->model, sizeof info->camera);
    copyText(info->artist, sizeof info->artist, tiff[(id)kCGImagePropertyTIFFArtist]);
    copyText(info->lens, sizeof info->lens, exif[(id)kCGImagePropertyExifLensModel]);
    copyText(info->lens_make, sizeof info->lens_make, exif[(id)kCGImagePropertyExifLensMake]);
    info->iso = numberIn(exif[(id)kCGImagePropertyExifISOSpeedRatings]);
    info->shutter = numberIn(exif[(id)kCGImagePropertyExifExposureTime]);
    info->aperture = numberIn(exif[(id)kCGImagePropertyExifFNumber]);
    info->focal = numberIn(exif[(id)kCGImagePropertyExifFocalLength]);
    // 2006:11:19 16:23:07
    char date[20] = {0};
    copyText(date, sizeof date, exif[(id)kCGImagePropertyExifDateTimeOriginal]);
    if (strlen(date) == 19 && date[4] == ':' && date[7] == ':' && date[0] != '0') {
        date[4] = date[7] = '-';
        memcpy(info->date, date, sizeof date);
    }
    NSNumber *latitude = gps[(id)kCGImagePropertyGPSLatitude], *longitude = gps[(id)kCGImagePropertyGPSLongitude];
    if (latitude && longitude) {
        info->has_gps = true;
        info->latitude = latitude.doubleValue * ([gps[(id)kCGImagePropertyGPSLatitudeRef] isEqual:@"S"] ? -1 : 1);
        info->longitude = longitude.doubleValue * ([gps[(id)kCGImagePropertyGPSLongitudeRef] isEqual:@"W"] ? -1 : 1);
    }
}

uint16_t *fc_tiff_read(const void *bytes, size_t size, FcRawInfo *info) {
    @autoreleasepool {
        *info = (FcRawInfo){0};
        NSData *data = [NSData dataWithBytesNoCopy:(void *)bytes length:size freeWhenDone:NO];
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
        if (!source) return NULL;
        NSDictionary *all = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
        CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, (__bridge CFDictionaryRef) @{(id)kCGImageSourceShouldCache : @NO});
        CFRelease(source);
        if (!image) return NULL;
        const size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
        const bool grey = CGColorSpaceGetModel(CGImageGetColorSpace(image)) == kCGColorSpaceModelMonochrome;
        const size_t channels = grey ? 1 : 4;
        uint16_t *out = w && h ? malloc(w * h * channels * 2) : NULL;
        CGColorSpaceRef space = CGColorSpaceCreateWithName(grey ? kCGColorSpaceLinearGray : kCGColorSpaceLinearITUR_2020);
        CGContextRef to = out ? CGBitmapContextCreate(out, w, h, 16, w * channels * 2, space, (CGBitmapInfo)(grey ? kCGImageAlphaNone : kCGImageAlphaNoneSkipLast) | kCGBitmapByteOrder16Little) : NULL;
        CGColorSpaceRelease(space);
        if (to) {
            const CGRect area = CGRectMake(0, 0, w, h);
            // What is transparent becomes paper.
            CGContextSetGrayFillColor(to, 1, 1);
            CGContextFillRect(to, area);
            CGContextSetInterpolationQuality(to, kCGInterpolationNone);
            CGContextDrawImage(to, area, image);
            CGContextRelease(to);
        }
        CGImageRelease(image);
        if (!to) {
            free(out);
            return NULL;
        }
        if (!grey) {
            for (size_t i = 0; i < w * h; i++) memmove(out + i * 3, out + i * 4, 6);
            uint16_t *less = realloc(out, w * h * 6);
            if (less) out = less;
        }
        info->width = (uint32_t)w;
        info->height = (uint32_t)h;
        info->mono = true;
        info->rgb = !grey;
        info->finished = true;
        info->incomplete = cutShort(bytes, size);
        info->white = 65535;
        memset(info->cfa, 1, sizeof info->cfa);
        for (int i = 0; i < 3; i++) info->as_shot[i] = 1;
        // From the primaries of Rec. 2020, in daylight as D65.
        static const float to_srgb[9] = {1.660491f, -0.587641f, -0.072850f, -0.124550f, 1.132900f, -0.008349f, -0.018151f, -0.100579f, 1.118730f};
        static const float from_xyz[9] = {1.716651f, -0.355671f, -0.253366f, -0.666684f, 1.616481f, 0.015769f, 0.017640f, -0.042771f, 0.942103f};
        for (int i = 0; i < 9; i++) info->to_srgb[i] = grey ? i % 4 == 0 : to_srgb[i];
        for (int k = 0; k < 2; k++) {
            info->light[k] = 6500;
            if (!grey) memcpy(info->from_xyz[k], from_xyz, sizeof from_xyz);
        }
        describe(all, info);
        return out;
    }
}
