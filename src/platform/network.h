// Neural networks on the GPU, and the models for them: one that takes noise away, see
// network.m and src/pipeline/color/noise/denoiser.zig, one that fills holes, see inpaint.m and
// src/pipeline/repair/inpaint.zig, one that finds the sky, see skyseg.m and src/pipeline/smart_looks/sky.zig,
// and one that tells hair, faces and glasses apart, see parts.m and src/pipeline/smart_looks/features.zig.
#pragma once
#include <stdbool.h>
#include <stddef.h>

typedef struct FcNetwork FcNetwork;

// Side of a tile, in cells of two by two photosites.
#define FC_NETWORK_SIDE 512

// The models the app knows, from the oldest to the newest. They stay here when there are
// newer ones, as pictures were edited with them.
#define FC_MODELS 4
enum { FC_MODEL_NOISE, FC_MODEL_HEAL, FC_MODEL_SKY, FC_MODEL_PARTS, FC_MODEL_USES };
typedef struct {
    int use;
    const char *id;   // in saved edits, so it never changes
    const char *name;            // with the version
    const char *kind, *version;  // the same, apart
    const char *maker, *license;
    const char *about; // a sentence or two for Settings
    const char *file; // what it is called on this Mac
    const char *host; // who has it, and so sees who downloads it
    const char *url, *page;
    const char *sha256;
    long long size;
    int first;        // the number of its first step that has no name
} FcModel;
const FcModel *fc_model(int i);

// Whether the file is that model, byte for byte. Reads all of it.
bool fc_model_is_whole(int model, const char *path);

// Any thread, but one at a time. Takes about a second. Null if the file isn't the
// model or the GPU can't do it.
FcNetwork *fc_network_open(int model, const char *path);
// `in` is red, green of the red rows, green of the blue rows, and blue, each SIDE by
// SIDE, from 0 at black to 1. `out` is red, green and blue, each twice as wide and high.
bool fc_network_run(FcNetwork *n, const float *in, float *out);
void fc_network_close(FcNetwork *n);

// The same for the one that fills holes. Its side in pixels.
#define FC_INPAINT_SIDE 512
typedef struct FcInpainter FcInpainter;
FcInpainter *fc_inpainter_open(int model, const char *path);
// `in` is red, green and blue, each SIDE by SIDE, from 0 to 1. `hole` is 1 where it is to be
// filled, and 0 elsewhere. `out` is as `in`, and only means something in the hole.
bool fc_inpainter_run(FcInpainter *n, const float *in, const float *hole, float *out);
void fc_inpainter_close(FcInpainter *n);

// The same for the one that finds the sky. Its side in pixels.
#define FC_SKY_SIDE 320
typedef struct FcSkyFinder FcSkyFinder;
FcSkyFinder *fc_sky_open(int model, const char *path);
// `in` is red, green and blue, each SIDE by SIDE, from 0 to 1. `out` is as large, 1 where
// there is sky and 0 elsewhere.
bool fc_sky_run(FcSkyFinder *n, const float *in, float *out);
void fc_sky_close(FcSkyFinder *n);

// The same for the one that tells the parts of people apart. Its side in pixels.
#define FC_PARTS_SIDE 256
enum { FC_PART_BACKGROUND, FC_PART_HAIR, FC_PART_BODY, FC_PART_FACE, FC_PART_CLOTHES, FC_PART_OTHER, FC_PARTS }; // glasses and hats are other
typedef struct FcPartFinder FcPartFinder;
FcPartFinder *fc_parts_open(int model, const char *path);
// `in` is a picture of SIDE by SIDE, with red, green and blue of each pixel together, from 0
// to 1. `out` has how much each pixel is of each part, which are together as well.
bool fc_parts_run(FcPartFinder *n, const float *in, float *out);
void fc_parts_close(FcPartFinder *n);

// People, which macOS finds without a model of ours. In pixels of the picture, from the top left.
typedef struct {
    float x, y, w, h; // the middle and size; of a face from the eyebrows to the chin
    float roll;       // how far the head leans, in radians
    float yaw;        // how far it is turned, negative to the left of the picture
} FcFace;
// The models of Apple for that, all of them in the framework Vision, for Settings to list.
enum { FC_VISION_MODELS = 5 };
typedef struct {
    const char *finds, *name;
    int revision;
} FcVisionModel;
const FcVisionModel *fc_vision_model(int i);
// What found them, for the edit to keep.
enum { FC_VISION_PEOPLE, FC_VISION_FACES, FC_VISION_FEATURES };
void fc_people_name(int what, char *out, size_t size);
// `rgba` is a picture as on a screen, `w` by `h`, upright. `out` is as large, 1 where there
// are people. `bodies`, if any, get everybody from the head to the waist, and `whose` a number
// for whom each place belongs to, which tells at most four apart and is 0 for nobody. Returns
// false if it failed. Any thread.
typedef struct {
    FcFace *faces, *bodies;
    int face_count, body_count; // how many there is room for, and then how many there are
    uint8_t *whose;
} FcPeople;
bool fc_people_find(const uint8_t *rgba, size_t w, size_t h, float *out, FcPeople *people);
// Only the numbers, in a part of the picture that is `stride` wide, where they tell those few
// people apart better. All 0 if it failed.
void fc_people_apart(const uint8_t *rgba, size_t stride, size_t w, size_t h, uint8_t *whose);
// Points along the features of one face, in a close-up. They are always there, and guessed for
// what is hidden. Left and right are as in the picture. Returns false if there are none.
enum { FC_FACE_LEFT_EYE, FC_FACE_RIGHT_EYE, FC_FACE_LEFT_BROW, FC_FACE_RIGHT_BROW, FC_FACE_LIPS, FC_FACE_MOUTH, FC_FACE_JAW, FC_FACE_PARTS };
typedef struct {
    float xy[128][2];
    int from[FC_FACE_PARTS + 1]; // where each part starts, and the last one ends; no part has more than 32
} FcFacePoints;
bool fc_face_points(const uint8_t *rgba, size_t w, size_t h, const FcFace *face, FcFacePoints *out);
