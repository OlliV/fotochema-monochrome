// Minimal C ABI over LibRaw. Everything LibRaw-specific stays behind this file.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FcRaw FcRaw;

typedef struct {
    uint32_t width, height;  // active area, in photosites
    uint32_t stride;         // in uint16_t elements
    const uint16_t *data;    // first active photosite, black NOT subtracted
    bool mono;               // the sensor has no colour filters; cfa is all green
    bool rgb;                // and mono: red, green and blue at every pixel, averaged
    bool scanner;            // made by a film scanner, not a camera
    uint8_t cfa[4];          // colour (0=R 1=G 2=B) at (row&1)*2 + (col&1)
    float black[4];          // black level for the same four positions
    float white;             // saturation level, same scale as data
    float as_shot[3];        // camera white balance multipliers, G = 1
    int32_t orientation;     // clockwise quarter turns needed to display upright
    float iso, shutter, aperture, focal;
    float sensor_diagonal;   // mm, 0 if unknown
    char make[64];
    char camera[128];
    char lens[128];
    char model[64];       // without the make
    char lens_make[64];
    char artist[64];
    char date[20];        // 2026-10-15 12:30:00, or empty
    bool has_gps;
    double latitude, longitude;
} FcRawInfo;

// Returns 0 on success. On failure `err` holds a human-readable reason.
int fc_raw_open(const char *path, FcRaw **out, FcRawInfo *info, char *err, size_t err_len);
void fc_raw_close(FcRaw *raw);

#ifdef __cplusplus
}
#endif
