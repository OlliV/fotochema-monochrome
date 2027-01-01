// Minimal C ABI over the decoder of libjxl, for the tiles of DNGs.
#pragma once
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    FC_JXL_READ,
    FC_JXL_CUT_SHORT, // the data ends before the picture does
    FC_JXL_DAMAGED,
    FC_JXL_UNSUPPORTED, // not whole numbers, or other channels than asked for
} FcJxlResult;

// Decodes the picture that `data` starts with; what follows it doesn't matter. The
// numbers are as they were before they were compressed, in the bits they had then.
// `*pixels` is malloc'd, or reused if it is large enough for `*room` numbers. Only
// uses the thread it is called on.
FcJxlResult fc_jxl_decode(const uint8_t *data, size_t len, uint32_t channels, uint16_t **pixels, size_t *room, uint32_t *width, uint32_t *height);

#ifdef __cplusplus
}
#endif
