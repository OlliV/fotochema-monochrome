#include "libraw_shim.h"
#include "jxl_tile.h"
#include "pages.h"
#include "shrink.h"
#include "tiff.h"
#include <time.h>
#define LIBRAW_LIBRARY_BUILD // for the decoders' own functions, see Cosines
#include "libraw/libraw.h"

#include <atomic>
#include <math.h>
#include <memory>
#include <new>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <thread>
#include <vector>

// In millimetres, 0 if unknown.
static float sensor_diagonal(const libraw_data_t &d) {
    // Digital backs go on many cameras, whose format says nothing about them.
    // As published by Leaf. Not known for the Valeo 6 and 11, and the AFi.
    static const struct { const char *model; float w, h; } leaf[] = {
        {"Valeo 17", 43.2f, 31.7f},     {"Valeo 22", 48, 36},
        {"Aptus 17", 43.2f, 31.7f},     {"Aptus 22", 48, 36},
        {"Aptus 54S", 48, 36},          {"Aptus 65", 44, 33},
        {"Aptus 65S", 44, 33},          {"Aptus 75", 48, 36},
        {"Aptus 75S", 48, 36},          {"Aptus-II 5", 48, 36},
        {"Aptus-II 6", 44, 33},         {"Aptus-II 7", 48, 36},
        {"Aptus-II 8", 44, 33},         {"Aptus-II 10", 56, 36},
        {"Aptus-II 10R", 56, 36},       {"Aptus-II 12", 53.7f, 40.3f},
        {"Aptus-II 12R", 53.7f, 40.3f}, {"Credo 40", 43.9f, 32.9f},
        {"Credo 50", 43.9f, 32.9f},     {"Credo 60", 53.9f, 40.4f},
        {"Credo 80", 53.7f, 40.3f},
    };
    if (!strcmp(d.idata.make, "Leaf"))
        for (const auto &back : leaf)
            if (!strcmp(d.idata.model, back.model)) return hypotf(back.w, back.h);
    // Neither does an H camera, nor one that a CFV back is on. As published by
    // Hasselblad.
    if (!strcmp(d.idata.make, "Hasselblad")) switch (d.makernotes.hasselblad.SensorCode) {
    case 6: case 9: return 61.22f;            // 22 and 39 megapixels: 49.0 x 36.7
    case 8: return 55.22f;                    // 31: 44.2 x 33.1
    case 11: return 61.30f;                   // 50, CCD: 49.1 x 36.7
    case 12: return 67.08f;                   // 60: 53.7 x 40.2
    case 13: case 15: case 20: return 54.78f; // 40, 50c, and the X system: 43.8 x 32.9
    case 17: return 66.72f;                   // 100c: 53.4 x 40.0
    }
    switch (d.lens.makernotes.CameraFormat) {
    case LIBRAW_FORMAT_FF: return 43.27f;
    case LIBRAW_FORMAT_CROP645: return 54.78f; // 43.8 x 32.9
    case LIBRAW_FORMAT_645: return 66.72f;     // 53.4 x 40.0
    case LIBRAW_FORMAT_LeicaS: return 54.08f;  // 45 x 30
    case LIBRAW_FORMAT_FT: return 21.64f;
    }
    return 0;
}

// The file in memory, as LibRaw reads some kinds a few bytes at a time, where
// each call to read a file would take longer than decoding what it returns.
class Whole : public LibRaw_buffer_datastream {
    const size_t bytes;
    uint32_t *const done;
    size_t next = 0;

    // Decoders go through the file from one end to the other.
    void tell_progress() {
        const size_t at = size_t(tell());
        if (!done || at < next) return;
        next = at + bytes / 200 + 1;
        __atomic_store_n(done, uint32_t(for_reading + (1000 - for_reading) * uint64_t(at) / bytes), __ATOMIC_RELAXED);
    }

public:
    // Thousandths. It is quick, unless the file is on a slow disk.
    static const uint32_t for_reading = 200;

    Whole(void *data, size_t n, uint32_t *done_) : LibRaw_buffer_datastream(data, n), bytes(n ? n : 1), done(done_),
          layers(n >= 12 && !memcmp(static_cast<char *>(data) + 4, "ftypcrx ", 8)) {}
    int read(void *to, size_t size, size_t count) override {
        const size_t want = size * count;
        const size_t left = size_t(tell()) < bytes ? bytes - size_t(tell()) : 0;
        int got = LibRaw_buffer_datastream::read(to, size, count);
        if (!unpacking) return got;
        if (want > left && pretending()) {
            memset(static_cast<char *>(to) + left, 0, want - left);
            made_up += want - left;
            got = int(count);
        }
        tell_progress();
        return got;
    }
    int seek(INT64 by, int from) override {
        const int rc = LibRaw_buffer_datastream::seek(by, from);
        if (unpacking) tell_progress(); // before that it goes all over the file
        return rc;
    }
    int get_char() override {
        const int got = LibRaw_buffer_datastream::get_char();
        if (!unpacking || got >= 0 || !pretending()) return got;
        made_up++;
        return 0;
    }
    int eof() override { return unpacking && pretending() ? 0 : LibRaw_buffer_datastream::eof(); }
    bool unpacking = false;
    // Bytes the decoder wanted after the end of the file. It gets zeros, as many
    // decoders would otherwise give up and drop what they have made.
    size_t made_up = 0;

private:
    // Canon's CR3 has the picture in layers, of which some alone show nothing.
    const bool layers;
    // Not for ever, in case a decoder waits for the end.
    bool pretending() const { return !layers && made_up < size_t(1) << 29; }

public:
};

struct Free {
    void operator()(void *p) const { free(p); }
};
typedef std::unique_ptr<void, Free> Bytes;

// Null if it can't be read.
static Pages<char> read_whole(const char *path, size_t *size, uint32_t *done) {
    FILE *f = fopen(path, "rb");
    if (!f) return nullptr;
    Pages<char> data;
    struct stat s;
    if (fstat(fileno(f), &s) == 0 && S_ISREG(s.st_mode)) {
        const size_t n = size_t(s.st_size);
        data = pages<char>(n);
        size_t got = 0;
        while (data && got < n) {
            const size_t want = n - got < (4u << 20) ? n - got : 4u << 20;
            const size_t now = fread(data.get() + got, 1, want, f);
            got += now;
            if (now < want) {
                if (ferror(f)) data.reset();
                break; // it became shorter
            }
            if (done) __atomic_store_n(done, uint32_t(1 + uint64_t(Whole::for_reading - 1) * got / n), __ATOMIC_RELAXED);
        }
        *size = got;
    }
    fclose(f);
    return data;
}

// LibRaw, with what it knows of DNGs that it can't decode by itself.
struct Reader : LibRaw {
    // Where the tiles or strips of the picture start, row by row.
    struct Tiles {
        uint32_t wide = 0, high = 0;
        std::vector<uint64_t> from;
    };

    // Whether the picture is compressed as JPEG XL.
    bool in_jxl() { return imgdata.idata.dng_version && libraw_internal_data.unpacker_data.tiff_compress == 52546; }

    // False if the file doesn't say.
    bool tiles(const uint8_t *bytes, size_t size, Tiles *out) {
        const auto &u = libraw_internal_data.unpacker_data;
        const auto &all = libraw_internal_data.identify_data;
        const tiff_ifd_t *ifd = nullptr;
        for (unsigned i = 0; i < all.tiff_nifds && !ifd; i++) {
            const tiff_ifd_t &t = tiff_ifd[i];
            if (t.comp == 52546 && t.offset == u.data_offset && t.t_width == imgdata.sizes.raw_width && t.t_height == imgdata.sizes.raw_height) ifd = &t;
        }
        if (!ifd || ifd->offset < 0) return false;
        const uint32_t w = imgdata.sizes.raw_width, h = imgdata.sizes.raw_height;
        if (ifd->strip_offsets_count > 1) {
            out->wide = w;
            out->high = uint32_t(ifd->rows_per_strip);
            out->from.assign(ifd->strip_offsets, ifd->strip_offsets + ifd->strip_offsets_count);
        } else if (ifd->t_tile_width > 0 && ifd->t_tile_length > 0) {
            // `offset` is where the list of them is.
            out->wide = uint32_t(ifd->t_tile_width);
            out->high = uint32_t(ifd->t_tile_length);
            const size_t n = size_t((w - 1) / out->wide + 1) * ((h - 1) / out->high + 1);
            const size_t at = size_t(ifd->offset);
            if (at > size || n > (size - at) / 4) return false;
            const bool little = bytes[0] == 'I';
            for (size_t i = 0; i < n; i++) {
                const uint8_t *p = bytes + at + i * 4;
                out->from.push_back(little ? p[0] | p[1] << 8 | p[2] << 16 | uint32_t(p[3]) << 24 : uint32_t(p[0]) << 24 | p[1] << 16 | p[2] << 8 | p[3]);
            }
        } else {
            out->wide = w;
            out->high = h;
            out->from.push_back(uint64_t(ifd->offset));
        }
        return out->wide > 0 && out->high > 0 && out->from.size() >= size_t((w - 1) / out->wide + 1) * ((h - 1) / out->high + 1);
    }
};

struct FcRaw {
    // Before `lib`, which has to go first.
    std::unique_ptr<Whole> file;
    Reader lib;
    std::atomic<bool> damaged{false};
    // Red, green and blue of a file that has all three at every pixel, such
    // as a film scanner's, averaged into one plane.
    Pages<uint16_t> folded;
    // The three as they were, for pictures in color.
    Pages<uint16_t> colors;
    // What an ordinary TIFF holds, in color or not.
    std::unique_ptr<uint16_t, Free> finished;
    // What `opcodes` in FcRawInfo points to.
    std::unique_ptr<uint8_t[]> opcodes;
};

// Silver film has no color, so the three colors of a scan only differ by the
// color of the light, and their average is as linear as each of them. It is
// also less noisy than any one of them.
static bool fold(FcRaw *raw, FcRawInfo *info) {
    const libraw_data_t &d = raw->lib.imgdata;
    const uint16_t(*four)[4] = d.rawdata.color4_image;
    const uint16_t(*three)[3] = d.rawdata.color3_image;
    const size_t w = d.sizes.width, h = d.sizes.height;
    const size_t pitch = d.sizes.raw_pitch / (four ? sizeof *four : sizeof *three);
    raw->folded = pages<uint16_t>(size_t(w) * h);
    if (!raw->folded) return false;
    raw->colors = pages<uint16_t>(size_t(w) * h * 3);
    if (!raw->colors) return false;
    for (size_t y = 0; y < h; y++) {
        const size_t row = (y + d.sizes.top_margin) * pitch + d.sizes.left_margin;
        uint16_t *out = &raw->folded[y * w];
        for (size_t x = 0; x < w; x++) {
            const uint16_t *p = four ? four[row + x] : three[row + x];
            out[x] = uint16_t((unsigned(p[0]) + p[1] + p[2] + 1) / 3);
            memcpy(&raw->colors[(y * w + x) * 3], p, 3 * sizeof *p);
        }
    }
    const libraw_colordata_t &c = d.rawdata.color;
    const float black = float(c.black) + (float(c.cblack[0]) + float(c.cblack[1]) + float(c.cblack[2])) / 3;
    for (float &b : info->black) b = black;
    for (int i = 0; i < 3; i++) info->colors_black[i] = float(c.black) + float(c.cblack[i]);
    // Coolscan NEFs are scaled to 16 bits whatever their depth, and the level
    // in the file is that of the depth.
    info->white = raw->lib.is_coolscan_nef() ? 65535.0f : float(c.maximum);
    info->data = raw->folded.get();
    info->colors = raw->colors.get();
    info->stride = uint32_t(w);
    return true;
}

// What OpcodeList2 of a DNG does to each channel, from 0 to 1 and with black at 0: lossy
// DNGs are compressed with a curve, and this undoes it. Other kinds of operations are left
// out, as LibRaw does. False if one can't be done.
struct Polynomial {
    int degree = -1; // none
    double k[9];

    double of(double x) const {
        if (degree < 0) return x;
        // Noise below black goes the same way, as in Adobe's DNG SDK.
        double sum = 0;
        for (int i = degree; i >= 1; i--) sum = sum * fabs(x) + k[i];
        return k[0] + sum * x;
    }
};

static bool polynomials(const libraw_dng_rawopcode_t &list, uint32_t w, uint32_t h, Polynomial out[3]) {
    const uint8_t *p = static_cast<const uint8_t *>(list.data);
    size_t left = p ? list.len : 0;
    // Big-endian, whatever the file is.
    const auto word = [&](size_t at) { return uint32_t(p[at]) << 24 | p[at + 1] << 16 | p[at + 2] << 8 | p[at + 3]; };
    if (left < 4) return true;
    uint32_t count = word(0);
    p += 4, left -= 4;
    for (; count > 0 && left >= 16; count--) {
        const uint32_t id = word(0), size = word(12);
        p += 16, left -= 16;
        if (size > left) return false;
        if (id == 8) {
            if (size < 36) return false;
            const uint32_t plane = word(16), planes = word(20), degree = word(32);
            const bool whole = !word(0) && !word(4) && word(8) >= h && word(12) >= w && word(24) == 1 && word(28) == 1;
            if (!whole || degree > 8 || size < 36 + 8 * (degree + 1)) return false;
            for (uint32_t c = plane; c < 3 && c - plane < planes; c++) {
                if (out[c].degree >= 0) return false; // one after the other
                out[c].degree = int(degree);
                for (uint32_t i = 0; i <= degree; i++) {
                    const uint64_t bits = uint64_t(word(36 + i * 8)) << 32 | word(40 + i * 8);
                    memcpy(&out[c].k[i], &bits, 8);
                }
            }
        }
        p += size, left -= size;
    }
    return true;
}

// Reads a DNG with red, green and blue at every pixel that is compressed as JPEG XL, which
// LibRaw leaves to others. Returns what is wrong, or null. Afterwards `raw` has the
// colors and their average, as light at 16 bits.
static const char *read_jxl(FcRaw *raw, const uint8_t *bytes, size_t size, FcRawInfo *info, uint32_t *done) {
    static const char *const damaged = "The file is damaged or incomplete";
    const libraw_data_t &d = raw->lib.imgdata;
    const libraw_colordata_t &c = d.color;
    Reader::Tiles tiles;
    if (!raw->lib.tiles(bytes, size, &tiles)) return damaged;
    const size_t w = d.sizes.width, h = d.sizes.height, left = d.sizes.left_margin, top = d.sizes.top_margin;
    const size_t raw_w = d.sizes.raw_width, raw_h = d.sizes.raw_height;
    if (left + w > raw_w || top + h > raw_h) return damaged;

    // To light, with a little room for noise below black.
    Polynomial curves[3];
    if (!polynomials(c.dng_levels.rawopcodes[1], uint32_t(raw_w), uint32_t(raw_h), curves)) return "This DNG has a tone curve of a kind that is not supported";
    std::unique_ptr<uint16_t[]> tables(new (std::nothrow) uint16_t[3 * 65536]);
    raw->folded = pages<uint16_t>(size_t(w) * h);
    raw->colors = pages<uint16_t>(size_t(w) * h * 3);
    if (!tables || !raw->folded || !raw->colors) return "Out of memory";
    const auto light = [&](int i, int v) {
        const double black = double(c.black) + c.cblack[i], white = c.dng_levels.dng_whitelevel[i] ? c.dng_levels.dng_whitelevel[i] : c.maximum;
        return curves[i].of((c.curve[v] - black) / fmax(1, white - black));
    };
    double lowest = 0;
    for (int i = 0; i < 3; i++) lowest = fmin(lowest, light(i, 0));
    lowest = fmax(lowest, -0.25);
    const double black = ceil(65535 * -lowest / (1 - lowest));
    for (int i = 0; i < 3; i++) for (int v = 0; v < 65536; v++)
        tables[size_t(i) * 65536 + v] = uint16_t(fmin(65535, fmax(0, black + light(i, v) * (65535 - black) + 0.5)));
    // Where the file ends too early it stays black.
    for (size_t i = 0; i < w * h; i++) raw->folded[i] = uint16_t(black);
    for (size_t i = 0; i < w * h * 3; i++) raw->colors[i] = uint16_t(black);

    const size_t across = (raw_w - 1) / tiles.wide + 1, count = across * ((raw_h - 1) / tiles.high + 1);
    std::atomic<size_t> next{0}, read{0}, missing{0};
    std::atomic<int> wrong{FC_JXL_READ};
    const auto work = [&] {
        uint16_t *pixels = nullptr;
        size_t room = 0;
        for (size_t i; wrong == FC_JXL_READ && (i = next++) < count;) {
            uint32_t tile_w = 0, tile_h = 0;
            const uint64_t from = tiles.from[i];
            const FcJxlResult got = from >= size ? FC_JXL_CUT_SHORT : fc_jxl_decode(bytes + from, size - size_t(from), 3, &pixels, &room, &tile_w, &tile_h);
            if (got == FC_JXL_CUT_SHORT) missing++;
            else if (got != FC_JXL_READ) wrong = got;
            const size_t x0 = i % across * tiles.wide, y0 = i / across * tiles.high;
            const size_t x1 = std::min(x0 + std::min(tile_w, tiles.wide), left + w), y1 = std::min(y0 + std::min(tile_h, tiles.high), top + h);
            if (got == FC_JXL_READ) for (size_t y = std::max(y0, top); y < y1; y++) for (size_t x = std::max(x0, left); x < x1; x++) {
                const uint16_t *p = pixels + ((y - y0) * tile_w + (x - x0)) * 3;
                const size_t to = (y - top) * w + (x - left);
                unsigned sum = 1;
                for (int k = 0; k < 3; k++) sum += raw->colors[to * 3 + k] = tables[size_t(k) * 65536 + p[k]];
                raw->folded[to] = uint16_t(sum / 3);
            }
            const size_t n = ++read;
            if (done) {
                // Others may be further already.
                const uint32_t now = uint32_t(Whole::for_reading + (1000 - Whole::for_reading) * uint64_t(n) / count);
                uint32_t was = __atomic_load_n(done, __ATOMIC_RELAXED);
                while (was < now && !__atomic_compare_exchange_n(done, &was, now, true, __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {}
            }
        }
        free(pixels);
    };
    std::vector<std::thread> others;
    try {
        for (unsigned i = 1; i < std::min<size_t>(std::thread::hardware_concurrency(), count); i++) others.emplace_back(work);
    } catch (...) {} // fewer will do
    work();
    for (std::thread &t : others) t.join();
    if (wrong == FC_JXL_UNSUPPORTED) return "JPEG XL in this DNG is of a kind that is not supported";
    if (wrong != FC_JXL_READ || missing == count) return damaged;
    info->incomplete = missing > 0;

    for (float &b : info->black) b = float(black);
    for (float &b : info->colors_black) b = float(black);
    info->white = 65535;
    info->data = raw->folded.get();
    info->colors = raw->colors.get();
    info->stride = uint32_t(w);
    return nullptr;
}

// Whether the lens was corrected when the file was made, by what Adobe's programs say in
// the XMP. They write it as an attribute or as an element.
static bool is_corrected(const libraw_iparams_t &p) {
    if (!p.xmpdata) return false;
    for (const char *name : {":DistortionCorrectionAlreadyApplied", ":IsMergedPanorama"}) {
        const char *at = strstr(p.xmpdata, name);
        if (!at) continue;
        at += strlen(name);
        at += strspn(at, "=>\"' \t\r\n");
        if (!strncasecmp(at, "true", 4)) return true;
    }
    return false;
}

// LibRaw reports corrupt/truncated streams through this callback and then
// happily carries on, so without it a half-copied file opens as a black frame.
static void on_data_error(void *ctx, const char *, INT64) {
    FcRaw *raw = static_cast<FcRaw *>(ctx);
    // Zeros make no sense to some decoders.
    if (raw->file && raw->file->made_up) return;
    raw->damaged = true;
}

// Makes the rows black that a decoder made up at the end, and returns how many.
// They would spoil what is measured from the scan, while black is taken for the
// film's holder. Without data they come out as copies of the row of the same
// colors above, which real ones never are because of noise.
static uint32_t black_out(FcRaw *raw, FcRawInfo *info) {
    uint16_t *data = const_cast<uint16_t *>(info->data);
    const size_t w = info->width, stride = info->stride;
    uint32_t from = info->height;
    while (from > 2) {
        const uint16_t *row = data + (from - 1) * stride, *above = row - 2 * stride;
        size_t same = 0;
        for (size_t x = 0; x < w; x++) same += row[x] == above[x];
        if (same * 10 < w * 9) break;
        from--;
    }
    if (from == info->height) return 0;
    // The first two have nothing like them above, and the one before may have
    // been cut anywhere.
    from = from > 4 ? from - 4 : 0;
    for (uint32_t y = from; y < info->height; y++)
        for (size_t x = 0; x < w; x++) data[y * stride + x] = uint16_t(info->black[(y & 1) * 2 + (x & 1)]);
    if (raw->colors)
        for (size_t i = from * w * 3; i < info->height * w * 3; i++) raw->colors[i] = uint16_t(info->colors_black[i % 3]);
    return info->height - from;
}

// Whether a film scanner made it rather than a camera. They name themselves
// in different places, so any of these will do. A file with color filters
// came from a camera, whatever wrote it: FlexColor also took pictures with
// Hasselblad and Imacon backs.
static bool scanned(LibRaw &lib) {
    const libraw_iparams_t &p = lib.imgdata.idata;
    if (p.filters != 0) return false;
    for (const char *s : {"VueScan", "SilverFast", "Nikon Scan", "FlexColor", "Epson Scan"})
        if (strstr(p.software, s)) return true;
    for (const char *s : {"Plustek", "Reflecta", "Pacific Image", "Imacon"})
        if (strcasestr(p.make, s)) return true;
    // DiMAGE Scan Elite, Dual and Multi. Cameras were called DiMAGE as well.
    if (strcasestr(p.make, "Minolta") && strcasestr(p.model, "Scan ")) return true;
    return lib.is_coolscan_nef() || strcasestr(p.model, "COOLSCAN") || strcasestr(p.model, "Flextight") ||
           (strcasestr(p.make, "Nikon") && strncmp(p.model, "LS-", 3) == 0);
}

// Whether the scanner was told the film is a negative or a positive, if it
// says so. Nikon Scan puts it in its maker note as a padded text, near the
// start of the file; SilverFast in its XMP.
static int polarity(LibRaw &lib, const char *path) {
    const libraw_iparams_t &p = lib.imgdata.idata;
    if (p.xmpdata) {
        if (strstr(p.xmpdata, "General_NegativeMode&gt;TRUE")) return FC_NEGATIVE;
        if (strstr(p.xmpdata, "General_NegativeMode&gt;FALSE")) return FC_POSITIVE;
    }
    if (!lib.is_coolscan_nef() && strncmp(p.software, "Nikon Scan", 10) != 0) return FC_POLARITY_UNKNOWN;
    FILE *f = fopen(path, "rb");
    if (!f) return FC_POLARITY_UNKNOWN;
    static const size_t n = 1 << 17;
    std::unique_ptr<char[]> head(new (std::nothrow) char[n]);
    const size_t got = head ? fread(head.get(), 1, n, f) : 0;
    fclose(f);
    for (size_t i = 0; i + 16 <= got; i++) {
        // Upper case, then spaces up to 15 characters and a zero.
        const char *at = head.get() + i;
        const bool positive = memcmp(at, "POSITIVE ", 9) == 0, negative = memcmp(at, "NEGATIVE", 8) == 0;
        if ((positive || negative) && at[15] == 0) return positive ? FC_POSITIVE : FC_NEGATIVE;
    }
    return FC_POLARITY_UNKNOWN;
}

// Whether the file is an ordinary TIFF. LibRaw would take some of them for RAWs.
static bool is_finished(const char *path, bool *colored) {
    switch (fc_tiff_kind(path, colored)) {
    case FC_TIFF_NOT: case FC_TIFF_RAW: return false;
    case FC_TIFF_FINISHED: return true;
    case FC_TIFF_MAYBE: break;
    }
    std::unique_ptr<LibRaw> lib(new (std::nothrow) LibRaw);
    return !lib || lib->open_file(path) != LIBRAW_SUCCESS || lib->imgdata.idata.filters == 0;
}

extern "C" bool fc_raw_in_tiff(const char *path) {
    return fc_tiff_kind(path, nullptr) != FC_TIFF_NOT && !is_finished(path, nullptr);
}

extern "C" bool fc_raw_scanned(const char *path, bool *scanner, int *film, bool *colored, bool *finished) {
    *finished = is_finished(path, colored);
    if (*finished) {
        *scanner = false;
        *film = FC_POLARITY_UNKNOWN;
        return true;
    }
    std::unique_ptr<LibRaw> lib(new (std::nothrow) LibRaw);
    if (!lib || lib->open_file(path) != LIBRAW_SUCCESS) return false;
    *scanner = scanned(*lib);
    *film = *scanner ? polarity(*lib, path) : FC_POLARITY_UNKNOWN;
    const libraw_iparams_t &p = lib->imgdata.idata;
    *colored = p.filters != 0 || (p.colors >= 3 && (*scanner || !lib->is_sraw()));
    return true;
}

// What LibRaw comes across while it looks for what it needs itself.
struct Tags {
    FcRawTagFn found;
    void *context;
    Bytes xmp;
    size_t xmp_size = 0;

    static const size_t most = 1 << 16, most_xmp = 1 << 24;

    void add(int set, uint32_t directory, uint32_t tag, int type, int count, unsigned order, void *from) {
        static const uint8_t sizes[] = {0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4, 0, 0, 8, 8, 8};
        const size_t each = type == 129 ? 1 : type > 0 && size_t(type) < sizeof sizes ? sizes[type] : 0;
        if (!each) return; // damaged
        const bool packet = set == FC_TAGS_IMAGE && tag == 700;
        size_t size = size_t(uint32_t(count)) * each;
        const size_t limit = packet ? most_xmp : most;
        if (size > limit) size = limit - limit % each;
        Bytes bytes(calloc(size + 1, 1));
        if (!bytes) return;
        const int got = static_cast<LibRaw_abstract_datastream *>(from)->read(bytes.get(), 1, size);
        if (got <= 0) size = 0;
        else if (size_t(got) < size) size = size_t(got) - size_t(got) % each;
        const FcRawTag t = {set, directory, tag, uint32_t(type), uint32_t(count), order == 0x4d4d, static_cast<uint8_t *>(bytes.get()), size};
        found(context, &t);
        if (packet && !xmp) {
            xmp = std::move(bytes);
            xmp_size = size;
        }
    }
};

// LibRaw tells them apart by the bits above the number of the tag.
static void on_tag(void *ctx, int tag, int type, int count, unsigned order, void *from, INT64) {
    int set = FC_TAGS_IMAGE;
    const uint32_t directory = uint32_t(tag) >> 20;
    if (!directory) switch (tag >> 16) {
    case 0: set = FC_TAGS_EXIF; break;
    case 2: set = FC_TAGS_KODAK; break;
    case 3: set = FC_TAGS_PANASONIC; break;
    case 4: set = FC_TAGS_INTEROP; break;
    case 5: set = FC_TAGS_GPS; break;
    // Blocks of Sony's that come under the number of what they are in, and whole
    // ones of a CR3, whose tags come by themselves.
    default: return;
    }
    else if (tag >> 16 & 15) return;
    static_cast<Tags *>(ctx)->add(set, directory ? directory - 1 : 0, uint32_t(tag) & 0xffff, type, count, order, from);
}
static void on_maker_tag(void *ctx, int tag, int type, int count, unsigned order, void *from, INT64) {
    static_cast<Tags *>(ctx)->add(FC_TAGS_MAKER, 0, uint32_t(tag), type, count, order, from);
}

extern "C" bool fc_raw_tags(const char *path, FcRawTagFn found, void *context, char **xmp, size_t *xmp_size) {
    *xmp = nullptr;
    *xmp_size = 0;
    Tags tags = {found, context, nullptr};
    std::unique_ptr<LibRaw> lib(new (std::nothrow) LibRaw);
    if (!lib) return false;
    lib->set_exifparser_handler(on_tag, &tags);
    lib->set_makernotes_handler(on_maker_tag, &tags);
    const int rc = lib->open_file(path);
    // Ordinary TIFFs and cameras it doesn't know have tags all the same.
    if (rc != LIBRAW_SUCCESS && rc != LIBRAW_FILE_UNSUPPORTED) return false;
    const libraw_iparams_t &p = lib->imgdata.idata;
    if (!tags.xmp && p.xmpdata && p.xmplen > 0) { // not in a tag in CR3 and RAF
        tags.xmp.reset(malloc(p.xmplen));
        if (tags.xmp) memcpy(tags.xmp.get(), p.xmpdata, tags.xmp_size = p.xmplen);
    }
    *xmp = static_cast<char *>(tags.xmp.release());
    *xmp_size = tags.xmp_size;
    return true;
}

// LibRaw makes the table of cosines for lossy DNGs when the first one is
// decoded, and all decoders share it. Another that starts meanwhile would take
// a table that is half made for a finished one, so it is made here, before any.
struct Cosines : LibRaw {
    Cosines() {
        // Codes of no bits: a block that reads nothing from a file.
        ushort none[2] = {0, 0};
        jhead block = {};
        block.huff[0] = block.huff[16] = none;
        ljpeg_idct(&block);
    }
};

static bool make_cosines() {
    std::unique_ptr<Cosines> made(new (std::nothrow) Cosines);
    return made != nullptr;
}

// Kelvin of a light source as EXIF numbers it, as in Adobe's DNG SDK. 0 if unknown.
static float kelvin_of(int source) {
    switch (source) {
    case 3: case 17: return 2850;                             // tungsten, A
    case 24: return 3200;                                     // tungsten of studios
    case 23: return 5000;                                     // D50
    case 1: case 4: case 9: case 18: case 20: return 5500;    // daylight, flash, fine weather, B, D55
    case 10: case 19: case 21: return 6500;                   // cloudy, C, D65
    case 11: case 22: return 7500;                            // shade, D75
    case 12: return 6400;                                     // fluorescent, from here on
    case 13: return 5050;
    case 2: case 14: return 4150;
    case 15: return 3525;
    case 16: return 2925;
    default: return 0;
    }
}

// The matrices a DNG has for its camera. LibRaw prefers a table of its own for
// cameras it knows. Leaves `info` as it is if there are none.
static void own_colors(const libraw_colordata_t &c, FcRawInfo *info) {
    int found[2], n = 0;
    bool forward = true;
    float from[2][9], to[2][9];
    for (int k = 0; k < 2; k++) {
        const libraw_dng_color_t &m = c.dng_color[k];
        bool any = false, any_forward = false, turned = false, calibrated = false;
        for (int i = 0; i < 9; i++) {
            any |= m.colormatrix[i / 3][i % 3] != 0;
            any_forward |= m.forwardmatrix[i / 3][i % 3] != 0;
            calibrated |= m.calibration[i / 3][i % 3] != 0;
            turned |= i / 3 != i % 3 && m.calibration[i / 3][i % 3] != 0;
        }
        if (!any) continue;
        for (int i = 0; i < 3; i++) for (int j = 0; j < 3; j++) {
            float sum = 0;
            for (int x = 0; x < 3; x++) sum += (calibrated ? m.calibration[i][x] : float(i == x)) * m.colormatrix[x][j];
            const float balance = c.dng_levels.analogbalance[i];
            from[n][i * 3 + j] = sum * (balance > 0 ? balance : 1);
            to[n][i * 3 + j] = m.forwardmatrix[i][j];
        }
        // One that mixes the channels would have to be undone before it.
        forward &= any_forward && !turned;
        found[n++] = k;
    }
    if (n == 0) return;
    float light[2] = {};
    for (int k = 0; k < n; k++) light[k] = kelvin_of(c.dng_color[found[k]].illuminant);
    // Without knowing for which light they are, the second is usually for daylight.
    int first = 0, second = n - 1;
    if (n == 2 && (light[0] == 0 || light[1] == 0 || light[0] == light[1])) first = second;
    else if (light[first] > light[second]) std::swap(first, second);
    const int which[2] = {first, second};
    for (int k = 0; k < 2; k++) {
        info->light[k] = light[which[k]] > 0 ? light[which[k]] : 5500;
        memcpy(info->from_xyz[k], from[which[k]], sizeof from[0]);
        if (forward) memcpy(info->to_xyz[k], to[which[k]], sizeof to[0]);
    }
}

// From the first three colors of a scan, white balanced, to linear sRGB. LibRaw's own
// matrix makes use of the infrared too.
static void without_infrared(const libraw_colordata_t &c, float to_srgb[9]) {
    FcRawInfo found = {};
    own_colors(c, &found);
    float m[3][3];
    bool usable = true;
    for (int i = 0; i < 3; i++) {
        float sum = 0;
        for (int j = 0; j < 3; j++) {
            m[i][j] = 0;
            for (int x = 0; x < 3; x++) m[i][j] += found.from_xyz[1][i * 3 + x] * float(LibRaw_constants::xyz_rgb[x][j]);
            sum += m[i][j];
        }
        usable &= sum > 1e-4f;
        for (float &v : m[i]) v /= usable ? sum : 1; // white is white in both
    }
    float minors[3][3], whole = 0;
    for (int i = 0; i < 3; i++) for (int j = 0; j < 3; j++) {
        const int a = (i + 1) % 3, b = (i + 2) % 3, p = (j + 1) % 3, q = (j + 2) % 3;
        minors[i][j] = m[a][p] * m[b][q] - m[a][q] * m[b][p];
    }
    for (int j = 0; j < 3; j++) whole += m[0][j] * minors[0][j];
    usable &= fabsf(whole) > 1e-4f;
    // Without a matrix it counts as sRGB.
    for (int i = 0; i < 9; i++) to_srgb[i] = usable ? minors[i % 3][i / 3] / whole : float(i % 4 == 0);
}

// The matrix that some cameras write into files of their own kind, from white balanced
// colors, as Leaf's backs do into MOS files. LibRaw reads it but goes by a table of its
// own; it has it for sRGB. Leaves `info` as it is if there is none.
static void maker_colors(const libraw_colordata_t &c, FcRawInfo *info) {
    static const float to_d50[3][3] = {{0.4360747f, 0.3850649f, 0.1430804f}, {0.2225045f, 0.7168786f, 0.0606169f}, {0.0139322f, 0.0971045f, 0.7141733f}};
    bool any = false;
    for (int i = 0; i < 9; i++) any |= c.cmatrix[i / 3][i % 3] != 0;
    if (!any) return;
    for (int i = 0; i < 9; i++) {
        float sum = 0;
        for (int x = 0; x < 3; x++) sum += to_d50[i / 3][x] * c.cmatrix[x][i % 3];
        info->to_xyz[0][i] = info->to_xyz[1][i] = sum;
    }
}

// The picture in an ordinary TIFF. In monochrome its colors are mixed as those of a
// camera are at first, see `mix` in src/resources/sensor/source.zig.
static bool read_finished(FcRaw *raw, const void *bytes, size_t size, FcRawInfo *info) {
    std::unique_ptr<uint16_t, Free> read(fc_tiff_read(bytes, size, info));
    if (!read) return false;
    const size_t n = size_t(info->width) * info->height;
    raw->finished = std::move(read);
    info->data = raw->finished.get();
    info->stride = info->width;
    if (!info->rgb) return true;
    raw->folded = pages<uint16_t>(n);
    if (!raw->folded) return false;
    const uint16_t *p = raw->finished.get();
    for (size_t i = 0; i < n; i++, p += 3) raw->folded[i] = uint16_t((p[0] * 3u + p[1] * 5u + p[2] * 2u + 5) / 10);
    info->data = raw->folded.get();
    info->colors = raw->finished.get();
    return true;
}

static bool too_large(uint32_t w, uint32_t h) { return w > FC_MOST_SIDE || h > FC_MOST_SIDE; }

// Makes a picture smaller that the app has no room for. Only for those without color
// filters. False if there isn't enough memory.
static bool fit(FcRaw *raw, FcRawInfo *info) {
    const uint32_t w = info->width, h = info->height;
    info->file_width = w;
    info->file_height = h;
    if (!too_large(w, h)) return true;
    const double scale = double(FC_MOST_SIDE) / std::max(w, h);
    const uint32_t to_w = std::max(1u, uint32_t(lround(w * scale))), to_h = std::max(1u, uint32_t(lround(h * scale)));
    // One after the other, and without what it is made from, as they are large.
    Pages<uint16_t> one = shrink(info->data, info->stride, w, h, 1, to_w, to_h);
    if (!one) return false;
    raw->folded = std::move(one);
    if (info->colors) {
        Pages<uint16_t> three = shrink(info->colors, size_t(w) * 3, w, h, 3, to_w, to_h);
        if (!three) return false;
        raw->colors = std::move(three);
        info->colors = raw->colors.get();
    }
    raw->finished.reset();
    raw->lib.recycle();
    info->data = raw->folded.get();
    info->stride = info->width = to_w;
    info->height = to_h;
    return true;
}

static int fail(FcRaw *raw, char *err, size_t n, const char *msg) {
    snprintf(err, n, "%s", msg);
    delete raw;
    return -1;
}

extern "C" int fc_raw_open(const char *path, FcRaw **out, FcRawInfo *info, char *err, size_t n, uint32_t *done) {
    static const bool cosines = make_cosines(); // by one thread, while others wait
    FcRaw *raw = cosines ? new (std::nothrow) FcRaw : nullptr;
    if (!raw) return fail(raw, err, n, "Out of memory");
    Reader &lib = raw->lib;
    lib.set_dataerror_handler(on_data_error, raw);

    size_t size = 0;
    Pages<char> bytes = read_whole(path, &size, done);
    if (!bytes) return fail(raw, err, n, libraw_strerror(LIBRAW_IO_ERROR));
    if (is_finished(path, nullptr)) {
        if (!read_finished(raw, bytes.get(), size, info)) return fail(raw, err, n, "This TIFF is damaged, or of a kind that can't be read");
        if (!fit(raw, info)) return fail(raw, err, n, "Out of memory");
        *out = raw;
        return 0;
    }
    raw->file.reset(new (std::nothrow) Whole(bytes.get(), size, done));
    if (!raw->file) return fail(raw, err, n, "Out of memory");
    int rc = lib.open_datastream(raw->file.get());
    if (rc != LIBRAW_SUCCESS) return fail(raw, err, n, libraw_strerror(rc));
    // Each photosite has only one color, so these can't be made smaller before demosaicing.
    if (lib.imgdata.idata.filters != 0 && too_large(lib.imgdata.sizes.width, lib.imgdata.sizes.height))
        return fail(raw, err, n, "RAW files more than 16384 pixels wide or high are only supported once demosaiced");
    const bool jxl = lib.in_jxl();
    if (jxl) {
        if (lib.imgdata.idata.filters != 0 || lib.imgdata.idata.colors != 3)
            return fail(raw, err, n, "DNGs compressed as JPEG XL are only supported with red, green and blue at every pixel so far");
        *info = {};
        const char *wrong = read_jxl(raw, reinterpret_cast<const uint8_t *>(bytes.get()), size, info, done);
        if (wrong) return fail(raw, err, n, wrong);
    } else {
        raw->file->unpacking = true;
        rc = lib.unpack();
        if (rc == LIBRAW_IO_ERROR) return fail(raw, err, n, "The file is damaged or incomplete");
        if (rc != LIBRAW_SUCCESS) return fail(raw, err, n, libraw_strerror(rc));
        if (raw->damaged) return fail(raw, err, n, "The file is damaged or incomplete");
        *info = {};
    }
    bytes.reset(); // nothing reads from it after this

    const libraw_data_t &d = lib.imgdata;
    // Scanners that look for dust may save what they saw in infrared as a fourth.
    const bool infrared = d.idata.filters == 0 && d.idata.colors == 4 && d.rawdata.color4_image && scanned(lib);
    const bool rgb = jxl || infrared || (d.idata.filters == 0 && d.idata.colors == 3 && !lib.is_sraw() &&
                                  (d.rawdata.color4_image || d.rawdata.color3_image));
    const bool mono = rgb || (d.idata.filters == 0 && d.idata.colors == 1 && d.rawdata.raw_image);
    const bool bayer = d.idata.filters >= 1000 && d.idata.colors == 3 && d.rawdata.raw_image;
    if (!(mono || bayer))
        return fail(raw, err, n, "Only RAW files from Bayer and monochrome sensors, and RGB scans, are supported so far");

    const unsigned pitch = d.sizes.raw_pitch / 2;
    info->mono = mono;
    info->width = d.sizes.width;
    info->height = d.sizes.height;
    if (!rgb) info->stride = pitch;
    if (!rgb) info->data = d.rawdata.raw_image + size_t(d.sizes.top_margin) * pitch + d.sizes.left_margin;

    const libraw_colordata_t &c = jxl ? d.color : d.rawdata.color;
    for (int i = 0; i < 4; i++) {
        const int row = i >> 1, col = i & 1;
        // Without a pattern COLOR returns 6, which is no index into cblack.
        const int color = mono ? 0 : lib.COLOR(row, col);
        info->cfa[i] = mono || color == 3 ? 1 : uint8_t(color);
        float black = float(c.black) + float(c.cblack[color]);
        if (c.cblack[4] && c.cblack[5])
            black += float(c.cblack[6 + (row % c.cblack[4]) * c.cblack[5] + (col % c.cblack[5])]);
        if (!jxl) info->black[i] = black;
    }
    if (!jxl) info->white = float(c.maximum);
    info->rgb = rgb;
    info->scanner = scanned(lib);
    info->polarity = info->scanner ? polarity(lib, path) : FC_POLARITY_UNKNOWN;
    info->corrected = is_corrected(d.idata);
    if (rgb && !jxl && !fold(raw, info)) return fail(raw, err, n, "Out of memory");
    if (raw->file->made_up) {
        const uint32_t rows = black_out(raw, info);
        if (rows == info->height) return fail(raw, err, n, "The file is damaged or incomplete");
        // Some read a little too far in files that lack nothing.
        info->incomplete = rows > 0 || raw->file->made_up > 1u << 16;
    }

    // Whether the colors of the file are of any use later.
    const bool colored = !mono || info->colors;
    const float g = c.cam_mul[1] > 0 ? c.cam_mul[1] : 1.0f;
    for (int i = 0; i < 3; i++) info->as_shot[i] = colored && c.cam_mul[i] > 0 ? c.cam_mul[i] / g : 1.0f;
    // The matrices are made for scenes, which a scanner never sees.
    const bool scene = colored && !info->scanner;
    // LibRaw makes up for black levels that differ, but each channel has its own here.
    const float *neutral = c.dng_levels.asshotneutral;
    if (scene && rgb && d.idata.dng_version && neutral[0] > 0 && neutral[1] > 0 && neutral[2] > 0)
        for (int i = 0; i < 3; i++) info->as_shot[i] = neutral[1] / neutral[i];

    for (int i = 0; i < 9; i++) info->to_srgb[i] = colored ? c.rgb_cam[i / 3][i % 3] : float(i % 4 == 0);
    if (infrared) without_infrared(d.color, info->to_srgb);

    for (int k = 0; k < 2; k++) {
        info->light[k] = 5500;
        for (int i = 0; i < 9; i++) info->from_xyz[k][i] = !scene ? 0 : c.cam_xyz[i / 3][i % 3];
    }
    if (scene && d.idata.dng_version) own_colors(d.color, info);
    else if (scene && !strcasecmp(d.idata.make, "Leaf")) maker_colors(d.color, info);
    if (scene) {
        FcRawInfo found = {};
        own_colors(d.color, &found);
        if (found.light[0] == 0 && d.color.cmatrix[0][0] > 0.125f) maker_colors(d.color, &found);
        memcpy(info->file_light, found.light, sizeof found.light);
        memcpy(info->file_from_xyz, found.from_xyz, sizeof found.from_xyz);
        memcpy(info->file_to_xyz, found.to_xyz, sizeof found.to_xyz);
        for (int i = 0; i < 9; i++) info->libraw_from_xyz[i] = c.cam_xyz[i / 3][i % 3];
    }

    switch (d.sizes.flip) {
    case 3: info->orientation = 2; break;
    case 5: info->orientation = 3; break;
    case 6: info->orientation = 1; break;
    default: info->orientation = 0;
    }
    info->iso = d.other.iso_speed;
    info->shutter = d.other.shutter;
    info->aperture = d.other.aperture;
    info->focal = d.other.focal_len;
    info->sensor_diagonal = sensor_diagonal(d);
    snprintf(info->make, sizeof info->make, "%s", d.idata.make);
    snprintf(info->camera, sizeof info->camera, "%s %s", d.idata.make, d.idata.model);
    snprintf(info->lens, sizeof info->lens, "%s", d.lens.Lens);
    snprintf(info->model, sizeof info->model, "%s", d.idata.model);
    snprintf(info->known_as[0], sizeof info->known_as[0], "%s %s", d.idata.normalized_make, d.idata.normalized_model);
    snprintf(info->known_as[1], sizeof info->known_as[1], "%.*s", (int)sizeof d.color.UniqueCameraModel, d.color.UniqueCameraModel);
    snprintf(info->lens_make, sizeof info->lens_make, "%s", d.lens.LensMake);
    snprintf(info->artist, sizeof info->artist, "%s", d.other.artist);
    info->date[0] = 0;
    struct tm taken;
    // LibRaw read it as local time, whatever it was.
    if (d.other.timestamp > 0 && localtime_r(&d.other.timestamp, &taken)) strftime(info->date, sizeof info->date, "%Y-%m-%d %H:%M:%S", &taken);
    const libraw_gps_info_t &gps = d.other.parsed_gps;
    info->has_gps = gps.gpsparsed && (gps.latref == 'N' || gps.latref == 'S') && (gps.longref == 'E' || gps.longref == 'W');
    info->latitude = (gps.latitude[0] + gps.latitude[1] / 60.0 + gps.latitude[2] / 3600.0) * (gps.latref == 'S' ? -1 : 1);
    info->longitude = (gps.longitude[0] + gps.longitude[1] / 60.0 + gps.longitude[2] / 3600.0) * (gps.longref == 'W' ? -1 : 1);
    const libraw_dng_rawopcode_t &after = d.color.dng_levels.rawopcodes[2];
    if (d.idata.dng_version && after.data && after.len > 0) {
        raw->opcodes.reset(new (std::nothrow) uint8_t[after.len]);
        if (!raw->opcodes) return fail(raw, err, n, "Out of memory");
        memcpy(raw->opcodes.get(), after.data, after.len);
        info->opcodes = raw->opcodes.get();
        info->opcodes_size = after.len;
    }
    // Everything needed is copied, and LibRaw's own copy of a scan has room
    // for four colors.
    if (rgb) lib.recycle();
    if (!fit(raw, info)) return fail(raw, err, n, "Out of memory");
    *out = raw;
    return 0;
}

extern "C" void fc_raw_close(FcRaw *raw) { delete raw; }
