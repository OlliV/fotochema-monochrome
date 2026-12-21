#include "libraw_shim.h"
#include <time.h>
#include "libraw/libraw.h"

#include <atomic>
#include <new>
#include <stdio.h>

struct FcRaw {
    LibRaw lib;
    std::atomic<bool> damaged{false};
};

// LibRaw reports corrupt/truncated streams through this callback and then
// happily carries on, so without it a half-copied file opens as a black frame.
static void on_data_error(void *ctx, const char *, INT64) {
    static_cast<FcRaw *>(ctx)->damaged = true;
}

static int fail(FcRaw *raw, char *err, size_t n, const char *msg) {
    snprintf(err, n, "%s", msg);
    delete raw;
    return -1;
}

extern "C" int fc_raw_open(const char *path, FcRaw **out, FcRawInfo *info, char *err, size_t n) {
    FcRaw *raw = new (std::nothrow) FcRaw;
    if (!raw) return fail(raw, err, n, "Out of memory");
    LibRaw &lib = raw->lib;
    lib.set_dataerror_handler(on_data_error, raw);

    int rc = lib.open_file(path);
    if (rc != LIBRAW_SUCCESS) return fail(raw, err, n, libraw_strerror(rc));
    rc = lib.unpack();
    if (rc == LIBRAW_IO_ERROR) return fail(raw, err, n, "The file is damaged or incomplete");
    if (rc != LIBRAW_SUCCESS) return fail(raw, err, n, libraw_strerror(rc));
    if (raw->damaged) return fail(raw, err, n, "The file is damaged or incomplete");

    const libraw_data_t &d = lib.imgdata;
    const bool mono = d.idata.filters == 0 && d.idata.colors == 1;
    const bool bayer = d.idata.filters >= 1000 && d.idata.colors == 3;
    if (!d.rawdata.raw_image || !(mono || bayer))
        return fail(raw, err, n, "Only RAW files from Bayer and monochrome sensors are supported so far");

    const unsigned pitch = d.sizes.raw_pitch / 2;
    *info = {};
    info->mono = mono;
    info->width = d.sizes.width;
    info->height = d.sizes.height;
    info->stride = pitch;
    info->data = d.rawdata.raw_image + size_t(d.sizes.top_margin) * pitch + d.sizes.left_margin;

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

    const float g = c.cam_mul[1] > 0 ? c.cam_mul[1] : 1.0f;
    for (int i = 0; i < 3; i++) info->as_shot[i] = !mono && c.cam_mul[i] > 0 ? c.cam_mul[i] / g : 1.0f;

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
    switch (d.lens.makernotes.CameraFormat) {
    case LIBRAW_FORMAT_FF: info->sensor_diagonal = 43.27f; break;
    case LIBRAW_FORMAT_CROP645: info->sensor_diagonal = 54.78f; break; // 43.8 x 32.9
    case LIBRAW_FORMAT_645: info->sensor_diagonal = 66.72f; break;     // 53.4 x 40.0
    case LIBRAW_FORMAT_LeicaS: info->sensor_diagonal = 54.08f; break;  // 45 x 30
    case LIBRAW_FORMAT_FT: info->sensor_diagonal = 21.64f; break;
    }
    snprintf(info->make, sizeof info->make, "%s", d.idata.make);
    snprintf(info->camera, sizeof info->camera, "%s %s", d.idata.make, d.idata.model);
    snprintf(info->lens, sizeof info->lens, "%s", d.lens.Lens);
    snprintf(info->model, sizeof info->model, "%s", d.idata.model);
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
    *out = raw;
    return 0;
}

extern "C" void fc_raw_close(FcRaw *raw) { delete raw; }
