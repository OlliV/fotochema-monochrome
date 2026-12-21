// Minimal C ABI over libjxl: one greyscale or RGB image in, one .jxl file image out.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// `pixels` is tightly packed 16-bit grey (1 channel) or sRGB (3), with
// the sRGB transfer curve either way.
// `exif` is a TIFF block and `xmp` a packet; both may be empty.
// `quality` is 1..99 on the JPEG-like scale, ignored if `lossless`. On success returns a malloc'd buffer to free(); on failure null.
uint8_t *fc_jxl_encode(const uint16_t *pixels, uint32_t width, uint32_t height, int channels, float quality,
                       bool lossless, const uint8_t *exif, size_t exif_len, const uint8_t *xmp, size_t xmp_len, size_t *out_len);

#ifdef __cplusplus
}
#endif
