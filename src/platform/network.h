// A neural network that takes noise away, on the GPU; see network.m and src/tools/denoiser.zig.
#pragma once
#include <stdbool.h>
#include <stddef.h>

typedef struct FcNetwork FcNetwork;

// Side of a tile, in cells of two by two photosites.
#define FC_NETWORK_SIDE 512

// The models the app knows, from the oldest to the newest. They stay here when there are
// newer ones, as pictures were edited with them.
#define FC_MODELS 1
typedef struct {
    const char *id;   // in saved edits, so it never changes
    const char *name;            // with the version
    const char *kind, *version;  // the same, apart
    const char *maker, *license;
    const char *about; // a sentence or two for Settings
    const char *file; // what it is called on this Mac
    const char *url, *page;
    const char *sha256;
    long long size;
    int first_norm;   // the number of its first step that evens out channels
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
