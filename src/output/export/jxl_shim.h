// Minimal C ABI over libjxl: one greyscale or RGB image in, one .jxl file image out.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// `pixels` is tightly packed 16-bit grey (1 channel) or sRGB (3), with
// the sRGB transfer curve either way. With `p3` the three are Display P3 instead.
// With `peak` above 0 the samples are RGB with the PQ curve instead, for HDR, and
// `peak` is the brightest there may be, in nits.
// `exif` is a TIFF block and `xmp` a packet; both may be empty.
// `gain_map` is what goes into the box for one, see src/output/export/gain.zig; may be empty.
// `quality` is 1..99 on the JPEG-like scale, ignored if `lossless`. On success returns a malloc'd buffer to free(); on failure null.
uint8_t *fc_jxl_encode(const uint16_t *pixels, uint32_t width, uint32_t height, int channels, bool p3, float peak, float quality,
                       bool lossless, const uint8_t *exif, size_t exif_len, const uint8_t *xmp, size_t xmp_len,
                       const uint8_t *gain_map, size_t gain_map_len, size_t *out_len);

// The picture of a gain map, of one channel or three, as a bare codestream. The rest is as above.
uint8_t *fc_jxl_encode_map(const uint16_t *pixels, uint32_t width, uint32_t height, int channels, float quality, bool lossless, size_t *out_len);

#ifdef __cplusplus
}
#endif
