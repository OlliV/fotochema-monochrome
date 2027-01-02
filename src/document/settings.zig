//! What can be set on a picture: the tools in the side panel, and the parts
//! each of them consists of.
//!
//! `Part.info` is the one place that says which fields of an `Edit` belong
//! together. Eyes, the dots that mark changes, and copying all go by it. A new
//! field in `Edit` that no part claims does not compile.
const std = @import("std");
const Edit = @import("edits/edit.zig").Edit;
const Medium = @import("edits/edit.zig").Medium;
const modes = @import("modes.zig");
const geo = @import("../core/geometry/geometry.zig");
const masks = @import("../pipeline/masks/masks.zig");
const heal = @import("../pipeline/repair/heal.zig");

/// The tools, in the default order of the panel.
pub const Section = enum {
    source,
    flat,
    film,
    lens,
    original,
    frame,
    perspective,
    grade,
    curve,
    film_look,
    slices,
    toning,
    noise,
    presence,
    detail,
    vignette,
    hdr,
    /// Those all over the film; `heal` is for single places.
    defects,
    heal,
    smart,
    masks,
    /// Not a tool: it has a window of its own.
    info,

    pub const tools = blk: {
        const all = std.enums.values(Section);
        break :blk all[0 .. all.len - 1];
    };

    pub fn title(s: Section) []const u8 {
        return switch (s) {
            .source => "RAW to monochrome",
            .flat => "Flat field",
            .film => "Film",
            .lens => "Scanning lens",
            .original => "Taking lens",
            .frame => "Frame",
            .perspective => "Perspective",
            .grade => "Grade",
            .curve => "Point curve",
            .film_look => "Film look",
            .slices => "Color slices",
            .toning => "Toning",
            .noise => "Noise reduction",
            .presence => "Presence",
            .detail => "Detail",
            .vignette => "Vignette",
            .hdr => "HDR",
            .defects => "Film defects",
            .heal => "Heal",
            .smart => "Smart looks",
            .masks => "Masks",
            .info => "Metadata",
        };
    }

    /// As in the side panel, where some tools are for something else if the
    /// picture isn't of film.
    pub fn titleFor(s: Section, medium: Medium) []const u8 {
        return modes.of(medium).name(s);
    }

    /// Whether the tool does anything to such a picture.
    pub fn suits(s: Section, medium: Medium) bool {
        return modes.of(medium).has(s);
    }

    pub fn parts(s: Section) Set {
        var set: Set = .empty;
        for (std.enums.values(Part)) |p| if (p.info().section == s) set.insert(p);
        return set;
    }
};

/// Whether `parts` cover a field of one of the structs in `Edit`.
pub fn includes(parts: Set, comptime of: []const u8, field: []const u8) bool {
    for (std.enums.values(Part)) |p| if (parts.contains(p)) for (p.info().fields) |name| {
        if (std.mem.eql(u8, name, of)) return true;
        if (std.mem.startsWith(u8, name, of ++ ".") and std.mem.eql(u8, name[of.len + 1 ..], field)) return true;
    };
    return false;
}

/// What can be copied on its own. The names are saved in the app's settings.
pub const Part = enum {
    medium,
    method,
    white_balance,
    process,
    filters,
    flat,
    polarity,
    levels,
    lens_profile,
    lens_strength,
    lens_edges,
    lens_center,
    original_profile,
    original_strength,
    original_center,
    orientation,
    straighten,
    crop,
    perspective,
    exposure,
    contrast,
    printing,
    lift_gamma_gain,
    wheels,
    chroma,
    slices,
    roll_off,
    shadows_highlights,
    toe_shoulder,
    curve,
    channel_curves,
    film_look,
    toning,
    noise,
    texture_clarity,
    dehaze,
    sharpening,
    blur,
    vignette,
    hdr,
    mottle,
    heal,
    smart,
    masks,
    info_camera,
    info_lens,
    info_film,
    info_frame,
    info_exposure,
    info_date,
    info_location,
    info_development,
    info_caption,
    info_copyright,

    pub const Info = struct {
        section: Section,
        title: []const u8,
        /// Paths into `Edit`, each a field or a whole struct.
        fields: []const []const u8,
        /// Copied unless the user says otherwise. Not what was measured in, or
        /// fitted to, one picture.
        usual: bool = true,
    };

    pub fn info(p: Part) Info {
        return switch (p) {
            // In the first section only for want of a better one: resetting or hiding
            // it leaves this alone, as it is compared with a picture of the same kind.
            .medium => .{ .section = .source, .title = "Mode", .fields = &.{"medium"} },
            .method => .{ .section = .source, .title = "Method and channel mix", .fields = &.{ "source.mode", "source.mix" } },
            .white_balance => .{ .section = .source, .title = "White balance", .fields = &.{ "source.wb_r", "source.wb_b" } },
            .process => .{ .section = .source, .title = "Process", .fields = &.{"camera_profile"} },
            .filters => .{ .section = .source, .title = "Color head", .fields = &.{"filtration"} },
            .flat => .{ .section = .flat, .title = "Flat field", .fields = &.{"flat"} },
            .polarity => .{ .section = .film, .title = "Negative or positive", .fields = &.{"tone.invert"} },
            .levels => .{ .section = .film, .title = "Film base and range", .fields = &.{ "tone.base", "tone.range", "colors" }, .usual = false },
            .lens_profile => .{ .section = .lens, .title = "Profile and focus distance", .fields = &.{ "lens.enabled", "lens.path", "lens.name", "lens.distance", "lens.coefficients" } },
            .lens_strength => .{ .section = .lens, .title = "Amount of correction", .fields = &.{ "lens.distortion", "lens.vignetting", "lens.ca" } },
            .lens_edges => .{ .section = .lens, .title = "Vignetting by hand", .fields = &.{"lens.manual"} },
            .lens_center => .{ .section = .lens, .title = "Centre", .fields = &.{ "lens.offset", "lens.sensor" }, .usual = false },
            .original_profile => .{ .section = .original, .title = "Profile and film format", .fields = &.{ "original.enabled", "original.path", "original.name", "original.distance", "original.coefficients", "original.format" }, .usual = false },
            .original_strength => .{ .section = .original, .title = "Amount of correction", .fields = &.{ "original.distortion", "original.vignetting", "original.bend", "original.edges" }, .usual = false },
            .original_center => .{ .section = .original, .title = "Centre", .fields = &.{ "original.offset", "original.film" }, .usual = false },
            .orientation => .{ .section = .frame, .title = "Orientation", .fields = &.{ "geometry.turns", "geometry.mirror" }, .usual = false },
            .straighten => .{ .section = .frame, .title = "Straighten", .fields = &.{"geometry.angle"}, .usual = false },
            .crop => .{ .section = .frame, .title = "Crop", .fields = &.{ "geometry.crop", "geometry.punch" }, .usual = false },
            .perspective => .{ .section = .perspective, .title = "Perspective", .fields = &.{"geometry.perspective"}, .usual = false },
            .exposure => .{ .section = .grade, .title = "Exposure", .fields = &.{"tone.exposure"} },
            .contrast => .{ .section = .grade, .title = "Contrast and pivot", .fields = &.{ "tone.contrast", "tone.pivot" } },
            .printing => .{ .section = .grade, .title = "Paper grade", .fields = &.{"tone.printing"} },
            .lift_gamma_gain => .{ .section = .grade, .title = "Lift, gamma and gain", .fields = &.{ "tone.lift", "tone.gamma", "tone.gain" } },
            .wheels => .{ .section = .grade, .title = "Colors of lift, gamma and gain", .fields = &.{"wheels"} },
            .chroma => .{ .section = .grade, .title = "Saturation, color boost and hue", .fields = &.{"chroma"} },
            .slices => .{ .section = .slices, .title = "Color slices", .fields = &.{"slices"} },
            .roll_off => .{ .section = .grade, .title = "Roll-off", .fields = &.{"roll_off"} },
            .shadows_highlights => .{ .section = .grade, .title = "Shadows and highlights", .fields = &.{ "tone.shadows", "tone.highlights" } },
            .toe_shoulder => .{ .section = .grade, .title = "Toe and shoulder", .fields = &.{ "tone.toe", "tone.shoulder" } },
            .curve => .{ .section = .curve, .title = "Point curve", .fields = &.{"tone.curve"} },
            .channel_curves => .{ .section = .curve, .title = "Curves of red, green and blue", .fields = &.{"channel_curves"} },
            .film_look => .{ .section = .film_look, .title = "Film look", .fields = &.{"film_look"} },
            .toning => .{ .section = .toning, .title = "Toning", .fields = &.{"toning"} },
            .noise => .{ .section = .noise, .title = "Noise reduction", .fields = &.{"noise"} },
            .texture_clarity => .{ .section = .presence, .title = "Texture and clarity", .fields = &.{ "presence.texture", "presence.clarity" } },
            .dehaze => .{ .section = .presence, .title = "Dehaze", .fields = &.{"presence.dehaze"} },
            .sharpening => .{ .section = .detail, .title = "Sharpening", .fields = &.{ "detail.sharpen", "detail.radius", "detail.masking" } },
            .blur => .{ .section = .detail, .title = "Blur", .fields = &.{ "detail.blur", "detail.blur_radius", "detail.keep_edges" } },
            .vignette => .{ .section = .vignette, .title = "Vignette", .fields = &.{"vignette"} },
            .hdr => .{ .section = .hdr, .title = "HDR", .fields = &.{"hdr"} },
            .mottle => .{ .section = .defects, .title = "Mottle", .fields = &.{"mottle"} },
            .heal => .{ .section = .heal, .title = "Heal", .fields = &.{"heal"}, .usual = false },
            .smart => .{ .section = .smart, .title = "Smart looks", .fields = &.{"smart"}, .usual = false },
            .masks => .{ .section = .masks, .title = "Masks", .fields = &.{"masks"}, .usual = false },
            .info_camera => .{ .section = .info, .title = "Camera", .fields = &.{ "info.camera_make", "info.camera" }, .usual = false },
            .info_lens => .{ .section = .info, .title = "Lens and focal length", .fields = &.{ "info.lens_make", "info.lens", "info.focal" }, .usual = false },
            .info_film => .{ .section = .info, .title = "Film and ISO", .fields = &.{ "info.film", "info.iso" }, .usual = false },
            .info_frame => .{ .section = .info, .title = "Frame", .fields = &.{"info.frame"}, .usual = false },
            .info_exposure => .{ .section = .info, .title = "Shutter and aperture", .fields = &.{ "info.shutter", "info.aperture" }, .usual = false },
            .info_date => .{ .section = .info, .title = "Date taken", .fields = &.{"info.date"}, .usual = false },
            .info_location => .{ .section = .info, .title = "Location", .fields = &.{"info.location"}, .usual = false },
            .info_development => .{ .section = .info, .title = "Developer and development", .fields = &.{ "info.developer", "info.development" }, .usual = false },
            .info_caption => .{ .section = .info, .title = "Title and caption", .fields = &.{ "info.title", "info.caption" }, .usual = false },
            .info_copyright => .{ .section = .info, .title = "Creator and copyright", .fields = &.{ "info.creator", "info.copyright", "info.status", "info.usage", "info.url" }, .usual = false },
        };
    }
};

/// Facts about the picture that are kept in `Edit`, but are nobody's to set.
const facts = [_][]const u8{ "geometry.src_w", "geometry.src_h", "source.sensor", "source.demosaic" };

pub const Set = std.EnumSet(Part);

pub const usual: Set = blk: {
    var set: Set = .empty;
    for (std.enums.values(Part)) |p| if (p.info().usual) set.insert(p);
    break :blk set;
};

/// What only means something for the kind of sensor it was made for: color, or
/// monochrome.
pub const sensor_bound: Set = Section.parts(.source).differenceWith(.initOne(.medium)).unionWith(Section.parts(.flat));

/// What only means something for a camera, or only for a scanner. A scanner
/// evens out its own light, and its lens has no profile.
pub const scan_bound: Set = sensor_bound.unionWith(Section.parts(.lens)).unionWith(.initOne(.medium));

/// What doesn't go between an ordinary TIFF and a RAW: the lens was most likely
/// corrected before it was made.
pub const finished_bound: Set = sensor_bound.unionWith(Section.parts(.lens));

/// What means something else in every mode. The settings of tools that one of
/// them doesn't have come on top.
pub const medium_bound: Set = Section.parts(.film).unionWith(Section.parts(.lens)).unionWith(.initMany(&.{ .method, .white_balance }));

/// Those of `parts` that can't go from one picture to the other.
pub fn unfit(from: *const Edit, to: *const Edit, parts: Set) Set {
    var out: Set = .empty;
    if (from.source.sensor != to.source.sensor) {
        const scan = from.source.sensor == .scan or to.source.sensor == .scan;
        const finished = from.source.sensor == .finished or to.source.sensor == .finished;
        out = if (scan) scan_bound else if (finished) finished_bound else sensor_bound;
    }
    // A scan may have them: `Document.unfit` knows.
    if (to.source.sensor == .mono and modes.of(from.medium).channels == .three) out.insert(.medium);
    // What was left over from another mode is nothing the user sees there.
    out.setUnion(modes.parts(from.medium).complement());
    // Unless it becomes one of the same kind.
    if (from.medium != to.medium and !parts.differenceWith(out).contains(.medium)) {
        out.setUnion(medium_bound);
        out.setUnion(modes.parts(to.medium).complement());
    }
    return parts.intersectWith(out);
}

/// What a preset is made of unless the user says otherwise. The lens profile
/// is found by itself, the light has to do with how it was scanned, mottle with
/// the film, and noise with how little light there was.
pub const look = usual.differenceWith(.initMany(&.{ .medium, .lens_profile, .lens_edges, .flat, .mottle, .noise }));

/// What belongs to the piece of film rather than to how it is graded. A fresh
/// start on the same picture keeps it.
pub const film: Set = Section.parts(.info).unionWith(Section.parts(.original)).unionWith(.initMany(&.{ .medium, .flat, .levels, .lens_center, .orientation, .straighten, .crop, .perspective, .mottle, .noise, .heal }));

/// What "before" has in common with "after", so that they show the same thing
/// and only the work on it differs.
const common: Set = .initMany(&.{ .medium, .flat, .polarity, .lens_profile, .lens_strength, .lens_edges, .lens_center, .original_profile, .original_strength, .original_center, .orientation, .straighten, .crop, .perspective });

/// `e` before anything was done to it but turning it into a picture.
/// `initial` is the untouched starting point of the same picture.
pub fn before(e: *const Edit, initial: *const Edit) Edit {
    var b = initial.*;
    keep(&b, e, common);
    return b;
}

/// What a straight proof keeps of an edit besides `common`: how the scan was
/// turned into grey, and the film base and range, which measuring a roll makes
/// the same for all its frames.
const straight: Set = common.unionWith(.initMany(&.{ .method, .white_balance, .process, .levels }));

/// `e` as on a contact print: everything at one exposure and contrast, so that
/// the negatives can be judged rather than the work on them.
pub fn proof(e: *const Edit, initial: *const Edit) Edit {
    var b = initial.*;
    keep(&b, e, straight);
    return b;
}

comptime {
    @setEvalBranchQuota(400_000);
    claim(Edit, "");
}

fn claim(comptime T: type, comptime prefix: []const u8) void {
    for (std.meta.fieldNames(T)) |name| {
        const path = prefix ++ name;
        var owners = 0;
        for (facts) |f| owners += @intFromBool(std.mem.eql(u8, f, path));
        for (std.enums.values(Part)) |p| for (p.info().fields) |f| {
            owners += @intFromBool(std.mem.eql(u8, f, path));
        };
        if (owners == 1) continue;
        if (owners > 1) @compileError("Edit." ++ path ++ " belongs to more than one part");
        const F = @FieldType(T, name);
        if (@typeInfo(F) != .@"struct") @compileError("Edit." ++ path ++ " belongs to no part; add it to Part.info in settings.zig");
        claim(F, path ++ ".");
    }
}

/// Length of the first name in a path, if more follow.
fn first(comptime path: []const u8) ?usize {
    for (path, 0..) |ch, i| if (ch == '.') return i;
    return null;
}

fn Field(comptime T: type, comptime path: []const u8) type {
    const n = first(path) orelse return @FieldType(T, path);
    return Field(@FieldType(T, path[0..n]), path[n + 1 ..]);
}

fn at(base: anytype, comptime path: []const u8) *const Field(@TypeOf(base.*), path) {
    if (comptime first(path)) |n| return at(&@field(base, path[0..n]), path[n + 1 ..]);
    return &@field(base, path);
}

fn assign(e: *Edit, from: *const Edit, comptime p: Part) void {
    @setEvalBranchQuota(400_000);
    inline for (comptime p.info().fields) |path| @constCast(at(e, path)).* = at(from, path).*;
}

/// Take parts from another edit of the same picture.
pub fn keep(e: *Edit, from: *const Edit, parts: Set) void {
    @setEvalBranchQuota(400_000);
    inline for (comptime std.enums.values(Part)) |p| if (parts.contains(p)) assign(e, from, p);
}

fn sameField(a: anytype, b: @TypeOf(a)) bool {
    const T = @TypeOf(a.*);
    if (T == heal.List) return heal.same(a.*, b.*);
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "sameLook")) return a.sameLook(b);
    return std.meta.eql(a.*, b.*);
}

/// The parts that are different.
pub fn differences(a: *const Edit, b: *const Edit) Set {
    @setEvalBranchQuota(400_000);
    var set: Set = .empty;
    inline for (comptime std.enums.values(Part)) |p| {
        inline for (comptime p.info().fields) |path| {
            if (!sameField(at(a, path), at(b, path))) set.insert(p);
        }
    }
    // The whole scan is another rectangle when it is turned.
    if (std.meta.eql(a.geometry.crop, a.geometry.full()) and std.meta.eql(b.geometry.crop, b.geometry.full())) set.remove(.crop);
    return set;
}

/// Whether the settings of one tool are different, as far as `a` has them.
pub fn differs(s: Section, a: *const Edit, b: *const Edit) bool {
    return differences(a, b).intersectWith(s.parts()).intersectWith(modes.parts(a.medium)).count() > 0;
}

/// Make `e` as it would be if a tool had not been used. `initial` is the
/// untouched starting point of the same picture.
pub fn leaveOut(e: *Edit, initial: *const Edit, s: Section) void {
    @setEvalBranchQuota(400_000);
    switch (s) {
        // What is measured or matched at the start is a correction as well.
        .flat => e.flat.enabled = false,
        .lens => {
            e.lens.enabled = false;
            e.lens.manual = .{};
        },
        .original => e.original.enabled = false,
        .hdr => e.hdr.enabled = false,
        .noise => e.noise.enabled = false,
        .film => {
            e.tone.invert = false;
            e.tone.base = initial.tone.base;
            e.colors.measured = false;
        },
        .frame => {
            // The whole scan, but still the right way up.
            e.geometry.angle = 0;
            e.geometry.punch = 1;
            e.geometry.crop = e.geometry.full();
        },
        .perspective => {
            const crop = e.geometry.crop;
            const whole = !e.geometry.isCropped();
            e.geometry.tilt(.{});
            if (!whole and e.geometry.cropFits(crop)) e.geometry.crop = crop;
        },
        else => inline for (comptime std.enums.values(Part)) |p| {
            if (p.info().section == s) assign(e, initial, p);
        },
    }
}

/// Set a tool back to `initial`, the untouched starting point of the same
/// picture. Unlike `leaveOut`, nothing that was chosen in it is kept.
pub fn reset(e: *Edit, initial: *const Edit, s: Section) void {
    switch (s) {
        // The crop depends on them. Which way up the film lay is no matter of taste.
        .frame, .perspective => leaveOut(e, initial, s),
        else => keep(e, initial, s.parts()),
    }
}

/// Give `e` some parts of `from`, which may be the edit of another picture.
/// Parts that are `unfit` stay as they are. Strokes and repairs are copied into
/// `arena`. A lens profile still has to be
/// resolved for the picture.
pub fn transfer(arena: std.mem.Allocator, e: *Edit, from: *const Edit, wanted: Set) !void {
    @setEvalBranchQuota(400_000);
    const parts = wanted.differenceWith(unfit(from, e, wanted));
    const there: geo.Vec = .{ .x = from.geometry.src_w, .y = from.geometry.src_h };
    const here: geo.Vec = .{ .x = e.geometry.src_w, .y = e.geometry.src_h };
    var out = e.*;
    inline for (comptime std.enums.values(Part)) |p| if (parts.contains(p)) switch (p) {
        .orientation, .straighten, .crop, .perspective => {}, // together, below
        .heal => out.heal = try heal.fitted(arena, from.heal, there, here),
        .masks => out.masks = try from.masks.fitted(arena, there, here),
        .smart => out.smart = from.smart.unfound(),
        // The film lies elsewhere in every scan.
        .original_center => out.original.offset = from.original.offset,
        // Otherwise it was only measured, and is of no use.
        .white_balance => if (from.source.mode == .color) assign(&out, from, p),
        // What a file knows of its own light is better than what another knows, or doesn't.
        .flat => if (!e.flat.from_file or from.flat.light.text.len > 0 and !from.flat.from_file) {
            out.flat = from.flat;
            out.flat.from_file = false;
        } else if (from.flat.from_file) {
            out.flat.enabled = from.flat.enabled;
        },
        else => assign(&out, from, p),
    };
    // The same numbers, though each picture was measured on its own.
    if (parts.contains(.filters) and from.colors.measured and out.colors.measured) out.filtration = from.filtration.moved(from.colors.filters, out.colors.filters);
    out.geometry.take(from.geometry, .{
        .orientation = parts.contains(.orientation),
        .straighten = parts.contains(.straighten),
        .crop = parts.contains(.crop),
        .perspective = parts.contains(.perspective),
    });
    e.* = out;
}

/// A copy that shares nothing with the original.
pub fn dupe(arena: std.mem.Allocator, v: anytype) !@TypeOf(v) {
    const T = @TypeOf(v);
    switch (@typeInfo(T)) {
        .@"struct" => {
            if (@hasDecl(T, "shared")) return v;
            var out = v;
            inline for (comptime std.meta.fieldNames(T)) |name| @field(out, name) = try dupe(arena, @field(v, name));
            return out;
        },
        .@"union" => switch (v) {
            inline else => |x, tag| return @unionInit(T, @tagName(tag), try dupe(arena, x)),
        },
        .array => |info| {
            if (@typeInfo(info.child) != .@"struct") return v;
            var out = v;
            for (&out) |*x| x.* = try dupe(arena, x.*);
            return out;
        },
        .pointer => |info| {
            comptime std.debug.assert(info.size == .slice);
            // Empty lists are compared by where they are, too.
            if (v.len == 0) return v;
            const out = try arena.alloc(info.child, v.len);
            for (out, v) |*x, y| x.* = try dupe(arena, y);
            return out;
        },
        else => return v,
    }
}

/// Such as "method,-crop"; a dash is left out.
pub fn format(set: Set, buf: []u8) [:0]const u8 {
    var w: std.Io.Writer = .fixed(buf[0 .. buf.len - 1]);
    for (std.enums.values(Part), 0..) |p, i| {
        w.print("{s}{s}{s}", .{ if (i > 0) "," else "", if (set.contains(p)) "" else "-", @tagName(p) }) catch {};
    }
    buf[w.end] = 0;
    return buf[0..w.end :0];
}

/// Parts the text does not mention, such as later additions, are as in `rest`.
pub fn parse(text: []const u8, rest: Set) Set {
    var set = rest;
    var it = std.mem.tokenizeScalar(u8, text, ',');
    while (it.next()) |word| {
        const off = word[0] == '-';
        set.setPresent(std.meta.stringToEnum(Part, if (off) word[1..] else word) orelse continue, !off);
    }
    return set;
}

// ---------------------------------------------------------------- tests

/// An edit with every part changed.
fn changed(initial: Edit) Edit {
    var e = initial;
    e.source = .{ .mode = .color, .wb_r = 2, .mix = .{ 1, 0, 0 } };
    e.tone = .{ .invert = !initial.tone.invert, .base = -0.5, .range = 1.1, .exposure = 1, .contrast = 0.2, .gamma = 0.1, .shadows = 0.3, .toe = 0.4, .printing = .{ .grade = 3 } };
    e.flat = .{ .enabled = true, .aperture = 8, .light = .{ .text = "light" } };
    e.lens.enabled = true;
    e.lens.distortion = 0.5;
    e.lens.manual.amount = 0.3;
    e.original = .{ .enabled = true, .bend = 0.02, .offset = .{ 1, -2 }, .format = .f6x6 };
    _ = e.tone.curve.insert(.{ 0.4, 0.5 });
    e.toning.shadows.amount = 0.3;
    e.presence = .{ .texture = 0.1, .clarity = 0.2, .dehaze = 0.3 };
    e.detail = .{ .sharpen = 0.5, .blur = 0.1 };
    e.vignette.edges = 0.5;
    e.hdr.enabled = true;
    e.mottle.amount = 0.5;
    e.smart.add(.{ .dramatic_sky = .{ .amount = 0.3 } });
    _ = e.masks.append(.{ .invert = true, .strokes = &.{.{ .points = .{ .xy = &.{.{ 30, 40 }} } }} });
    e.heal = &.{.{ .from = .{ 20, 0 }, .points = .{ .xy = &.{.{ 50, 60 }} } }};
    e.geometry.flipHorizontal();
    e.geometry.angle = 2;
    e.geometry.perspective = .{ .vertical = 5, .rotate = 1 };
    e.geometry.crop = .{ .x0 = -30, .y0 = -20, .x1 = 10, .y1 = 40 };
    e.geometry.punch = 1.5;
    for (std.enums.values(@import("../resources/metadata/metadata.zig").Field)) |f| std.debug.assert(e.info.set(f, switch (f) {
        .status => "Copyrighted",
        .date => "2020",
        .location => "1, 2",
        else => "100",
    }));
    return e;
}

test "each tool is reset on its own" {
    const initial: Edit = .{ .geometry = .init(300, 200, 1), .tone = .{ .base = -0.4 } };
    const e = changed(initial);
    for (Section.tools) |s| {
        var after = e;
        reset(&after, &initial, s);
        // Of the tools that film in monochrome has.
        for (Section.tools) |other| try std.testing.expectEqual(s == other and s.suits(e.medium), differs(other, &e, &after));
        if (s == .frame) {
            try std.testing.expect(!after.geometry.isCropped() and after.geometry.punch == 1);
            try std.testing.expectEqual(e.geometry.mirror, after.geometry.mirror);
        } else try std.testing.expect(!differs(s, &after, &initial));
        // Nothing is left to do.
        var again = after;
        reset(&again, &initial, s);
        try std.testing.expect(!differs(s, &again, &after));
    }
}

test "each part is copied on its own" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const initial: Edit = .{ .geometry = .init(300, 200, 1), .tone = .{ .base = -0.4 } };
    const from = changed(initial);
    // Whether it is of film decides what else can be copied, so it has a test
    // of its own. The filters are only for color film, the process only for
    // digital pictures in color, the wheels, the curves of the channels, saturation and the film look only for color, and the centre of a
    // shifted lens is nothing that film has.
    const apart: Set = .initMany(&.{ .medium, .lens_center, .filters, .process, .wheels, .channel_curves, .chroma, .film_look, .slices, .roll_off, .noise });
    try std.testing.expectEqual(Set.full.differenceWith(apart), differences(&initial, &from));
    for (std.enums.values(Part)) |p| {
        if (apart.contains(p)) continue;
        var e = initial;
        try transfer(arena.allocator(), &e, &from, .initOne(p));
        var want: Set = .initOne(p);
        // Turning a whole scan makes the crop smaller.
        if (p == .straighten) want.insert(.crop);
        try std.testing.expectEqual(want, differences(&initial, &e));
    }
    var all = initial;
    try transfer(arena.allocator(), &all, &from, .full);
    try std.testing.expectEqualDeep(from, all);
    try std.testing.expect(all.heal.ptr != from.heal.ptr and all.heal[0].points.xy.ptr != from.heal[0].points.xy.ptr);
    try std.testing.expect(all.masks.items[0].strokes.ptr != from.masks.items[0].strokes.ptr);
    const copy = try dupe(arena.allocator(), from);
    try std.testing.expectEqualDeep(from, copy);
    try std.testing.expect(copy.masks.items[0].strokes[0].points.xy.ptr != from.masks.items[0].strokes[0].points.xy.ptr);
}

test "curves of the channels are copied and reset in color only" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const initial: Edit = .{ .medium = .color_digital, .geometry = .init(300, 200, 0) };
    var from = initial;
    _ = from.channel_curves.green.insert(.{ 0.4, 0.5 });
    try std.testing.expect(differs(.curve, &from, &initial));
    var e = initial;
    try transfer(arena.allocator(), &e, &from, .initOne(.channel_curves));
    try std.testing.expectEqual(from, e);
    reset(&e, &initial, .curve);
    try std.testing.expectEqual(initial, e);
    var mono: Edit = .{ .geometry = .init(300, 200, 0) };
    try transfer(arena.allocator(), &mono, &from, .initOne(.channel_curves));
    try std.testing.expectEqual(@as(usize, 0), mono.channel_curves.green.len);
}

test "noise reduction goes from one digital picture in color to another, and nowhere else" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const from: Edit = .{ .medium = .color_digital, .geometry = .init(300, 200, 0), .noise = .{ .enabled = true, .luminance = 0.3 } };
    for (std.enums.values(Medium)) |m| {
        const initial: Edit = .{ .medium = m, .geometry = .init(300, 200, 0) };
        var e = initial;
        try transfer(arena.allocator(), &e, &from, .initOne(.noise));
        try std.testing.expectEqual(if (m == .color_digital) from else initial, e);
        try std.testing.expectEqual(m == .color_digital, !e.grain().isNone());
    }
    try std.testing.expect(usual.contains(.noise) and !look.contains(.noise));
    // Hidden, it still knows how much.
    var hidden = from;
    leaveOut(&hidden, &.{}, .noise);
    try std.testing.expect(hidden.grain().isNone() and hidden.noise.luminance == 0.3);
}

test "what has no effect in a picture does not count" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const initial: Edit = .{ .geometry = .init(300, 200, 0) };
    var e = initial;
    e.geometry.rotateClockwise();
    e.vignette.midpoint = 0.5;
    e.toning.balance = 0.5;
    try std.testing.expectEqual(Set.initOne(.orientation), differences(&e, &initial));
    var from = initial;
    from.source.wb_r = 3;
    try transfer(arena.allocator(), &e, &from, .initOne(.white_balance));
    try std.testing.expectEqual(@as(f32, 1), e.source.wb_r);
}

test "what is made for a color sensor stays away from a monochrome one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const color = changed(.{ .geometry = .init(300, 200, 0) });
    var mono: Edit = .{ .geometry = .init(300, 200, 0), .source = .{ .sensor = .mono } };
    const untouched = mono;
    try std.testing.expectEqual(sensor_bound.unionWith(.initMany(&.{ .lens_center, .filters, .wheels, .channel_curves, .chroma, .film_look, .slices, .roll_off, .noise })), unfit(&color, &mono, .full));
    try std.testing.expectEqual(Set.initMany(&.{ .lens_center, .filters, .process, .wheels, .channel_curves, .chroma, .film_look, .slices, .roll_off, .noise }), unfit(&color, &color, .full));
    try transfer(arena.allocator(), &mono, &color, .full);
    try std.testing.expectEqual(untouched.source, mono.source);
    try std.testing.expectEqual(untouched.flat, mono.flat);
    try std.testing.expectEqual(color.tone.exposure, mono.tone.exposure);
    // And the other way round.
    var back = color;
    try transfer(arena.allocator(), &back, &untouched, .full);
    try std.testing.expectEqual(color.source, back.source);
    try std.testing.expectEqual(color.flat, back.flat);
    try std.testing.expectEqual(untouched.tone.exposure, back.tone.exposure);
}

test "the light and the lens of a camera stay away from a scan, but not those of the film" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var mono: Edit = changed(.{ .geometry = .init(300, 200, 0) });
    mono.source.sensor = .mono;
    var scan: Edit = .{ .geometry = .init(300, 200, 0), .source = .{ .sensor = .scan } };
    const untouched = scan;
    const unfitting = scan_bound.unionWith(.initMany(&.{ .wheels, .channel_curves, .chroma, .film_look, .slices, .roll_off, .noise }));
    try std.testing.expectEqual(unfitting, unfit(&mono, &scan, .full));
    try std.testing.expectEqual(unfitting, unfit(&scan, &mono, .full));
    try std.testing.expect(scan_bound.contains(.lens_profile) and !scan_bound.contains(.original_profile));
    try transfer(arena.allocator(), &scan, &mono, .full);
    try std.testing.expectEqual(untouched.flat, scan.flat);
    try std.testing.expectEqual(untouched.lens, scan.lens);
    try std.testing.expectEqual(mono.original, scan.original);
    try std.testing.expectEqual(mono.tone.exposure, scan.tone.exposure);
}

test "the centre of a shifted lens goes from one digital picture to another" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const initial: Edit = .{ .medium = .digital, .geometry = .init(300, 200, 0) };
    var from = initial;
    from.lens.offset = .{ 3, -4 };
    from.lens.sensor = 50;
    var e = initial;
    try transfer(arena.allocator(), &e, &from, .initOne(.lens_center));
    try std.testing.expectEqual(from, e);
    try std.testing.expectEqual(Set.initOne(.lens_center), differences(&initial, &e));
    try std.testing.expectEqual(e, before(&e, &initial));
    try std.testing.expect(differs(.lens, &e, &initial));
    // Left over without effect, it is nothing the user changed.
    var left = e;
    left.medium = .film;
    try std.testing.expect(!differs(.lens, &left, &initial));
    reset(&e, &initial, .lens);
    try std.testing.expectEqual(initial, e);
    var of_film: Edit = .{ .geometry = .init(300, 200, 0) };
    try transfer(arena.allocator(), &of_film, &from, .initOne(.lens_center));
    try std.testing.expectEqual([2]f32{ 0, 0 }, of_film.lens.offset);
}

test "what is made for film stays away from other pictures, unless they become film" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const of_film = changed(.{ .geometry = .init(300, 200, 0) });
    var digital: Edit = .{ .medium = .digital, .geometry = .init(300, 200, 0), .tone = .{ .invert = false } };
    const untouched = digital;
    const rest = Set.full.differenceWith(.initOne(.medium));
    const unlike = medium_bound.unionWith(modes.parts(.digital).complement());
    try std.testing.expect(unlike.contains(.lens_center));
    try std.testing.expectEqual(unlike, unfit(&of_film, &digital, rest));
    try std.testing.expectEqual(unlike, unfit(&digital, &of_film, rest));
    try std.testing.expectEqual(modes.parts(.digital).complement(), unfit(&digital, &digital, .full));
    try std.testing.expectEqual(modes.parts(.film).complement(), unfit(&of_film, &digital, .full));
    try transfer(arena.allocator(), &digital, &of_film, rest);
    try std.testing.expectEqual(.digital, digital.medium);
    try std.testing.expect(!digital.tone.invert);
    try std.testing.expectEqual(untouched.tone.base, digital.tone.base);
    try std.testing.expectEqual(untouched.source, digital.source);
    try std.testing.expectEqual(untouched.lens, digital.lens);
    try std.testing.expectEqual(untouched.mottle, digital.mottle);
    try std.testing.expectEqual(of_film.tone.exposure, digital.tone.exposure);
    // A scan never becomes digital.
    var scan: Edit = .{ .geometry = .init(300, 200, 0), .source = .{ .sensor = .scan } };
    try transfer(arena.allocator(), &scan, &untouched, .full);
    try std.testing.expect(scan.medium == .film and scan.tone.invert);
}

test "the filters go from one color film to another, and stay out of the rest" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const from: Edit = .{ .medium = .color_film, .geometry = .init(300, 200, 0), .filtration = .{ .yellow = 20 } };
    var to: Edit = .{ .medium = .color_film, .geometry = .init(300, 200, 0) };
    try transfer(arena.allocator(), &to, &from, .initOne(.filters));
    try std.testing.expectEqual(from.filtration, to.filtration);
    // Once they are measured, the numbers on the dials are the same.
    var known = from;
    known.colors = .{ .measured = true, .filters = .{ .yellow = 50 } };
    to.colors = .{ .measured = true, .filters = .{ .yellow = 60 } };
    try transfer(arena.allocator(), &to, &known, .initOne(.filters));
    try std.testing.expectEqual(10, to.filtration.yellow);
    var grey: Edit = .{ .geometry = .init(300, 200, 0) };
    try transfer(arena.allocator(), &grey, &from, .initOne(.filters));
    try std.testing.expectEqual(Edit{ .geometry = .init(300, 200, 0) }, grey);
}

test "repairs and masks fit a scan of another size" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var from: Edit = .{ .geometry = .init(300, 200, 0) };
    from.heal = &.{.{ .radius = 10, .from = .{ 21, -8 }, .points = .{ .xy = &.{.{ 150, 50 }} } }};
    _ = from.masks.append(.{ .shape = .{ .radial = .{ .center = .{ .x = 150, .y = 100 }, .axis = .{ .x = 30, .y = 0 }, .other = 20 } } });
    from.geometry.crop = .{ .x0 = -50, .y0 = -40, .x1 = 100, .y1 = 60 };
    var e: Edit = .{ .geometry = .init(600, 420, 0) };
    try transfer(arena.allocator(), &e, &from, .full);
    try std.testing.expectEqual(heal.Spot{ .radius = 20, .from = .{ 42, -16 }, .points = e.heal[0].points }, e.heal[0]);
    try std.testing.expectEqual([2]i32{ 300, 110 }, e.heal[0].points.xy[0]); // both from the middle
    try std.testing.expectEqual(masks.Radial{ .center = .{ .x = 300, .y = 210 }, .axis = .{ .x = 60, .y = 0 }, .other = 40 }, e.masks.items[0].shape.radial);
    try std.testing.expectEqual(geo.Rect{ .x0 = -100, .y0 = -80, .x1 = 200, .y1 = 120 }, e.geometry.crop);
    try std.testing.expectEqual(420, e.geometry.src_h);
}

test "the choice of parts survives being saved, and odd text is tolerated" {
    var buf: [1024]u8 = undefined;
    const set: Set = .initMany(&.{ .crop, .exposure });
    try std.testing.expectEqual(set, parse(format(set, &buf), usual));
    try std.testing.expectEqual(Set.full, parse(format(.full, &buf), .empty));
    try std.testing.expectEqual(usual, parse("-,future,,", usual));
    try std.testing.expect(parse("crop", .empty).contains(.crop) and !parse("-exposure", usual).contains(.exposure));
}

test "before keeps the frame, the polarity and the lens" {
    const initial: Edit = .{ .geometry = .init(300, 200, 0), .tone = .{ .base = -0.4 } };
    var e = initial;
    e.tone.invert = !e.tone.invert;
    e.flat.enabled = true;
    e.lens.enabled = true;
    e.lens.vignetting = 0.5;
    e.lens.manual.amount = 0.3;
    e.original = .{ .enabled = true, .bend = 0.02, .film = .whole(300, 200) };
    e.geometry.rotateClockwise();
    e.geometry.straighten(3, .centered(40, 60));
    e.geometry.tilt(.{ .vertical = 4 });
    try std.testing.expectEqual(e, before(&e, &initial));
    const framed = e;
    e.tone.base = -0.6;
    e.tone.exposure = 1;
    e.source.mode = .color;
    e.vignette.edges = 0.5;
    e.toning.shadows.amount = 0.3;
    e.heal = &.{.{}};
    _ = e.masks.append(.{});
    try std.testing.expectEqual(framed, before(&e, &initial));
}

test "a straight proof keeps the film base and range, but none of the grade" {
    const initial: Edit = .{ .geometry = .init(300, 200, 0), .tone = .{ .base = -0.4, .range = 1.5 } };
    var e = initial;
    e.geometry.rotateClockwise();
    e.tone.base = -0.6;
    e.tone.range = 1.8;
    e.source.mode = .color;
    const kept = e;
    e.tone.exposure = 1;
    e.tone.contrast = 0.4;
    e.toning.shadows.amount = 0.3;
    e.heal = &.{.{}};
    _ = e.masks.append(.{});
    try std.testing.expectEqual(kept, proof(&e, &initial));
}

test "which parts include a field" {
    const mine: Set = .initMany(&.{ .crop, .info_film });
    try std.testing.expect(includes(mine, "info", "film") and includes(mine, "info", "iso"));
    try std.testing.expect(!includes(mine, "info", "creator") and !includes(.empty, "info", "film"));
}

test "the light a file knows itself isn't pasted over, except by a picture of it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const Light = @FieldType(@FieldType(Edit, "flat"), "light");
    const own: Light = .{ .text = "own" };
    const other: Light = .{ .text = "other" };
    var from: Edit = .{};
    var to: Edit = .{ .flat = .{ .enabled = true, .from_file = true, .light = own } };
    try transfer(arena.allocator(), &to, &from, .initOne(.flat));
    try std.testing.expect(to.flat.enabled and to.flat.light.text.ptr == own.text.ptr);
    from.flat = .{ .enabled = false, .from_file = true, .light = other };
    try transfer(arena.allocator(), &to, &from, .initOne(.flat));
    try std.testing.expect(!to.flat.enabled and to.flat.light.text.ptr == own.text.ptr);
    from.flat = .{ .enabled = true, .light = other };
    try transfer(arena.allocator(), &to, &from, .initOne(.flat));
    try std.testing.expect(to.flat.enabled and !to.flat.from_file and to.flat.light.text.ptr == other.text.ptr);
    // Good for others, but then it isn't their own.
    from.flat = .{ .enabled = true, .from_file = true, .light = own };
    to.flat = .{};
    try transfer(arena.allocator(), &to, &from, .initOne(.flat));
    try std.testing.expect(to.flat.enabled and !to.flat.from_file and to.flat.light.text.ptr == own.text.ptr);
}
