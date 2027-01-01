// Ordinary TIFFs: finished pictures rather than what a sensor measured. macOS
// reads them, with their color profiles. Called by libraw_shim.cpp.
#pragma once
#include "libraw_shim.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    FC_TIFF_NOT,      // no TIFF by its name or by what is in it
    FC_TIFF_RAW,      // what a sensor measured: for LibRaw
    FC_TIFF_MAYBE,    // the first picture is only a small part of the file, as in those of old cameras: for LibRaw, if it knows the camera
    FC_TIFF_FINISHED, // a picture
} FcTiffKind;

// Only reads the directories of the file. `colored` may be null.
FcTiffKind fc_tiff_kind(const char *path, bool *colored);

// Light in Rec. 2020 at 16 bits, red, green and blue for each pixel, or only one
// value if it has no color. To be freed by the caller. Null if it can't be read.
// Fills in everything in `info` but the pointers.
uint16_t *fc_tiff_read(const void *bytes, size_t size, FcRawInfo *info);

#ifdef __cplusplus
}
#endif
