//! JPEG XL encoder and decoder, compiled from the pinned libjxl sources and the exact
//! dependency commits that release uses.
const std = @import("std");

pub fn build(b: *std.Build, app_target: std.Build.ResolvedTarget) *std.Build.Step.Compile {
    // Highway picks the best instructions at run time and expects to be compiled
    // for the plain architecture rather than tuned to the build machine.
    var query = app_target.query;
    query.cpu_model = .baseline;
    const target = b.resolveTargetQuery(query);

    const jxl = b.dependency("libjxl", .{});
    const highway = b.dependency("highway", .{});
    const brotli = b.dependency("brotli", .{});
    const skcms = b.dependency("skcms", .{});

    const mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
        .link_libc = true,
        .link_libcpp = true,
    });

    // Headers that upstream's CMake build generates.
    const generated = b.addWriteFiles();
    _ = generated.add("jxl/version.h",
        \\#pragma once
        \\#define JPEGXL_MAJOR_VERSION 0
        \\#define JPEGXL_MINOR_VERSION 13
        \\#define JPEGXL_PATCH_VERSION 0
        \\#define JPEGXL_COMPUTE_NUMERIC_VERSION(major,minor,patch) (((major)<<24) | ((minor)<<16) | ((patch)<<8) | 0)
        \\#define JPEGXL_NUMERIC_VERSION JPEGXL_COMPUTE_NUMERIC_VERSION(JPEGXL_MAJOR_VERSION, JPEGXL_MINOR_VERSION, JPEGXL_PATCH_VERSION)
        \\
    );
    inline for (.{ .{ "jxl_export.h", "JXL" }, .{ "jxl_cms_export.h", "JXL_CMS" }, .{ "jxl_threads_export.h", "JXL_THREADS" } }) |h| {
        _ = generated.add("jxl/" ++ h[0], "#pragma once\n#define " ++ h[1] ++ "_EXPORT\n#define " ++ h[1] ++ "_NO_EXPORT\n#define " ++ h[1] ++ "_DEPRECATED\n");
    }
    mod.addIncludePath(generated.getDirectory());
    mod.addIncludePath(jxl.path("lib/include"));
    mod.addIncludePath(jxl.path(""));
    mod.addIncludePath(highway.path(""));
    mod.addIncludePath(brotli.path("c/include"));
    mod.addIncludePath(skcms.path(""));

    const cpp = &.{
        "-std=c++17",              "-w",                               "-fno-exceptions",
        "-fno-rtti",               "-fmath-errno",                     "-fno-slp-vectorize",
        "-fno-vectorize",          "-fmerge-all-constants",            "-fno-sanitize=undefined",
        "-DJPEGXL_ENABLE_SKCMS=1", "-DJPEGXL_ENABLE_TRANSCODE_JPEG=1", "-DJPEGXL_ENABLE_BOXES=1",
        "-DJXL_STATIC_DEFINE",     "-DJXL_CMS_STATIC_DEFINE",          "-DJXL_THREADS_STATIC_DEFINE",
        "-DHWY_STATIC_DEFINE",     "-D__STDC_FORMAT_MACROS",
    };
    mod.addCSourceFiles(.{ .root = jxl.path(""), .files = &jxl_sources, .flags = cpp });
    mod.addCSourceFiles(.{ .root = highway.path(""), .files = &highway_sources, .flags = cpp });
    mod.addCSourceFiles(.{
        .root = skcms.path(""),
        .files = &.{ "skcms.cc", "src/skcms_TransformBaseline.cc" },
        .flags = &.{ "-std=c++17", "-w", "-fno-sanitize=undefined", "-DSKCMS_DISABLE_HSW", "-DSKCMS_DISABLE_SKX" },
    });
    mod.addCSourceFiles(.{ .root = brotli.path(""), .files = &brotli_sources, .flags = &.{ "-w", "-fno-sanitize=undefined" } });
    mod.addCSourceFile(.{ .file = b.path("src/output/export/jxl_shim.cpp"), .flags = cpp });
    mod.addCSourceFile(.{ .file = b.path("src/resources/raw/jxl_tile.cpp"), .flags = cpp });
    return b.addLibrary(.{ .name = "jxl", .linkage = .static, .root_module = mod });
}

const highway_sources = [_][]const u8{
    "hwy/abort.cc",
    "hwy/aligned_allocator.cc",
    "hwy/per_target.cc",
    "hwy/print.cc",
    "hwy/targets.cc",
    "hwy/timer.cc",
};

// From lib/jxl_lists.cmake: base, cms, dec, enc and threads.
const jxl_sources = [_][]const u8{
    "lib/jxl/cms/jxl_cms.cc",
    "lib/jxl/ac_strategy.cc",
    "lib/jxl/alpha.cc",
    "lib/jxl/ans_common.cc",
    "lib/jxl/blending.cc",
    "lib/jxl/chroma_from_luma.cc",
    "lib/jxl/coeff_order.cc",
    "lib/jxl/color_encoding_internal.cc",
    "lib/jxl/compressed_dc.cc",
    "lib/jxl/convolve_slow.cc",
    "lib/jxl/convolve_symmetric5.cc",
    "lib/jxl/dct_scales.cc",
    "lib/jxl/dec_ans.cc",
    "lib/jxl/dec_bit_reader.cc",
    "lib/jxl/dec_cache.cc",
    "lib/jxl/dec_context_map.cc",
    "lib/jxl/dec_external_image.cc",
    "lib/jxl/dec_frame.cc",
    "lib/jxl/dec_group.cc",
    "lib/jxl/dec_group_border.cc",
    "lib/jxl/dec_huffman.cc",
    "lib/jxl/dec_modular.cc",
    "lib/jxl/dec_noise.cc",
    "lib/jxl/dec_patch_dictionary.cc",
    "lib/jxl/dec_xyb.cc",
    "lib/jxl/decode.cc",
    "lib/jxl/entropy_coder.cc",
    "lib/jxl/epf.cc",
    "lib/jxl/fields.cc",
    "lib/jxl/frame_header.cc",
    "lib/jxl/headers.cc",
    "lib/jxl/huffman_table.cc",
    "lib/jxl/icc_codec.cc",
    "lib/jxl/icc_codec_common.cc",
    "lib/jxl/image.cc",
    "lib/jxl/image_bundle.cc",
    "lib/jxl/image_metadata.cc",
    "lib/jxl/image_ops.cc",
    "lib/jxl/loop_filter.cc",
    "lib/jxl/luminance.cc",
    "lib/jxl/memory_manager_internal.cc",
    "lib/jxl/modular/encoding/dec_ma.cc",
    "lib/jxl/modular/encoding/encoding.cc",
    "lib/jxl/modular/modular_image.cc",
    "lib/jxl/modular/transform/palette.cc",
    "lib/jxl/modular/transform/rct.cc",
    "lib/jxl/modular/transform/squeeze.cc",
    "lib/jxl/modular/transform/squeeze_params.cc",
    "lib/jxl/modular/transform/transform.cc",
    "lib/jxl/opsin_params.cc",
    "lib/jxl/passes_state.cc",
    "lib/jxl/quant_weights.cc",
    "lib/jxl/quantizer.cc",
    "lib/jxl/render_pipeline/low_memory_render_pipeline.cc",
    "lib/jxl/render_pipeline/render_pipeline.cc",
    "lib/jxl/render_pipeline/render_pipeline_stage.cc",
    "lib/jxl/render_pipeline/simple_render_pipeline.cc",
    "lib/jxl/render_pipeline/stage_blending.cc",
    "lib/jxl/render_pipeline/stage_chroma_upsampling.cc",
    "lib/jxl/render_pipeline/stage_cms.cc",
    "lib/jxl/render_pipeline/stage_epf.cc",
    "lib/jxl/render_pipeline/stage_from_linear.cc",
    "lib/jxl/render_pipeline/stage_gaborish.cc",
    "lib/jxl/render_pipeline/stage_noise.cc",
    "lib/jxl/render_pipeline/stage_patches.cc",
    "lib/jxl/render_pipeline/stage_splines.cc",
    "lib/jxl/render_pipeline/stage_spot.cc",
    "lib/jxl/render_pipeline/stage_to_linear.cc",
    "lib/jxl/render_pipeline/stage_tone_mapping.cc",
    "lib/jxl/render_pipeline/stage_upsampling.cc",
    "lib/jxl/render_pipeline/stage_write.cc",
    "lib/jxl/render_pipeline/stage_xyb.cc",
    "lib/jxl/render_pipeline/stage_ycbcr.cc",
    "lib/jxl/simd_util.cc",
    "lib/jxl/splines.cc",
    "lib/jxl/toc.cc",
    "lib/jxl/box_content_decoder.cc",
    "lib/jxl/decode_to_jpeg.cc",
    "lib/jxl/jpeg/dec_jpeg_data.cc",
    "lib/jxl/jpeg/dec_jpeg_data_writer.cc",
    "lib/jxl/jpeg/jpeg_data.cc",
    "lib/jxl/butteraugli/butteraugli.cc",
    "lib/jxl/enc_ac_strategy.cc",
    "lib/jxl/enc_adaptive_quantization.cc",
    "lib/jxl/enc_ans.cc",
    "lib/jxl/enc_ans_simd.cc",
    "lib/jxl/enc_aux_out.cc",
    "lib/jxl/enc_bit_writer.cc",
    "lib/jxl/enc_butteraugli_comparator.cc",
    "lib/jxl/enc_cache.cc",
    "lib/jxl/enc_chroma_from_luma.cc",
    "lib/jxl/enc_cluster.cc",
    "lib/jxl/enc_coeff_order.cc",
    "lib/jxl/enc_comparator.cc",
    "lib/jxl/enc_context_map.cc",
    "lib/jxl/enc_convolve_separable5.cc",
    "lib/jxl/enc_debug_image.cc",
    "lib/jxl/enc_detect_dots.cc",
    "lib/jxl/enc_dot_dictionary.cc",
    "lib/jxl/enc_entropy_coder.cc",
    "lib/jxl/enc_external_image.cc",
    "lib/jxl/enc_fast_lossless.cc",
    "lib/jxl/enc_fields.cc",
    "lib/jxl/enc_frame.cc",
    "lib/jxl/enc_gaborish.cc",
    "lib/jxl/enc_group.cc",
    "lib/jxl/enc_heuristics.cc",
    "lib/jxl/enc_huffman.cc",
    "lib/jxl/enc_huffman_tree.cc",
    "lib/jxl/enc_icc_codec.cc",
    "lib/jxl/enc_image_bundle.cc",
    "lib/jxl/enc_linalg.cc",
    "lib/jxl/enc_lz77.cc",
    "lib/jxl/enc_modular.cc",
    "lib/jxl/enc_modular_simd.cc",
    "lib/jxl/enc_noise.cc",
    "lib/jxl/enc_patch_dictionary.cc",
    "lib/jxl/enc_photon_noise.cc",
    "lib/jxl/enc_progressive_split.cc",
    "lib/jxl/enc_quant_weights.cc",
    "lib/jxl/enc_splines.cc",
    "lib/jxl/enc_toc.cc",
    "lib/jxl/enc_transforms.cc",
    "lib/jxl/enc_xyb.cc",
    "lib/jxl/encode.cc",
    "lib/jxl/jpeg/enc_jpeg_data.cc",
    "lib/jxl/jpeg/enc_jpeg_data_reader.cc",
    "lib/jxl/jpeg/enc_jpeg_huffman_decode.cc",
    "lib/jxl/modular/encoding/enc_debug_tree.cc",
    "lib/jxl/modular/encoding/enc_encoding.cc",
    "lib/jxl/modular/encoding/enc_ma.cc",
    "lib/jxl/modular/transform/enc_palette.cc",
    "lib/jxl/modular/transform/enc_rct.cc",
    "lib/jxl/modular/transform/enc_squeeze.cc",
    "lib/jxl/modular/transform/enc_transform.cc",
    "lib/threads/resizable_parallel_runner.cc",
    "lib/threads/thread_parallel_runner.cc",
    "lib/threads/thread_parallel_runner_internal.cc",
};

const brotli_sources = [_][]const u8{
    "c/common/constants.c",
    "c/common/context.c",
    "c/common/dictionary.c",
    "c/common/platform.c",
    "c/common/shared_dictionary.c",
    "c/common/transform.c",
    "c/dec/bit_reader.c",
    "c/dec/decode.c",
    "c/dec/huffman.c",
    "c/dec/prefix.c",
    "c/dec/state.c",
    "c/dec/static_init.c",
    "c/enc/backward_references.c",
    "c/enc/backward_references_hq.c",
    "c/enc/bit_cost.c",
    "c/enc/block_splitter.c",
    "c/enc/brotli_bit_stream.c",
    "c/enc/cluster.c",
    "c/enc/command.c",
    "c/enc/compound_dictionary.c",
    "c/enc/compress_fragment.c",
    "c/enc/compress_fragment_two_pass.c",
    "c/enc/dictionary_hash.c",
    "c/enc/encode.c",
    "c/enc/encoder_dict.c",
    "c/enc/entropy_encode.c",
    "c/enc/fast_log.c",
    "c/enc/histogram.c",
    "c/enc/literal_cost.c",
    "c/enc/memory.c",
    "c/enc/metablock.c",
    "c/enc/static_dict.c",
    "c/enc/static_dict_lut.c",
    "c/enc/static_init.c",
    "c/enc/utf8_util.c",
};
