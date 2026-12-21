#include "jxl_shim.h"

#include <jxl/encode_cxx.h>
#include <jxl/thread_parallel_runner_cxx.h>
#include <stdlib.h>
#include <vector>

extern "C" uint8_t *fc_jxl_encode(const uint16_t *pixels, uint32_t width, uint32_t height, int channels, float quality,
                                  bool lossless, const uint8_t *exif, size_t exif_len, const uint8_t *xmp, size_t xmp_len, size_t *out_len) {
    auto enc = JxlEncoderMake(nullptr);
    auto runner = JxlThreadParallelRunnerMake(nullptr, JxlThreadParallelRunnerDefaultNumWorkerThreads());
    if (!enc || !runner) return nullptr;
    if (JxlEncoderSetParallelRunner(enc.get(), JxlThreadParallelRunner, runner.get()) != JXL_ENC_SUCCESS) return nullptr;

    JxlBasicInfo info;
    JxlEncoderInitBasicInfo(&info);
    info.xsize = width;
    info.ysize = height;
    info.bits_per_sample = 16;
    info.num_color_channels = uint32_t(channels);
    info.uses_original_profile = lossless ? JXL_TRUE : JXL_FALSE;
    // 16-bit samples in a lossless file exceed codestream level 5.
    if (JxlEncoderUseContainer(enc.get(), JXL_TRUE) != JXL_ENC_SUCCESS) return nullptr;
    if (JxlEncoderSetBasicInfo(enc.get(), &info) != JXL_ENC_SUCCESS) return nullptr;
    const int level = JxlEncoderGetRequiredCodestreamLevel(enc.get());
    if (level > 0 && JxlEncoderSetCodestreamLevel(enc.get(), level) != JXL_ENC_SUCCESS) return nullptr;

    JxlColorEncoding color;
    JxlColorEncodingSetToSRGB(&color, channels == 1 ? JXL_TRUE : JXL_FALSE);
    if (JxlEncoderSetColorEncoding(enc.get(), &color) != JXL_ENC_SUCCESS) return nullptr;

    if (exif_len > 0 || xmp_len > 0) {
        if (JxlEncoderUseBoxes(enc.get()) != JXL_ENC_SUCCESS) return nullptr;
        std::vector<uint8_t> block(4, 0); // the TIFF header follows at once
        block.insert(block.end(), exif, exif + exif_len);
        if (exif_len > 0 && JxlEncoderAddBox(enc.get(), "Exif", block.data(), block.size(), JXL_FALSE) != JXL_ENC_SUCCESS) return nullptr;
        if (xmp_len > 0 && JxlEncoderAddBox(enc.get(), "xml ", xmp, xmp_len, JXL_FALSE) != JXL_ENC_SUCCESS) return nullptr;
        JxlEncoderCloseBoxes(enc.get());
    }

    JxlEncoderFrameSettings *frame = JxlEncoderFrameSettingsCreate(enc.get(), nullptr);
    if (!frame) return nullptr;
    // Effort 7 takes far longer on lossless 50 MP frames for a few percent.
    if (JxlEncoderFrameSettingsSetOption(frame, JXL_ENC_FRAME_SETTING_EFFORT, lossless ? 3 : 7) != JXL_ENC_SUCCESS) return nullptr;
    if (lossless ? JxlEncoderSetFrameLossless(frame, JXL_TRUE) != JXL_ENC_SUCCESS
                 : JxlEncoderSetFrameDistance(frame, JxlEncoderDistanceFromQuality(quality)) != JXL_ENC_SUCCESS) return nullptr;

    const JxlPixelFormat format = {uint32_t(channels), JXL_TYPE_UINT16, JXL_NATIVE_ENDIAN, 0};
    if (JxlEncoderAddImageFrame(frame, &format, pixels, size_t(width) * height * channels * 2) != JXL_ENC_SUCCESS) return nullptr;
    JxlEncoderCloseInput(enc.get());

    size_t capacity = size_t(width) * height * channels / 2 + 65536, used = 0;
    uint8_t *out = static_cast<uint8_t *>(malloc(capacity));
    while (out) {
        uint8_t *next = out + used;
        size_t available = capacity - used;
        const JxlEncoderStatus status = JxlEncoderProcessOutput(enc.get(), &next, &available);
        used = size_t(next - out);
        if (status == JXL_ENC_SUCCESS) {
            *out_len = used;
            return out;
        }
        if (status != JXL_ENC_NEED_MORE_OUTPUT) break;
        capacity *= 2;
        uint8_t *grown = static_cast<uint8_t *>(realloc(out, capacity));
        if (!grown) break;
        out = grown;
    }
    free(out);
    return nullptr;
}
