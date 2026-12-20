const std = @import("std");
const libjxl = @import("build_libjxl.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const libraw = buildLibRaw(b, target);

    const headers = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
    });

    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = headers.createModule() }},
    });
    root.linkLibrary(libraw);
    root.linkLibrary(libjxl.build(b, target));
    root.addCSourceFile(.{
        .file = b.path("src/platform/macos.m"),
        .flags = &.{ "-fobjc-arc", "-Wall", "-Wextra", "-Wno-unused-parameter" },
    });
    for ([_][]const u8{ "AppKit", "Foundation", "Metal", "QuartzCore", "CoreText", "CoreGraphics", "ImageIO", "UniformTypeIdentifiers" }) |name| {
        root.linkFramework(name, .{});
    }

    const exe = b.addExecutable(.{ .name = "fotochema-monochrome", .root_module = root });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Run the editor").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = root });
    b.step("test", "Run unit tests").dependOn(&b.addRunArtifact(tests).step);
}

/// LibRaw compiled from the pinned source package. Always optimised: a debug
/// build of the lossless-JPEG decoder takes many seconds on a 50 MP file.
fn buildLibRaw(b: *std.Build, target: std.Build.ResolvedTarget) *std.Build.Step.Compile {
    const dep = b.dependency("libraw", .{});
    const mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
        .link_libc = true,
        .link_libcpp = true,
    });
    const flags = &.{ "-std=c++17", "-w", "-DLIBRAW_NODLL", "-DLIBRAW_NOTHREADS", "-DNO_JASPER", "-DNO_JPEG", "-DNO_LCMS", "-fno-sanitize=undefined" };
    mod.addIncludePath(dep.path(""));
    mod.addCSourceFiles(.{ .root = dep.path(""), .files = &libraw_sources, .flags = flags });
    mod.addCSourceFile(.{ .file = b.path("src/raw/libraw_shim.cpp"), .flags = flags });
    return b.addLibrary(.{ .name = "raw", .linkage = .static, .root_module = mod });
}

// Everything in LibRaw except the *_ph.cpp "placeholder" stubs.
const libraw_sources = [_][]const u8{
    "src/decoders/canon_600.cpp",
    "src/decoders/crx.cpp",
    "src/decoders/decoders_dcraw.cpp",
    "src/decoders/decoders_libraw.cpp",
    "src/decoders/decoders_libraw_dcrdefs.cpp",
    "src/decoders/dng.cpp",
    "src/decoders/fp_dng.cpp",
    "src/decoders/fuji_compressed.cpp",
    "src/decoders/generic.cpp",
    "src/decoders/kodak_decoders.cpp",
    "src/decoders/load_mfbacks.cpp",
    "src/decoders/olympus14.cpp",
    "src/decoders/pana8.cpp",
    "src/decoders/smal.cpp",
    "src/decoders/sonycc.cpp",
    "src/decoders/unpack.cpp",
    "src/decoders/unpack_thumb.cpp",
    "src/decompressors/losslessjpeg.cpp",
    "src/demosaic/aahd_demosaic.cpp",
    "src/demosaic/ahd_demosaic.cpp",
    "src/demosaic/dcb_demosaic.cpp",
    "src/demosaic/dht_demosaic.cpp",
    "src/demosaic/misc_demosaic.cpp",
    "src/demosaic/xtrans_demosaic.cpp",
    "src/integration/dngsdk_glue.cpp",
    "src/integration/rawspeed_glue.cpp",
    "src/libraw_c_api.cpp",
    "src/libraw_datastream.cpp",
    "src/metadata/adobepano.cpp",
    "src/metadata/canon.cpp",
    "src/metadata/ciff.cpp",
    "src/metadata/cr3_parser.cpp",
    "src/metadata/epson.cpp",
    "src/metadata/exif_gps.cpp",
    "src/metadata/fuji.cpp",
    "src/metadata/hasselblad_model.cpp",
    "src/metadata/identify.cpp",
    "src/metadata/identify_tools.cpp",
    "src/metadata/kodak.cpp",
    "src/metadata/leica.cpp",
    "src/metadata/makernotes.cpp",
    "src/metadata/mediumformat.cpp",
    "src/metadata/minolta.cpp",
    "src/metadata/misc_parsers.cpp",
    "src/metadata/nikon.cpp",
    "src/metadata/normalize_model.cpp",
    "src/metadata/olympus.cpp",
    "src/metadata/p1.cpp",
    "src/metadata/pentax.cpp",
    "src/metadata/samsung.cpp",
    "src/metadata/sony.cpp",
    "src/metadata/tiff.cpp",
    "src/postprocessing/aspect_ratio.cpp",
    "src/postprocessing/dcraw_process.cpp",
    "src/postprocessing/mem_image.cpp",
    "src/postprocessing/postprocessing_aux.cpp",
    "src/postprocessing/postprocessing_utils.cpp",
    "src/postprocessing/postprocessing_utils_dcrdefs.cpp",
    "src/preprocessing/ext_preprocess.cpp",
    "src/preprocessing/raw2image.cpp",
    "src/preprocessing/subtract_black.cpp",
    "src/tables/cameralist.cpp",
    "src/tables/colorconst.cpp",
    "src/tables/colordata.cpp",
    "src/tables/wblists.cpp",
    "src/utils/curves.cpp",
    "src/utils/decoder_info.cpp",
    "src/utils/init_close_utils.cpp",
    "src/utils/open.cpp",
    "src/utils/phaseone_processing.cpp",
    "src/utils/read_utils.cpp",
    "src/utils/thumb_utils.cpp",
    "src/utils/utils_dcraw.cpp",
    "src/utils/utils_libraw.cpp",
    "src/write/apply_profile.cpp",
    "src/write/file_write.cpp",
    "src/write/tiff_writer.cpp",
    "src/x3f/x3f_parse_process.cpp",
    "src/x3f/x3f_utils_patched.cpp",
};
