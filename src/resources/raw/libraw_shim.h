// Minimal C ABI over LibRaw. Everything LibRaw-specific stays behind this file.
// Ordinary TIFFs come through here too, read by tiff.m.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FcRaw FcRaw;

// The most pixels a picture is wide or high in the app. That is the size of the largest
// texture of the GPUs of M1 to M4 (Apple7 to Apple9 in Apple's Metal Feature Set Tables). M5
// and newer (Apple10) have room for 32768, which isn't used: see "Large pictures" in
// docs/development.md before changing it.
enum { FC_MOST_SIDE = 16384 };

enum { FC_POLARITY_UNKNOWN, FC_NEGATIVE, FC_POSITIVE };

typedef struct {
    uint32_t width, height;  // active area, in photosites; at most FC_MOST_SIDE
    uint32_t file_width, file_height; // the same as in the file, which is more if it was made smaller to fit
    uint32_t stride;         // in uint16_t elements
    const uint16_t *data;    // first active photosite, black NOT subtracted
    bool mono;               // the sensor has no color filters; cfa is all green
    bool rgb;                // and mono: red, green and blue at every pixel, averaged
    const uint16_t *colors;  // those three for each pixel, without gaps; or null
    float colors_black[3];   // black level of each, with the same `white`
    bool scanner;            // made by a film scanner, not a camera
    bool finished;           // an ordinary TIFF, whoever made it: a picture rather than what a sensor measured. Always mono, and rgb if it has colors
    bool incomplete;         // the file ends before its picture does, and the rest is black
    bool corrected;          // the distortion of the lens is gone already, as in a panorama
    int polarity;            // FC_NEGATIVE or FC_POSITIVE if the scanner says so
    uint8_t cfa[4];          // color (0=R 1=G 2=B) at (row&1)*2 + (col&1)
    float black[4];          // black level for the same four positions
    float white;             // saturation level, same scale as data
    float as_shot[3];        // camera white balance multipliers, G = 1
    float to_srgb[9];        // from its colors, white balanced, to linear sRGB; row by row
    // What is known of its colors in two kinds of light, the warmer one first; both
    // are the same if there is only one. From a DNG that has it, or else LibRaw's own.
    // MOS files of Leaf only have `to_xyz`.
    float light[2];          // kelvin
    float from_xyz[2][9];    // from XYZ to its colors as they are; all 0 if unknown
    float to_xyz[2][9];      // from its colors, white balanced, to XYZ in D50; all 0 if not in the file
    // The same, but only what the file itself says; all 0 if it says nothing. Files that
    // aren't DNGs only have `file_to_xyz`.
    float file_light[2], file_from_xyz[2][9], file_to_xyz[2][9];
    float libraw_from_xyz[9]; // what LibRaw has for the camera; all 0 if it doesn't know it
    int32_t orientation;     // clockwise quarter turns needed to display upright
    float iso, shutter, aperture, focal;
    float sensor_diagonal;   // mm, 0 if unknown
    char make[64];
    char camera[128];
    char lens[128];
    char model[64];       // without the make
    char known_as[2][128]; // what else it may be called in profiles: by LibRaw, which has Hasselblad's own names, and by the DNG; or empty
    char lens_make[64];
    char artist[64];
    char date[20];        // 2026-10-15 12:30:00, or empty
    bool has_gps;
    double latitude, longitude;
    // What a DNG wants done to the picture after demosaicing, its tag OpcodeList3 as it is in
    // the file; or null. There as long as the FcRaw is. See src/resources/flat_field/gain_map.zig.
    const uint8_t *opcodes;
    size_t opcodes_size;
} FcRawInfo;

// Returns 0 on success. On failure `err` holds a human-readable reason. `done`
// (may be null) is set to how many thousandths of the work are done, for
// another thread to read. It stays as it was until the first of the file has
// arrived, which takes long if it has to be downloaded.
int fc_raw_open(const char *path, FcRaw **out, FcRawInfo *info, char *err, size_t err_len, uint32_t *done);
void fc_raw_close(FcRaw *raw);

// Only what is needed for a thumbnail, without decoding the picture: whether a
// scanner made it, and if so its polarity, and whether there are colors for the modes
// in color, as `mono` and `colors` above say. `finished` as above. False if it can't be read.
bool fc_raw_scanned(const char *path, bool *scanner, int *polarity, bool *colored, bool *finished);

// Whether a file named as a TIFF is a camera's RAW, as some old ones wrote them.
// Reads the start of the file, which downloads one that is only in the cloud.
bool fc_raw_in_tiff(const char *path);

// One tag of the file's metadata, as it is in the file. Only valid during the call.
enum { FC_TAGS_IMAGE, FC_TAGS_EXIF, FC_TAGS_GPS, FC_TAGS_INTEROP, FC_TAGS_MAKER, FC_TAGS_PANASONIC, FC_TAGS_KODAK };
typedef struct {
    int set;              // FC_TAGS_, as the same number means something else in each
    uint32_t directory;   // of FC_TAGS_IMAGE: which one, from 0
    uint32_t tag;
    uint32_t type, count; // as in TIFF
    bool big_endian;
    const uint8_t *bytes;
    size_t size;          // of `bytes`, which has only the start of long values
} FcRawTag;
typedef void (*FcRawTagFn)(void *context, const FcRawTag *tag);

// Goes through all metadata without decoding the picture, also of files that can't
// be opened otherwise. `xmp` gets the XMP packet, to be freed with free(), or null.
// False if the file can't be read.
bool fc_raw_tags(const char *path, FcRawTagFn found, void *context, char **xmp, size_t *xmp_size);

#ifdef __cplusplus
}
#endif
