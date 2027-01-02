const std = @import("std");
const libjxl = @import("build_libjxl.zig");
const version = @import("build.zig.zon").version;

const app_name = "Fotochema Monochrome.app";
/// Oldest macOS the app runs on; the window resize cursors need it.
const min_macos: std.SemanticVersion = .{ .major = 15, .minor = 0, .patch = 0 };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{
        .default_target = .{
            // Run on any Mac of this architecture, not just the one building it.
            .cpu_model = .baseline,
            .os_tag = .macos,
            .os_version_min = .{ .semver = min_macos },
        },
    });
    const identity = b.option([]const u8, "sign", "Code signing identity (default: sign for this Mac only)") orelse "-";
    // Zig only looks for the SDK itself when building for the exact system it runs on.
    const sdk = std.mem.trim(u8, b.run(&.{ "xcrun", "--sdk", "macosx", "--show-sdk-path" }), "\n");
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
    const about = b.addOptions();
    about.addOption([]const u8, "version", version);
    root.addOptions("about", about); // exported files say what made them
    // Assistants look things up in it.
    root.addAnonymousImport("guide", .{ .root_source_file = b.path("docs/guide.md") });
    root.addAnonymousImport("fwg_reference", .{ .root_source_file = b.path("docs/fwg/fwg_reference.json") }); // for tests
    root.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System/Library/Frameworks" }) });
    root.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
    root.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/lib" }) });
    root.linkLibrary(libraw);
    root.linkLibrary(libjxl.build(b, target));
    const objc_flags: []const []const u8 = &.{ "-fobjc-arc", "-Wall", "-Wextra", "-Wno-unused-parameter" };
    root.addCSourceFiles(.{
        .files = &.{ "src/platform/application.m", "src/platform/dialogs.m", "src/platform/export_dialog.m", "src/platform/files.m", "src/platform/gpu.m", "src/platform/headless.m", "src/platform/images.m", "src/platform/inspector.m", "src/platform/menus.m", "src/platform/papers.m", "src/platform/pdf.m", "src/platform/view.m", "src/platform/fields.m", "src/platform/map.m", "src/platform/settings.m", "src/platform/assistant.m", "src/platform/monitoring.m", "src/platform/network.m", "src/platform/inpaint.m", "src/platform/skyseg.m", "src/platform/parts.m", "src/platform/people.m", "src/platform/weights.m", "src/platform/model.m", "src/resources/raw/tiff.m" },
        .flags = objc_flags,
    });
    const decklink = findDeckLink(b);
    if (decklink) |include| {
        root.link_libcpp = true;
        root.addSystemIncludePath(include);
        root.addCSourceFile(.{ .file = b.path("src/platform/decklink.mm"), .flags = &.{ "-fobjc-arc", "-Wall", "-Wextra", "-Wno-unused-parameter", "-std=c++17" } });
        root.addCSourceFile(.{ .file = include.path(b, "DeckLinkAPIDispatch.cpp"), .flags = &.{ "-std=c++17", "-w" } });
    } else root.addCSourceFile(.{ .file = b.path("src/platform/decklink_none.m"), .flags = objc_flags });
    for ([_][]const u8{ "AppKit", "Foundation", "Metal", "MetalPerformanceShaders", "MetalPerformanceShadersGraph", "QuartzCore", "CoreText", "CoreGraphics", "ImageIO", "PDFKit", "ColorSync", "UniformTypeIdentifiers", "MapKit", "CoreLocation", "CoreFoundation", "CoreVideo", "IOKit", "Vision" }) |name| {
        root.linkFramework(name, .{});
    }

    root.linkSystemLibrary("sqlite3", .{}); // for the catalogs of Lightroom

    const exe = b.addExecutable(.{ .name = "fotochema-monochrome", .root_module = root });
    const help_tool = b.createModule(.{ .root_source_file = b.path("tools/help.zig"), .target = b.graph.host });
    const app = bundle(b, exe, helpPages(b, help_tool), identity, decklink != null);
    b.getInstallStep().dependOn(&b.addInstallDirectory(.{
        .source_dir = app,
        .install_dir = .prefix,
        .install_subdir = app_name,
    }).step);

    const run = b.addSystemCommand(&.{"/usr/bin/env"});
    run.addFileArg(app.path(b, "Contents/MacOS/fotochema-monochrome"));
    run.addPassthruArgs();
    b.step("run", "Run the editor").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = root });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = help_tool })).step);
}

/// The headers of Blackmagic's DeckLink SDK, for video output. Whoever builds the
/// app has to get it from them, as `DeckLink_SDK` beside this file. Without it,
/// the app is built without video output.
fn findDeckLink(b: *std.Build) ?std.Build.LazyPath {
    const include = "DeckLink_SDK/Mac/include";
    const header = include ++ "/DeckLinkAPI.h";
    // Look again at each build. `dependOnFileMetadata` fails if there is no such file.
    b.graph.poisonCache();
    b.root.root_dir.handle.access(b.graph.io, b.pathJoin(&.{ b.root.sub_path, header }), .{}) catch return null;
    return b.path(include);
}

/// The pages of the help book, made from the user guide, docs/guide.md.
fn helpPages(b: *std.Build, tool: *std.Build.Module) std.Build.LazyPath {
    const run = b.addRunArtifact(b.addExecutable(.{ .name = "help", .root_module = tool }));
    run.setName("help pages from docs/guide.md");
    const pages = run.addOutputDirectoryArg("help");
    // The guide and the pictures it shows, so that changing one makes the book again.
    _ = run.addDepFileOutputArg2("help.d", .{});
    run.addFileArg(b.path("assets/help.css"));
    run.addFileArg2(b.path("docs/guide.md"), .{ .make_absolute = true });
    return pages;
}

/// The signed .app around the executable.
fn bundle(b: *std.Build, exe: *std.Build.Step.Compile, help: std.Build.LazyPath, identity: []const u8, decklink: bool) std.Build.LazyPath {
    const run = b.addSystemCommand(&.{"/bin/sh"});
    run.setName("bundle " ++ app_name);
    run.addFileArg(b.path("tools/bundle.sh"));
    const app = run.addOutputDirectoryArg(app_name);
    run.addArgs(&.{ version, b.fmt("{d}.{d}", .{ min_macos.major, min_macos.minor }), identity });
    run.addFileArg(exe.getEmittedBin());
    run.addFileArg(b.path("assets/Info.plist"));
    run.addFileArg(b.path("assets/AppIcon.icns"));
    run.addFileArg(b.path("assets/Credits.html"));
    run.addDirectoryArg(help);
    run.addFileArg(b.path("assets/Help-Info.plist"));
    run.addFileArg(b.path("assets/assistant/manifest.json"));
    run.addFileArg(b.path("assets/assistant/start.sh"));
    if (decklink) run.addFileArg(b.path("assets/DeckLink.entitlements")) else run.addArg("");
    run.addDirectoryArg(b.path("assets/film_looks"));
    run.addArg("Fotochema Monochrome");
    run.addFileArg(b.path("LICENSE.txt"));
    for ([_][3][]const u8{
        .{ "LibRaw", "libraw", "COPYRIGHT" },
        .{ "LibRaw", "libraw", "LICENSE.LGPL" },
        .{ "libjxl", "libjxl", "LICENSE" },
        .{ "Highway", "highway", "LICENSE-BSD3" },
        .{ "Brotli", "brotli", "LICENSE" },
        .{ "skcms", "skcms", "LICENSE" },
    }) |licence| {
        run.addArg(licence[0]);
        run.addFileArg(b.dependency(licence[1], .{}).path(licence[2]));
    }
    return app;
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
    // Never LIBRAW_NOTHREADS: with it decoders of different files share their
    // state, and the app reads several files at once.
    const flags = &.{ "-std=c++17", "-w", "-DLIBRAW_NODLL", "-DNO_JASPER", "-DNO_JPEG", "-DNO_LCMS", "-fno-sanitize=undefined" };
    mod.addIncludePath(dep.path(""));
    mod.addCSourceFiles(.{ .root = dep.path(""), .files = &libraw_sources, .flags = flags });
    mod.addCSourceFile(.{ .file = b.path("src/resources/raw/libraw_shim.cpp"), .flags = flags });
    mod.addCSourceFile(.{ .file = b.path("src/resources/raw/shrink.cpp"), .flags = flags });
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
