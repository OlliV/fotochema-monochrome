#include "jxl_tile.h"

#include <jxl/decode_cxx.h>
#include <stdlib.h>

extern "C" FcJxlResult fc_jxl_decode(const uint8_t *data, size_t len, uint32_t channels, uint16_t **pixels, size_t *room, uint32_t *width, uint32_t *height) {
    auto made = JxlDecoderMake(nullptr);
    JxlDecoder *dec = made.get();
    if (!dec) return FC_JXL_DAMAGED;
    if (JxlDecoderSubscribeEvents(dec, JXL_DEC_BASIC_INFO | JXL_DEC_COLOR_ENCODING | JXL_DEC_FULL_IMAGE) != JXL_DEC_SUCCESS) return FC_JXL_DAMAGED;
    JxlDecoderSetKeepOrientation(dec, JXL_TRUE);
    if (JxlDecoderSetInput(dec, data, len) != JXL_DEC_SUCCESS) return FC_JXL_DAMAGED;
    // Not closed: then it would call data that was cut short an error.

    const JxlPixelFormat format = {channels, JXL_TYPE_UINT16, JXL_NATIVE_ENDIAN, 0};
    JxlBasicInfo info = {};
    for (;;) {
        switch (JxlDecoderProcessInput(dec)) {
        case JXL_DEC_BASIC_INFO:
            if (JxlDecoderGetBasicInfo(dec, &info) != JXL_DEC_SUCCESS) return FC_JXL_DAMAGED;
            if (info.num_color_channels != channels || info.exponent_bits_per_sample || info.bits_per_sample > 16) return FC_JXL_UNSUPPORTED;
            if (!info.xsize || !info.ysize || info.xsize > 65535 || info.ysize > 65535) return FC_JXL_DAMAGED;
            break;
        case JXL_DEC_COLOR_ENCODING: {
            // Lossy ones are kept in a space of their own, and have to come back in
            // the one they came from. That is only a name: the colors are the camera's.
            JxlColorEncoding color;
            if (!info.uses_original_profile) {
                if (JxlDecoderGetColorAsEncodedProfile(dec, JXL_COLOR_PROFILE_TARGET_ORIGINAL, &color) != JXL_DEC_SUCCESS) return FC_JXL_UNSUPPORTED;
                if (JxlDecoderSetOutputColorProfile(dec, &color, nullptr, 0) != JXL_DEC_SUCCESS) return FC_JXL_UNSUPPORTED;
            }
            break;
        }
        case JXL_DEC_NEED_IMAGE_OUT_BUFFER: {
            const size_t n = size_t(info.xsize) * info.ysize * channels;
            if (n > *room) {
                uint16_t *more = static_cast<uint16_t *>(realloc(*pixels, n * sizeof(uint16_t)));
                if (!more) return FC_JXL_DAMAGED;
                *pixels = more;
                *room = n;
            }
            if (JxlDecoderSetImageOutBuffer(dec, &format, *pixels, n * sizeof(uint16_t)) != JXL_DEC_SUCCESS) return FC_JXL_DAMAGED;
            const JxlBitDepth depth = {JXL_BIT_DEPTH_FROM_CODESTREAM, 0, 0};
            if (JxlDecoderSetImageOutBitDepth(dec, &depth) != JXL_DEC_SUCCESS) return FC_JXL_DAMAGED;
            break;
        }
        case JXL_DEC_FULL_IMAGE:
            *width = info.xsize;
            *height = info.ysize;
            return FC_JXL_READ;
        case JXL_DEC_NEED_MORE_INPUT: return FC_JXL_CUT_SHORT;
        default: return FC_JXL_DAMAGED;
        }
    }
}
