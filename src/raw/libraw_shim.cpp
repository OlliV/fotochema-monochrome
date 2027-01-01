#include "libraw_shim.h"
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
static Bytes read_whole(const char *path, size_t *size, uint32_t *done) {
    FILE *f = fopen(path, "rb");
    if (!f) return nullptr;
    Bytes data;
    struct stat s;
    if (fstat(fileno(f), &s) == 0 && S_ISREG(s.st_mode)) {
        const size_t n = size_t(s.st_size);
        data.reset(malloc(n ? n : 1));
        size_t got = 0;
        while (data && got < n) {
            const size_t want = n - got < (4u << 20) ? n - got : 4u << 20;
            const size_t now = fread(static_cast<char *>(data.get()) + got, 1, want, f);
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

struct FcRaw {
    // Before `lib`, which has to go first.
    std::unique_ptr<Whole> file;
    LibRaw lib;
    std::atomic<bool> damaged{false};
    // Red, green and blue of a file that has all three at every pixel, such
    // as a film scanner's, averaged into one plane.
    std::unique_ptr<uint16_t[]> folded;
    // The three as they were, for pictures in color. Only of a scanner's.
    std::unique_ptr<uint16_t[]> colors;
    // What an ordinary TIFF holds, in color or not.
    std::unique_ptr<uint16_t, Free> finished;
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
    raw->folded.reset(new (std::nothrow) uint16_t[w * h]);
    if (!raw->folded) return false;
    if (info->scanner) {
        raw->colors.reset(new (std::nothrow) uint16_t[w * h * 3]);
        if (!raw->colors) return false;
    }
    for (size_t y = 0; y < h; y++) {
        const size_t row = (y + d.sizes.top_margin) * pitch + d.sizes.left_margin;
        uint16_t *out = &raw->folded[y * w];
        for (size_t x = 0; x < w; x++) {
            const uint16_t *p = four ? four[row + x] : three[row + x];
            out[x] = uint16_t((unsigned(p[0]) + p[1] + p[2] + 1) / 3);
            if (raw->colors) memcpy(&raw->colors[(y * w + x) * 3], p, 3 * sizeof *p);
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
    *colored = p.filters != 0 || (*scanner && p.colors >= 3);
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

// The matrix that Leaf's backs write into MOS files, white balanced colors to
// ProPhoto. LibRaw reads it but goes by a table of its own; it has it for sRGB.
static void leaf_colors(const libraw_colordata_t &c, FcRawInfo *info) {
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
// camera are at first, see `mix` in src/mono.zig.
static bool read_finished(FcRaw *raw, const void *bytes, size_t size, FcRawInfo *info) {
    std::unique_ptr<uint16_t, Free> read(fc_tiff_read(bytes, size, info));
    if (!read) return false;
    const size_t n = size_t(info->width) * info->height;
    raw->finished = std::move(read);
    info->data = raw->finished.get();
    info->stride = info->width;
    if (!info->rgb) return true;
    raw->folded.reset(new (std::nothrow) uint16_t[n]);
    if (!raw->folded) return false;
    const uint16_t *p = raw->finished.get();
    for (size_t i = 0; i < n; i++, p += 3) raw->folded[i] = uint16_t((p[0] * 3u + p[1] * 5u + p[2] * 2u + 5) / 10);
    info->data = raw->folded.get();
    info->colors = raw->finished.get();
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
    LibRaw &lib = raw->lib;
    lib.set_dataerror_handler(on_data_error, raw);

    size_t size = 0;
    Bytes bytes = read_whole(path, &size, done);
    if (!bytes) return fail(raw, err, n, libraw_strerror(LIBRAW_IO_ERROR));
    if (is_finished(path, nullptr)) {
        if (!read_finished(raw, bytes.get(), size, info)) return fail(raw, err, n, "This TIFF is damaged, or of a kind that can't be read");
        // More than a texture can hold.
        if (info->width > 16384 || info->height > 16384) return fail(raw, err, n, "TIFFs more than 16384 pixels wide or high are not supported");
        *out = raw;
        return 0;
    }
    raw->file.reset(new (std::nothrow) Whole(bytes.get(), size, done));
    if (!raw->file) return fail(raw, err, n, "Out of memory");
    int rc = lib.open_datastream(raw->file.get());
    if (rc != LIBRAW_SUCCESS) return fail(raw, err, n, libraw_strerror(rc));
    raw->file->unpacking = true;
    rc = lib.unpack();
    bytes.reset(); // nothing reads from it after this
    if (rc == LIBRAW_IO_ERROR) return fail(raw, err, n, "The file is damaged or incomplete");
    if (rc != LIBRAW_SUCCESS) return fail(raw, err, n, libraw_strerror(rc));
    if (raw->damaged) return fail(raw, err, n, "The file is damaged or incomplete");

    const libraw_data_t &d = lib.imgdata;
    // Scanners that look for dust may save what they saw in infrared as a fourth.
    const bool infrared = d.idata.filters == 0 && d.idata.colors == 4 && d.rawdata.color4_image && scanned(lib);
    const bool rgb = infrared || (d.idata.filters == 0 && d.idata.colors == 3 && !lib.is_sraw() &&
                                  (d.rawdata.color4_image || d.rawdata.color3_image));
    const bool mono = rgb || (d.idata.filters == 0 && d.idata.colors == 1 && d.rawdata.raw_image);
    const bool bayer = d.idata.filters >= 1000 && d.idata.colors == 3 && d.rawdata.raw_image;
    if (!(mono || bayer))
        return fail(raw, err, n, "Only RAW files from Bayer and monochrome sensors, and RGB scans, are supported so far");

    const unsigned pitch = d.sizes.raw_pitch / 2;
    *info = {};
    info->mono = mono;
    info->width = d.sizes.width;
    info->height = d.sizes.height;
    info->stride = pitch;
    if (!rgb) info->data = d.rawdata.raw_image + size_t(d.sizes.top_margin) * pitch + d.sizes.left_margin;

    const libraw_colordata_t &c = d.rawdata.color;
    for (int i = 0; i < 4; i++) {
        const int row = i >> 1, col = i & 1;
        // Without a pattern COLOR returns 6, which is no index into cblack.
        const int color = mono ? 0 : lib.COLOR(row, col);
        info->cfa[i] = mono || color == 3 ? 1 : uint8_t(color);
        float black = float(c.black) + float(c.cblack[color]);
        if (c.cblack[4] && c.cblack[5])
            black += float(c.cblack[6 + (row % c.cblack[4]) * c.cblack[5] + (col % c.cblack[5])]);
        info->black[i] = black;
    }
    info->white = float(c.maximum);
    info->rgb = rgb;
    info->scanner = scanned(lib);
    info->polarity = info->scanner ? polarity(lib, path) : FC_POLARITY_UNKNOWN;
    if (rgb && !fold(raw, info)) return fail(raw, err, n, "Out of memory");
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

    for (int i = 0; i < 9; i++) info->to_srgb[i] = colored ? c.rgb_cam[i / 3][i % 3] : float(i % 4 == 0);
    if (infrared) without_infrared(d.color, info->to_srgb);

    for (int k = 0; k < 2; k++) {
        info->light[k] = 5500;
        for (int i = 0; i < 9; i++) info->from_xyz[k][i] = mono ? 0 : c.cam_xyz[i / 3][i % 3];
    }
    if (!mono && d.idata.dng_version) own_colors(d.color, info);
    else if (!mono && !strcasecmp(d.idata.make, "Leaf")) leaf_colors(d.color, info);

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
    // Everything needed is copied, and LibRaw's own copy of a scan has room
    // for four colors.
    if (rgb) lib.recycle();
    *out = raw;
    return 0;
}

extern "C" void fc_raw_close(FcRaw *raw) { delete raw; }
