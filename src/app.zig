//! The editor: window layout, tools and keyboard commands.
const std = @import("std");
const c = @import("c");
const mono = @import("mono.zig");
const noise = @import("tools/noise.zig");
const denoiser = @import("tools/denoiser.zig");
const models = @import("models.zig");
const inpaint = @import("tools/heal/inpaint.zig");
const finder = @import("tools/smart_looks/finder.zig");
const smart = @import("tools/smart_looks/looks.zig");
const tone = @import("tone.zig");
const detail = @import("tools/detail.zig");
const calming = @import("tools/calm.zig");
const curve = @import("tools/curve.zig");
const slices = @import("tools/slices.zig");
const geo = @import("tools/frame/geometry.zig");
const analysis = @import("analysis.zig");
const ui_mod = @import("ui.zig");
const document = @import("document.zig");
const Document = document.Document;
const Edit = @import("document.zig").Edit;
const Rendered = @import("document.zig").Rendered;
const exporter = @import("export/export.zig");
const ExportPresets = @import("export/presets.zig").ExportPresets;
const lcp = @import("tools/lens/lcp.zig");
const correction = @import("tools/lens/correction.zig");
const library = @import("tools/lens/library.zig");
const panels = @import("panels.zig");
const lens_default = @import("tools/lens/default.zig");
const bypass = @import("bypass.zig");
const masks = @import("tools/masks/masks.zig");
const hues = @import("tools/masks/hues.zig");
const heal = @import("tools/heal/heal.zig");
const patching = @import("tools/heal/patch.zig");
const dust = @import("tools/heal/dust.zig");
const residue = @import("tools/heal/residue.zig");
const stains = @import("tools/heal/stains.zig");
const fog = @import("tools/masks/fog.zig");
const Found = @import("tools/masks/found.zig").Found;
const Progress = @import("progress.zig").Progress;
const perspective = @import("tools/frame/perspective.zig");
const settings = @import("settings.zig");
const Format = @import("tools/lens/original.zig").Format;
const metadata = @import("metadata.zig");
const inspect = @import("raw/inspect.zig");
const cameras = @import("cameras.zig");
const Metadata = metadata.Metadata;
const Recent = @import("recent.zig").Recent;
const flat = @import("tools/flat/flat.zig");
const tips = @import("tips.zig");
const Vignette = @import("tools/vignette.zig").Vignette;
const strip_mod = @import("strip.zig");
const Strip = strip_mod.Strip;
const parallel = @import("parallel.zig");
const keys = @import("keys.zig");
const cap = keys.cap;
const FlatJob = @import("tools/flat/flat_file.zig").Job;
const natural = @import("natural.zig");
const Section = settings.Section;
const browser = @import("browser/browser.zig");
const printing = @import("print/print.zig");
const sheet = @import("print/sheet.zig");
const thumbnail = @import("browser/thumbnail.zig");
const toning = @import("tools/toning.zig");
const color_panel = @import("color_panel.zig");
const dials = @import("dials.zig");
const proof = @import("proof.zig");
const fwg = @import("fwg.zig");
const color_scopes = @import("color_scopes.zig");
const hdr = @import("hdr.zig");
const sidecar = @import("sidecar.zig");
const batch = @import("export/batch.zig");
const naming = @import("export/naming.zig");
const Batch = batch.Batch;
const clipboard = @import("edits/clipboard.zig");
const modes = @import("modes.zig");
const camera_profile = @import("camera_profile.zig");
const chart = @import("tools/chart.zig");
const color = @import("color.zig");
const kelvins = @import("white.zig");
const Paste = @import("edits/paste.zig").Paste;
const development = @import("roll/development.zig");
const preferences = @import("preferences.zig");
const Change = @import("document.zig").Change;
const Presets = @import("edits/presets.zig").Presets;
const Start = @import("edits/start.zig").Start;

const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const inset = ui_mod.inset;
const grey = ui_mod.grey;
const alpha = ui_mod.alpha;
const Rect = geo.Rect;
const Vec = geo.Vec;

const toolbar_h = 40;
/// Above the grid.
const search_h = 35;
const status_h = 26;
const inspector_w = 312;
/// Milliseconds after which letting go of an eye undoes the press.
const long_press = 300;

/// Every picture in the folder, one picture to look at, or one to work on. The
/// last two are the same view with and without the controls.
pub const Page = enum { grid, loupe, edit, print };

/// What the metadata window is for, if not for the open picture.
const InfoFor = struct {
    paths: [][:0]u8,
    was: metadata.Common,
    /// Where they differ, and nothing has been filled in yet.
    mixed: std.EnumSet(metadata.Field),
    /// What will be changed. The rest stays as each picture has it.
    filled: std.EnumSet(metadata.Field) = .empty,

    fn hint(s: *const InfoFor, arena: std.mem.Allocator, f: metadata.Field) ![:0]const u8 {
        const mixed = s.mixed.contains(f);
        if (f == .frame and s.paths.len > 1) return if (mixed) "Several values. 1+ or 36- counts" else "1+ counts up, 36- counts down";
        if (mixed) return "Several values";
        const usual = f.info().hint;
        return if (usual.len == 0) "" else std.fmt.allocPrintSentinel(arena, "e.g. {s}", .{usual}, 0);
    }
};

/// What is waiting for an answer.
const Pending = struct {
    paths: [][:0]u8 = &.{},
    whole: bool = false,
    /// Instead of files: something by its name, or a version by its number.
    other: union(enum) { none, preset: masks.Name, default, version: u32 } = .none,
};

const Tool = enum { view, crop, pick_base, pick_white, pick_wb, chart, mask, pick_tone, pick_color, heal, guide, strip, area, people };
/// Drawn over the picture to read its tones by. The numbers are the shader's.
const Marks = enum(u8) { none = 0, clipping = 1, zones = 2 };

const MaskKind = std.meta.Tag(masks.Shape);
comptime {
    std.debug.assert(masks.max == c.FC_MASKS);
}

fn hasHandles(s: masks.Shape) bool {
    return s == .linear or s == .radial;
}

/// What dragging in the picture does to the selected mask.
const MaskMode = enum { shape, paint, erase };

/// What an eye button hides.
const Eye = union(enum) { section: Section, mask: usize, mask_tool: struct { mask: usize, tool: masks.Tool }, look: smart.Look };

const MaskHandle = enum { none, whole, from, to, axis, second, turn };

/// The brush belongs to the user, not to a picture.
const Brush = struct {
    /// Radius in source pixels, as a power of two.
    size: f32 = 8,
    feather: f32 = 0.6,
    opacity: f32 = 1,

    fn radius(b: Brush) f32 {
        return @exp2(b.size);
    }
};

/// What the tone curves on the GPU were made from.
const ShownTone = struct { tone: tone.Params, detail: detail.Detail, presence: detail.Presence, vignette: Vignette, count: usize = 0, grades: [masks.max]masks.Grade = @splat(.{}) };

const heal_usual = 4.6;
const heal_min = 1.6;
const heal_max = 9.25;
/// Wider, as it is hard to see where exactly a drying mark runs.
const drying_usual = 5.8;
const spill_usual = 6.6;
const edge_usual = 6;
/// Wider too, as it is for things rather than specks.
const ai_usual = 6.6;
const dust_usual = 75;

/// Marks to go through before they are repaired, from dust or from drying.
const Dust = struct {
    arena: std.heap.ArenaAllocator,
    specks: []dust.Speck,
    /// Those to leave alone.
    left: []bool,
    /// The scan they were found in.
    scan: document.Rendered,
};

/// Their repair, which goes on between redraws.
const Mend = struct {
    job: document.Mending,
    spots: std.ArrayList(heal.Spot),
    /// Holds the strokes.
    found: Dust,
    film: bool,
};

/// How many milliseconds of repairs to make before drawing the progress. More
/// would look stuck, and drawing takes time from the repairs.
const repair_slice = 100;

/// Finding the noise of the open picture, in the background. It reads the RAW, so the
/// document has to stay until it is over.
const Denoising = struct {
    /// Null if it was waited for.
    thread: ?std.Thread = null,
    source: *const mono.Source,
    want: noise.Use,
    progress: Progress = .{},
    found: anyerror!?noise.Found = null,
    done: std.atomic.Value(bool) = .init(false),

    fn run(j: *Denoising, gpa: std.mem.Allocator) void {
        j.found = denoiser.find(gpa, j.source, j.want, &j.progress);
        j.done.store(true, .release);
        c.fc_wake();
    }
};

/// Finding something for the Smart looks, in the background, in copies.
const LookSearch = struct {
    /// Null if it was waited for.
    thread: ?std.Thread = null,
    target: smart.Target,
    ask: *finder.Ask,
    answer: finder.Answer = .failed,
    done: std.atomic.Value(bool) = .init(false),

    fn run(s: *LookSearch, gpa: std.mem.Allocator) void {
        s.answer = finder.find(gpa, s.ask, s.target);
        s.done.store(true, .release);
        c.fc_wake();
    }
};

/// A search for them that goes on in the background, in a copy of the scan.
const Finding = struct {
    /// Null if it was waited for.
    thread: ?std.Thread = null,
    kind: heal.Spot.Kind,
    along: dust.Along,
    pixels: []f16,
    w: usize,
    arena: std.heap.ArenaAllocator,
    scan: document.Rendered,
    progress: Progress = .{},
    specks: ?[]dust.Speck = null,
    done: std.atomic.Value(bool) = .init(false),

    fn run(f: *Finding, gpa: std.mem.Allocator) void {
        const arena = f.arena.allocator();
        f.specks = switch (f.kind) {
            .drying => residue.find(gpa, arena, f.pixels, f.w, &f.progress),
            .spill, .edge => stains.find(gpa, arena, f.pixels, f.w, &f.progress),
            else => dust.find(gpa, arena, f.pixels, f.w, f.along, &f.progress),
        } catch null;
        f.done.store(true, .release);
        c.fc_wake();
    }
};

/// A search for fog and bands in the background, in a copy of the small picture.
const FogSearch = struct {
    thread: ?std.Thread = null,
    proxy: mono.Proxy,
    of: Of,
    /// Null without enough memory.
    faults: ?[]const fog.Fault = null,
    progress: Progress = .{},
    done: std.atomic.Value(bool) = .init(false),

    /// What the result depends on, but for repairs.
    const Of = struct { scan: document.Rendered, view: geo.View, base: f32, range: f32 };

    fn run(f: *FogSearch, gpa: std.mem.Allocator) void {
        f.faults = fog.find(gpa, &f.proxy, f.of.view, f.of.base, f.of.range, &f.progress) catch null;
        f.done.store(true, .release);
        c.fc_wake();
    }
};

const Handle = packed struct(u4) { left: bool = false, right: bool = false, top: bool = false, bottom: bool = false };

/// Ratios are long side / short side; the crop's own orientation decides which
/// way round they go.
const aspects = geo.aspects;

/// The last profile read in full, or the fact that it could not be.
const OpenProfile = struct { path: correction.Text(1024), profile: ?lcp.Profile };

/// One export in flight. Holds its own copy of the edit.
const Export = struct {
    thread: std.Thread,
    path: []u8,
    edit: Edit,
    options: exporter.Options,
    size: usize = 0,
    failed: ?anyerror = null,
    done: std.atomic.Value(bool) = .init(false),
};

/// An export of the open picture that waits to hear what to do about a file
/// that is there already.
const Asked = struct {
    folder: []u8,
    options: exporter.Options,
    path: []u8,
};

/// What scripts answer to that question.
pub const ScriptedAnswer = struct { existing: ?naming.Existing, all: bool };

pub const App = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    ui: Ui,
    size: Vec = .{ .x = 1440, .y = 900 },
    scale: f32 = 2,

    doc: ?*Document = null,
    curves: masks.Curves = .{},
    raster: masks.Raster,
    layers: detail.Layers,
    /// Which of those the GPU has.
    shown_layers: [c.FC_LAYERS]bool = @splat(false),
    /// Which mottle the GPU holds, and how much of it the GPU adds to the light
    /// it has: only while the amount is being changed.
    shown_flecks: ?u32 = null,
    ahead: f32 = 0,
    /// The pixels changed since they were made.
    layers_stale: bool = true,
    /// The same for a picture in color, and the scan they were made from.
    color_layers: detail.InColors,
    color_layers_of: ?u32 = null,
    /// The scan without grain that HDR of color negatives goes by, and `stamp` of the
    /// scan it was made from, also if that failed.
    calm: calming.Calm = .{},
    calm_of: ?u32 = null,
    calm_negative: bool = false,
    /// The radii that the GPU has made its layers of single pixels for, in monochrome too.
    made_radii: [c.FC_LAYERS]f32 = @splat(0),
    /// Whether what masks limited to some tones go by is out of date.
    guide_stale: bool = true,
    /// What the colors that masks go by were read from.
    hues_of: ?color.Origin = null,
    /// Where picking a color began on the screen, while dragging over more.
    color_from: ?Vec = null,
    scopes: analysis.Scopes = .{},
    /// The scopes of pictures in color, and what they look like. Only there once needed.
    scopes_shown: color_scopes.Shown = .{},
    traces: ?*color_scopes.Traces = null,
    traces_stale: bool = true,
    /// What the scopes measure instead of the whole crop: a box in the frame that
    /// `in` had when it was drawn. Only for looking, so it isn't part of the edit.
    measured: ?struct { box: Rect, in: geo.Geometry } = null,
    shown_area: ?Rect = null,
    /// Whether the settings of the scopes are open, and the row of buttons they hang from.
    scope_menu: bool = false,
    scope_row: Rect = .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 },
    /// Where the drag of it began in the frame, and the box then if that is moved.
    area_drag: ?struct { from: Vec, box: ?Rect, moved: bool = false } = null,
    // What the GPU currently holds, to know what needs refreshing.
    shown_source: ?Rendered = null,
    /// What the picture on the GPU was made for, if it is one in color.
    shown_colors: ?color.Scan = null,
    /// How the GPU finishes it.
    shown_finish: ?ShownFinish = null,
    shown_presence: ?detail.Presence = null,
    /// For pictures in color. Chosen in the Settings window.
    screen_colors: fwg.Gamut = .srgb,
    /// What the scopes measure in, and clipping is marked in: `preferences.measuredColors`.
    measured_colors: fwg.Gamut = .srgb,
    /// What the color under the pointer is given in: `preferences.exportColors`.
    export_colors: fwg.Gamut = .srgb,
    /// Whether the grade of a picture in color takes anything above white, for HDR.
    goes_above: bool = false,
    /// The table of the process that the GPU has, which may be none.
    shown_look: ?usize = null,
    /// The light set last with Temp and Tint, and what became of it.
    dialled: ?struct { gains: [2]f32, camera: kelvins.Camera, light: kelvins.Light } = null,
    /// The mode the picture is being switched to, which takes several redraws,
    /// so that the progress is seen.
    switching: ?struct { to: document.Medium, prepared: ?bool = null } = null,
    shown_tone: ?ShownTone = null,
    /// The picture left of the split, as far as it isn't the edited one.
    shown_before: ?Rendered = null,
    before_curve: masks.Curves = .{},
    before_tone: ?tone.Params = null,
    /// The same in color: how it is finished, and the scan without repairs.
    shown_before_finish: ?BeforeFinish = null,
    shown_before_scan: ?color.Scan = null,
    shown_toning: ?toning.Toning = null,
    shown_view: ?geo.View = null,
    /// What `proof_table` was made from. There is no table if that failed.
    shown_proof: ?proof.Key = null,
    proof_table: ?proof.Table = null,
    /// The same for pictures in color, made from `shown_color_proof`.
    color_proof: ?*proof.InColors = null,
    shown_color_proof: ?proof.Choice = null,

    tool: Tool = .view,
    aspect: usize = 0,
    /// The crop that `aspect` was chosen for.
    aspect_of: ?Rect = null,
    /// The selected mask, if there are that many.
    mask: ?usize = null,
    mask_mode: MaskMode = .shape,
    /// A new mask of this kind appears where the next drag begins.
    placing: ?MaskKind = null,
    mask_handle: MaskHandle = .none,
    /// The mask when the drag began.
    mask_start: masks.Mask = .{},
    mask_created: bool = false,
    mask_red: bool = false,
    /// Where the paper grade sliders are while dragging, as the grade
    /// itself goes in halves: of the picture and of a mask.
    grade_drag: [2]f32 = @splat(tone.Printing.neutral),
    /// The mask whose name is being typed.
    renaming: ?usize = null,
    /// Whether its text field was drawn this time.
    renaming_shown: bool = false,
    /// The search is being typed.
    typing_search: bool = false,
    /// From the pointer to the line while it is dragged.
    split_offset: f32 = 0,
    /// Bring this section into view.
    reveal_section: ?Section = null,
    brush: Brush = .{},
    /// Radius of the healing brush in source pixels, as a power of two.
    heal_size: f32 = heal_usual,
    /// Whether it fills with AI instead of copying, for `.film` in digital color; see `healsWithAi`.
    heal_ai: bool = false,
    ai_size: f32 = ai_usual,
    /// What the brush repairs. Those for drying marks, spills and edges have sizes of
    /// their own, and patches need none.
    healing: heal.Spot.Kind = .film,
    drying_size: f32 = drying_usual,
    spill_size: f32 = spill_usual,
    edge_size: f32 = edge_usual,
    /// The selected repair, if there are that many.
    healed: ?usize = null,
    /// Outline every repair while healing.
    heal_outlines: bool = true,
    heal_drag: enum { none, paint, disc, side, source } = .none,
    /// The first side of a rectangle, in the scan, while its width is still to come.
    heal_side: ?[2]Vec = null,
    heal_start: [2]i32 = .{ 0, 0 },
    /// Sources the selected repair has had.
    heal_tried: [32][2]i32 = undefined,
    heal_tries: usize = 0,
    finding: ?*Finding = null,
    fogging: ?*FogSearch = null,
    denoising: ?*Denoising = null,
    look_search: ?*LookSearch = null,
    /// What came of it in the open picture.
    seen_parts: std.EnumArray(smart.Target, ?finder.Answer) = .initFill(null),
    /// The selected one of the Smart looks, and those that are hidden.
    look: ?smart.Look = null,
    hidden_looks: smart.Set = .empty,
    /// A look was added, and what it is for is to be shown when it is found.
    flash_look: bool = false,
    /// Show in red what was found, all the time or for a moment.
    look_red: bool = false,
    look_red_until: i64 = 0,
    /// The models that were offered already.
    asked_models: std.bit_set.Integer(c.FC_MODELS) = .empty,
    /// What was found and is not repaired yet.
    dust: ?Dust = null,
    mend: ?Mend = null,
    /// Whether long repairs let the app go on and show progress. Script runs need the
    /// picture to be finished after each step.
    gradual: bool = false,
    /// How much of the repairs is made, while they are being made again.
    remade: ?f32 = null,
    dust_sense: f32 = dust_usual,
    drying_sense: f32 = dust_usual,
    spill_sense: f32 = dust_usual,
    /// The point of the curve being dragged.
    curve_point: ?usize = null,
    /// The curve being shown: for all channels, or in color for red, green or blue.
    curve_channel: usize = 0,
    /// The color slice being shown.
    slice: slices.Name = .red,
    /// That of a mask.
    mask_slice: slices.Name = .red,
    /// Lines that should be upright or level.
    guides: [perspective.most_guides]perspective.Guide = undefined,
    guide_count: usize = 0,
    /// The one being drawn, or an end of one being moved.
    guide_drag: ?struct { line: usize, second: bool } = null,
    /// Where the color chart is in the source, and what of that is being dragged: a
    /// corner, or all of it from where the pointer was.
    chart_at: ?chart.Quad = null,
    chart_drag: ?union(enum) { corner: usize, all: Vec, new: Vec } = null,
    /// The test strip, kept while the app runs.
    strip: Strip = .{},
    /// Where the pointer went down on the picture with the test strip, and
    /// whether it has moved far enough since to lay the strip anew.
    strip_press: ?Vec = null,
    strip_laying: bool = false,
    strip_text: [strip_mod.max][16]u8 = undefined,
    /// Tone tables for each band of a strip of paper grades, as many as
    /// `curves` has, and the grades that those on the GPU are for, if any.
    strip_tables: []tone.Lut = &.{},
    shown_grades: ?strip_mod.Grades = null,
    /// The geometry before its perspective was corrected, and what came of it.
    /// Trying other corrections starts from there as long as nothing else was
    /// changed, or the crop would shrink each time.
    tilt_from: geo.Geometry = .{},
    tilt_made: geo.Geometry = .{},
    /// Lines to compare with, while a slider is held.
    show_grid: bool = false,
    /// Points of the stroke being painted, while it is.
    stroke: std.ArrayList([2]i32) = .empty,
    /// How hard the pen was pressed at each of them, or none with a mouse.
    stroke_levels: std.ArrayList(u8) = .empty,
    painting: bool = false,
    stroke_erases: bool = false,
    /// The pen that the last event came from, if it was one.
    pen: ?struct { level: u8, eraser: bool } = null,
    compare: bool = false,
    /// Show before and after side by side,
    split: bool = false,
    /// divided here, as a fraction of the viewer.
    split_at: f32 = 0.5,
    /// Show the picture as in print, and on what.
    proofing: bool = false,
    /// Mark what is clipped, or show the zones, only for looking.
    marks: Marks = .none,
    /// The zone under the pointer this frame, for `marks`.
    pointer_zone: ?f32 = null,
    proof: proof.Choice = .{},
    /// Another paper was chosen than the one the version was made for.
    other_paper: bool = false,
    /// Profiles that were chosen from files, the latest first.
    papers: std.ArrayList([:0]u8) = .empty,
    space: bool = false,
    inspector_scroll: f32 = 0,
    panels: panels.Layout = .{},
    /// The section whose heading is held, and whether it is being moved yet.
    held_section: ?Section = null,
    moving_section: bool = false,
    /// Tools left out of the picture on the edit page until their eye is
    /// clicked again or another picture is opened.
    hidden: bypass.Set = .empty,
    /// Show the picture as on the left of *Compare*, with BYPASS on the color panel.
    bypassed: bool = false,
    /// The same for single masks.
    hidden_masks: bypass.MaskSet = .empty,
    hidden_mask_tools: bypass.ToolSets = .initFill(.empty),
    /// The mask pressed in the list, and whether it is being moved there.
    held_mask: ?struct { i: usize, from: f32, open: bool, moving: bool = false } = null,
    /// The eye being pressed.
    held_eye: ?struct { of: Eye, was_hidden: bool, since: i64 } = null,
    /// When the last event happened. It may have waited for a picture to be drawn.
    event_at: i64 = 0,
    /// The tooltip: where the pointer is, since when, and whether a click there
    /// or the like has sent it away.
    tip: struct { at: ?Rect = null, since: i64 = 0, shown: bool = false, gone: bool = false, hidden_at: i64 = 0 } = .{},
    /// The overview of keys, over everything else.
    show_keys: bool = false,
    keys: keys.Overview = .{},
    /// The edit as of the last redraw, to notice which tool is used.
    seen_edit: ?Edit = null,

    fit: bool = true,
    /// Screen pixels per image pixel, and the frame position in the middle.
    zoom: f32 = 1,
    center: Vec = .{ .x = 0, .y = 0 },

    drag_handle: Handle = .{},
    drag_rect: Rect = .centered(0, 0),
    /// The frame when dragging Punch in began.
    punch_from: geo.Geometry = .{},
    drag_mouse: Vec = .{ .x = 0, .y = 0 },
    drag_angle: f32 = 0,
    /// The next drag with the crop tool draws a line to straighten by.
    leveling: bool = false,
    /// Cmd does the same for as long as it is held.
    cmd_held: bool = false,
    /// Where that line begins, in the frame.
    level_from: ?Vec = null,
    /// It was given up with the button still down.
    drag_cancelled: bool = false,

    loader: ?std.Thread = null,
    loaded: std.atomic.Value(bool) = .init(false),
    load_result: ?*Document = null,
    load_path: ?[]u8 = null,
    opening: document.Opening = .{},
    /// Whether the file is still in the cloud, and how much of the download was told.
    from_cloud: bool = false,
    downloaded: ?f32 = null,
    next_path: ?[]u8 = null,
    message: [256]u8 = @splat(0), // why the last open failed
    exporting: ?*Export = null,
    asked: ?Asked = null,
    scripted_answer: ?ScriptedAnswer = null,
    notice: [256]u8 = @splat(0), // status line, until the next action
    /// Buttons of the color panel that are held, and what is being turned there.
    panel_held: u64 = 0,
    panel_turn: ?PanelTurn = null,
    panel_wheels: [3]color_panel.Wheel = @splat(.{}),
    /// How fast the panel moves what is not part of the edit.
    panel_glide: color_panel.Pace = .{},
    /// The rings are for film base, range and exposure, with OFFSET.
    offset: bool = false,
    /// Where the pointer is that CURSOR puts on the picture. The mouse moves
    /// the same one.
    pointer: ?Vec = null,
    /// SELECT is held, which is the mouse button.
    selecting: bool = false,
    /// For telling a double click.
    selected: struct { at: Vec, time: i64 } = .{ .at = .{ .x = 0, .y = 0 }, .time = -10_000 },
    /// While WIPE STILL is held.
    wipe: ?struct { was: bool, moved: bool = false } = null,

    browser: browser.Browser,
    page: Page = .edit,
    batch: ?*Batch = null,
    /// The dialog for choosing settings, while that is open.
    form: ?clipboard.Form = null,
    presets: Presets,
    export_presets: ExportPresets,
    copied: ?*clipboard.Clip = null,
    /// What the dialog starts with: the last choice.
    copy_parts: settings.Set = settings.usual,
    pasting: ?*Paste = null,
    /// The last paste onto pictures in the grid, to undo it.
    pasted: ?*Paste = null,
    /// Files to move to the Trash once that is confirmed.
    pending: Pending = .{},
    /// What the export dialog for several was opened for.
    to_export: [][:0]u8 = &.{},
    /// Whether it was opened for the open picture alone.
    export_open: bool = false,
    /// Why a preset could not be saved, for the export dialog to show.
    preset_problem: [320]u8 = @splat(0),
    /// The picture in the pane on the left that a command is for, while it is
    /// carried out, if that isn't the open one. Always "" in the grid.
    aim: []const u8 = "",
    /// Where scripts put what would go to the Trash.
    trash_folder: []const u8 = "",
    /// Only the picture, in full screen, over the rest of the program.
    solo: bool = false,
    /// The picture also has a screen of its own, beside the program.
    second: bool = false,
    /// How the picture lies in the window that is not being dealt with now:
    /// the one on the other screen, or the program's own if `bare`.
    other: Surface = .{},
    /// Dealing with the window on the other screen, which has only the picture.
    bare: bool = false,
    /// Which window the pointer was last in. `ui.mouse` and `pointer` are in its points.
    mouse_bare: bool = false,
    /// The window on the other screen has the keyboard.
    keys_bare: bool = false,
    /// Drawing the window that the pointer isn't in. It is shown at the same
    /// spot of the picture there, but can't do anything.
    passive: bool = false,
    /// The open document's own thumbnail, and whether it must be drawn again.
    thumb: thumbnail.Thumb = undefined,
    thumb_stale: bool = true,

    library: ?*library.Library = null,
    /// The profile for the lens named in the open RAW.
    lens_match: ?*const library.Item = null,
    lens_profile: [2]?OpenProfile = @splat(null), // by Which
    /// Folders to look for lens profiles in besides the usual ones, one per line.
    lens_folders: []u8 = &.{},
    /// What pictures without saved edits start with.
    start: Start,
    scanner: ?std.Thread = null,
    scanned: std.atomic.Value(bool) = .init(false),
    scan_result: ?*library.Library = null,
    recent: Recent,
    /// A picture of the light being measured.
    measuring: ?*FlatJob = null,
    /// Those used before, the latest first.
    flats: std.ArrayList([:0]u8) = .empty,
    /// What the metadata window says while it is open. Until then the picture
    /// stays the open one, and only looking at it is possible.
    info: ?Metadata = null,
    /// The pictures it is for, if not the open one.
    info_for: ?InfoFor = null,
    /// The file whose own metadata is being read, and the one that is shown.
    reading: ?*inspect.Reading = null,
    inspected: ?*inspect.Reading = null,
    /// To be read after that.
    inspect_next: ?[]u8 = null,
    /// The picture that was the current one when last looked, as a hash of its path.
    inspect_key: u64 = 0,
    /// The one the window is for, likewise.
    inspect_shown: u64 = 0,
    /// Whether to show where the film and its lens are.
    show_axis: bool = false,
    /// The same for automated checks.
    keep_axis: bool = false,
    /// The contact sheet of the Print page.
    print: printing.Print,
    /// Of what the grid would put on it, to tell when to gather it again.
    sheet_key: u64 = 0,
    /// While a slider is dragged, the number of columns before rounding.
    sheet_columns: f32 = 0,
    /// Scrolled towards the next page, but not far enough yet.
    print_scroll: f32 = 0,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) App {
        return .{ .gpa = gpa, .io = io, .raster = .init(gpa, 1, 1, masks.Raster.detail), .layers = .{ .gpa = gpa }, .color_layers = .init(gpa), .ui = .{ .gpa = gpa }, .browser = .{ .gpa = gpa, .io = io, .library = .{ .gpa = gpa, .io = io } }, .presets = .{ .gpa = gpa, .io = io }, .export_presets = .init(gpa, io), .start = .init(gpa, io), .recent = .{ .gpa = gpa }, .print = .{ .gpa = gpa, .io = io } };
    }

    /// Once it is where it stays.
    pub fn begin(a: *App) void {
        a.browser.first = &a.start;
    }

    /// Read the presets in `folder`.
    pub fn setPresetFolder(a: *App, folder: []const u8) void {
        a.presets.folder = folder;
        a.presets.load();
        a.export_presets.folder = folder;
        a.export_presets.load();
        a.export_presets.show();
        a.changeDefault(a.presets.loadDefault());
    }

    // ---- loading ---------------------------------------------------------

    /// Open a file from outside the app, or browse a folder.
    pub fn openNew(a: *App, path: []const u8) void {
        if (a.info != null) return c.fc_attend_fields();
        if (std.Io.Dir.cwd().openDir(a.io, path, .{})) |opened| {
            var dir = opened;
            dir.close(a.io);
            return a.browse(path);
        } else |_| {}
        if (a.page == .grid) a.setPage(.edit);
        a.open(path);
    }

    pub fn open(a: *App, path: []const u8) void {
        a.endPanelTurn();
        const copy = a.gpa.dupe(u8, path) catch return;
        a.browser.select(copy);
        if (a.loader != null) { // finish the current one, then take the latest
            if (a.next_path) |p| a.gpa.free(p);
            a.next_path = copy;
            return;
        }
        a.load_path = copy;
        a.message[0] = 0;
        a.loaded.store(false, .release);
        a.opening = .{};
        a.downloaded = null;
        a.from_cloud = false;
        var modified: i64 = 0;
        var size: u64 = 0;
        var full: [4096]u8 = undefined;
        if (std.fmt.bufPrintSentinel(&full, "{s}", .{copy}, 0)) |p| {
            if (!c.fc_file_info(p.ptr, &modified, &size, &a.from_cloud)) a.from_cloud = false;
            c.fc_follow_download(if (a.from_cloud) p.ptr else null);
        } else |_| {}
        a.loader = std.Thread.spawn(.{}, load, .{a}) catch {
            a.gpa.free(copy);
            a.load_path = null;
            return;
        };
    }

    /// How far the file has got that is being opened.
    fn openingNow(a: *App) ?browser.Browser.Opening {
        if (a.loader == null) return null;
        c.fc_request_redraw_in(0.04);
        const phase = @as(f32, @floatFromInt(@mod(a.milliseconds(), 1200))) / 1200;
        // The one that was clicked comes after it.
        if (a.next_path != null) return .{ .text = "Opening…", .share = null, .phase = phase };
        const share = a.opening.share();
        // Downloading takes much longer than the rest.
        const most = 0.9;
        if (share) |s| return .{ .text = "Opening…", .share = if (a.downloaded != null) most + (1 - most) * s else s, .phase = phase };
        const told = c.fc_download_share();
        if (told >= 0) a.downloaded = @max(a.downloaded orelse 0, told);
        return .{ .text = if (a.from_cloud) "Downloading…" else "Opening…", .share = if (a.downloaded) |s| most * s else null, .phase = phase };
    }

    fn load(a: *App) void {
        a.load_result = Document.openShown(a.gpa, a.io, a.load_path.?, &a.start, &a.message, &a.opening) catch |e| blk: {
            if (a.message[0] == 0) _ = std.fmt.bufPrint(&a.message, "{s}\x00", .{@errorName(e)}) catch {};
            break :blk null;
        };
        a.loaded.store(true, .release);
        c.fc_wake();
    }

    /// Adopt finished background work. Called on the main thread.
    pub fn poll(a: *App) void {
        a.browser.poll();
        if (a.batch) |b| {
            if (b.asking.swap(false, .acquire)) a.askExisting(std.mem.sliceTo(&b.asked, 0), b.asked_more);
            if (b.done.load(.acquire)) a.finishBatch();
        }
        defer a.advancePaste();
        defer a.syncRating();
        if (a.scanner != null and a.scanned.load(.acquire)) a.finishScan();
        if (a.exporting) |e| if (e.done.load(.acquire)) a.finishExport();
        if (a.measuring) |j| if (j.done.load(.acquire)) a.finishFlat(j);
        if (a.finding) |f| if (f.done.load(.acquire)) a.finishFinding(f);
        if (a.reading) |r| if (r.done.load(.acquire)) a.finishReading(r);
        a.pollFog();
        a.pollNoise();
        a.pollParts();
        a.pollPrint();
        // An export reads from the open document, so let it finish first.
        if (a.exporting != null or a.asked != null) return;
        const thread = a.loader orelse return;
        if (!a.loaded.load(.acquire)) return;
        thread.join();
        a.loader = null;
        c.fc_follow_download(null);
        if (a.load_result) |doc| {
            a.notice[0] = 0;
            if (doc.foreign_sidecar) a.notify("The saved edits could not be read, so this starts fresh. The old file will be kept as .bak", .{}) else if (doc.source.info.incomplete) a.notify("This file is incomplete: part of the picture is missing. The rest can be edited as usual", .{});
            a.finishMend();
            a.save();
            a.storeThumb();
            a.stopNoise();
            a.forgetParts();
            if (a.doc) |old| old.close();
            a.doc = doc;
            a.inspect_key = 0; // it may have been downloaded for this
            a.switching = null;
            a.other_paper = false;
            _ = doc.restart(&a.start); // if the default changed meanwhile
            a.showAll();
            a.forgetMasks();
            a.raster = .init(a.gpa, doc.source.info.width, doc.source.info.height, masks.Raster.detail);
            a.thumb_stale = true;
            a.browser.setLive(doc.path);
            a.matchLens();
            a.load_result = null;
            a.shown_source = null;
            a.shown_flecks = null;
            a.shown_tone = null;
            a.shown_before = null;
            a.forgetBeforeColors();
            a.shown_view = null;
            a.forgetArea();
            a.tool = .view;
            a.fitBoth();
            c.fc_set_title(std.fs.path.basename(doc.path).ptr, doc.path.ptr);
        }
        if (a.load_path) |p| a.gpa.free(p);
        a.load_path = null;
        if (a.next_path) |p| {
            a.next_path = null;
            a.open(p);
            a.gpa.free(p);
        }
    }

    /// The file has the last word on ratings; the document only keeps its own
    /// to write it back along with the edits.
    fn syncRating(a: *App) void {
        const d = a.doc orelse return;
        const l = a.browser.listing orelse return;
        if (l.at(d.path)) |i| if (!d.foreign_sidecar and a.browser.scanner == null) {
            d.rating = l.items[i].rating;
            d.rejected = l.items[i].rejected;
        };
    }

    fn notify(a: *App, comptime fmt: []const u8, args: anytype) void {
        @memset(&a.notice, 0);
        _ = std.fmt.bufPrint(a.notice[0 .. a.notice.len - 1], fmt, args) catch {};
    }

    // ---- lens profiles -----------------------------------------------------------

    /// Index the installed profiles plus those in `folders`, one per line, in the
    /// background.
    pub fn setLensFolders(a: *App, folders: []const u8) void {
        if (!std.mem.eql(u8, folders, a.lens_folders)) {
            const copy = a.gpa.dupe(u8, folders) catch return;
            // A running scan is still reading the old one.
            a.waitForScan();
            a.gpa.free(a.lens_folders);
            a.lens_folders = copy;
        }
        if (a.scanner != null) return;
        a.scanned.store(false, .release);
        a.start.lenses.begin();
        a.scanner = std.Thread.spawn(.{}, scan, .{a}) catch return a.start.lenses.finish(null);
    }

    fn scan(a: *App) void {
        const home = if (std.c.getenv("HOME")) |h| std.mem.span(h) else "";
        a.scan_result = library.Library.scan(a.gpa, a.io, home, a.lens_folders) catch null;
        a.start.lenses.finish(a.scan_result);
        a.scanned.store(true, .release);
        c.fc_wake();
    }

    fn finishScan(a: *App) void {
        a.waitForScan();
        if (a.library) |l| if (l.missing) |folder| a.notify("The lens profile folder {s} can’t be opened", .{folder});
    }

    fn waitForScan(a: *App) void {
        const thread = a.scanner orelse return;
        thread.join();
        a.scanner = null;
        if (a.scan_result) |new| {
            if (a.library) |old| old.destroy();
            a.library = new;
            a.scan_result = null;
            // Files may have changed too, so read the one in use again.
            a.forgetProfile();
            var arena: std.heap.ArenaAllocator = .init(a.gpa);
            defer arena.deinit();
            a.suggest(arena.allocator(), .lens) catch {};
        }
        a.matchLens();
    }

    fn matchLens(a: *App) void {
        a.lens_match = null;
        const l = a.library orelse return;
        const d = a.doc orelse return;
        a.lens_match = l.match(std.mem.sliceTo(&d.source.info.make, 0), std.mem.sliceTo(&d.source.info.lens, 0));
    }

    fn forgetProfile(a: *App) void {
        for (&a.lens_profile) |*slot| dropProfile(slot);
    }

    fn dropProfile(slot: *?OpenProfile) void {
        if (slot.*) |*o| if (o.profile) |*p| p.deinit();
        slot.* = null;
    }

    /// The lens that made the scan, or the one that exposed the film.
    const Which = enum { scan, original };

    /// The contents of a profile, or null if it cannot be read.
    fn profileAt(a: *App, which: Which, path: []const u8) ?*const lcp.Profile {
        const text = correction.Text(1024).from(path) orelse return null;
        const slot = &a.lens_profile[@backingInt(which)];
        if (slot.* == null or !std.mem.eql(u8, slot.*.?.path.slice(), path)) {
            dropProfile(slot);
            slot.* = .{ .path = text, .profile = blk: {
                const bytes = std.Io.Dir.cwd().readFileAlloc(a.io, path, a.gpa, .limited(64 << 20)) catch break :blk null;
                defer a.gpa.free(bytes);
                break :blk lcp.Profile.parse(a.gpa, bytes) catch null;
            } };
        }
        return if (slot.*.?.profile) |*p| p else null;
    }

    fn useProfile(a: *App, path: []const u8) void {
        const d = a.doc orelse return;
        const p = a.profileAt(.scan, path) orelse return a.notify("{s} can’t be used as a lens profile", .{std.fs.path.basename(path)});
        const new = lens_default.settings(p, path, &d.source.info, d.edit.medium) orelse return;
        const s = &d.edit.lens;
        s.enabled = true;
        s.path = new.path;
        s.name = new.name;
        s.distance = new.distance;
        s.coefficients = new.coefficients;
    }

    /// Use a profile for the lens that exposed the film, or none.
    fn useOriginalProfile(a: *App, path: []const u8) void {
        const d = a.doc orelse return;
        const o = &d.edit.original;
        o.enabled = true;
        o.path = .{};
        o.name = .{};
        o.coefficients = .{};
        if (path.len > 0) {
            const p = a.profileAt(.original, path) orelse return a.notify("{s} can’t be used as a lens profile", .{std.fs.path.basename(path)});
            o.path = correction.Text(1024).from(path) orelse return;
            o.name = correction.Text(160).from(if (p.header.name.len > 0) p.header.name else std.fs.path.stem(path)) orelse .{};
            // Most of the world is far away.
            const farthest = p.distances()[1];
            o.distance = if (std.math.isInf(farthest)) 0 else farthest;
        }
        d.settleOriginal(a.io, &d.edit, false);
    }

    /// The profile for the lens in the metadata, if that came from the list.
    fn originalMatch(a: *const App, d: *const Document) ?*const library.Item {
        const name = d.edit.info.lens.slice();
        const l = a.library orelse return null;
        if (name.len == 0) return null;
        for (l.items) |*item| if (std.ascii.eqlIgnoreCase(item.lensName(), name)) return item;
        return null;
    }

    // ---- flat field ---------------------------------------------------------------

    fn measureFlat(a: *App, path: []const u8) void {
        const d = a.doc orelse return;
        if (a.measuring != null) return;
        a.measuring = FlatJob.start(a.gpa, path, d.path) catch return a.notify("Not enough memory to measure the light", .{});
    }

    fn finishFlat(a: *App, j: *FlatJob) void {
        defer {
            a.measuring = null;
            j.destroy();
        }
        const new = j.result orelse {
            a.notify("{s}", .{std.mem.sliceTo(&j.problem, 0)});
            a.forgetFlat(j.path);
            return;
        };
        a.rememberFlat(j.path);
        const d = a.doc orelse return;
        // The user has gone on to another picture.
        if (!std.mem.eql(u8, d.path, j.scan)) return;
        a.useFlat(new);
        a.commit();
    }

    fn useFlat(a: *App, new: flat.Settings) void {
        a.doc.?.setFlat(new) catch a.notify("Not enough memory to measure the levels again", .{});
    }

    fn forgetFlat(a: *App, path: []const u8) void {
        for (a.flats.items, 0..) |f, i| if (std.mem.eql(u8, f, path)) {
            a.gpa.free(a.flats.orderedRemove(i));
            break;
        };
        a.saveFlats();
    }

    fn rememberFlat(a: *App, path: []const u8) void {
        if (std.mem.findScalar(u8, path, '\n') != null) return;
        const copy = a.gpa.dupeSentinel(u8, path, 0) catch return;
        for (a.flats.items, 0..) |f, i| if (std.mem.eql(u8, f, path)) {
            a.gpa.free(a.flats.orderedRemove(i));
            break;
        };
        a.flats.insert(a.gpa, 0, copy) catch return a.gpa.free(copy);
        while (a.flats.items.len > 8) a.gpa.free(a.flats.pop().?);
        a.saveFlats();
    }

    fn saveFlats(a: *App) void {
        var out: std.Io.Writer.Allocating = .init(a.gpa);
        defer out.deinit();
        for (a.flats.items) |f| out.writer.print("{s}\n", .{f}) catch return;
        const text = a.gpa.dupeSentinel(u8, out.written(), 0) catch return;
        defer a.gpa.free(text);
        c.fc_set_setting("flats", text.ptr);
    }

    pub fn loadFlats(a: *App) void {
        var buf: [16 * 1024]u8 = undefined;
        buf[0] = 0;
        c.fc_get_setting("flats", &buf, buf.len);
        var it = std.mem.tokenizeScalar(u8, std.mem.sliceTo(&buf, 0), '\n');
        while (it.next()) |path| {
            const copy = a.gpa.dupeSentinel(u8, path, 0) catch return;
            a.flats.append(a.gpa, copy) catch return a.gpa.free(copy);
        }
    }

    fn chooseFlat(a: *App) void {
        const d = a.doc orelse return;
        const z = a.gpa.dupeSentinel(u8, std.fs.path.dirname(d.path) orelse "", 0) catch return;
        defer a.gpa.free(z);
        c.fc_choose_raw(c.FC_CMD_FLAT_FILE, "Choose a picture of the light: the empty film holder, taken with the same lens, aperture and distance as the scans.", z.ptr);
    }

    fn showFlatMenu(a: *App, d: *const Document, at: Rect) void {
        if (a.flats.items.len == 0) return a.chooseFlat();
        var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var items: std.ArrayList(c.FcMenuItem) = .empty;
        for (a.flats.items) |path| {
            // File names say little without the folder.
            const folder = std.fs.path.basename(std.fs.path.dirname(path) orelse "");
            const title = std.fmt.allocPrint(arena, "{s} – {s}", .{ std.fs.path.basename(path), folder }) catch return;
            items.append(arena, .{
                .title = (arena.dupeSentinel(u8, title, 0) catch return).ptr,
                .value = path.ptr,
                .command = c.FC_CMD_FLAT_FILE,
                .checked = std.mem.eql(u8, path, d.edit.flat.path.slice()),
            }) catch return;
        }
        items.append(arena, std.mem.zeroes(c.FcMenuItem)) catch return;
        items.append(arena, .{ .title = "Choose a Picture of the Light…", .command = c.FC_CMD_FLAT_FILE }) catch return;
        c.fc_popup_menu(items.items.ptr, items.items.len, at.x0, at.y1 + 4);
    }

    // ---- papers

    /// The one to proof on: that of the version, unless another was chosen since.
    fn paper(a: *const App) proof.Paper {
        if (!a.other_paper) if (a.doc) |d| if (d.versions.items[d.current].paper) |p| return p;
        return a.proof.paper;
    }

    /// Go on from the paper of the version, before changing something about it.
    fn keepPaper(a: *App) void {
        a.proof.paper = a.paper();
        a.other_paper = true;
    }

    fn usePaper(a: *App, value: []const u8) void {
        const kind = std.meta.stringToEnum(proof.Kind, value) orelse .profile;
        var new: proof.Paper = .{ .kind = kind, .intent = a.paper().intent };
        if (kind == .profile) {
            const path = a.gpa.dupeSentinel(u8, value, 0) catch return;
            defer a.gpa.free(path);
            var name: [128]u8 = @splat(0);
            new.path = @TypeOf(new.path).from(value) orelse return a.notify("The path of this profile is too long", .{});
            if (!c.fc_paper_name(path.ptr, &name, name.len)) return a.notify("{s} is not the profile of a printer", .{std.fs.path.basename(value)});
            new.name = .of(std.mem.sliceTo(&name, 0));
        }
        a.proof.paper = new;
        a.other_paper = true;
        a.proofing = true;
        a.savePapers();
    }

    /// Use a profile from a file, and offer it from now on.
    fn addPaper(a: *App, path: []const u8) void {
        a.usePaper(path);
        const now = a.paper();
        if (now.kind != .profile or !std.mem.eql(u8, now.path.slice(), path)) return;
        const copy = a.gpa.dupeSentinel(u8, path, 0) catch return;
        for (a.papers.items, 0..) |p, i| if (std.mem.eql(u8, p, path)) {
            a.gpa.free(a.papers.orderedRemove(i));
            break;
        };
        a.papers.insert(a.gpa, 0, copy) catch return a.gpa.free(copy);
        while (a.papers.items.len > 12) a.gpa.free(a.papers.pop().?);
        a.savePapers();
    }

    const SavedPapers = struct { choice: proof.Choice = .{}, files: []const []const u8 = &.{} };

    fn savePapers(a: *App) void {
        var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const list = arena.alloc([]const u8, a.papers.items.len) catch return;
        for (list, a.papers.items) |*to, p| to.* = p;
        const text = std.json.Stringify.valueAlloc(arena, SavedPapers{ .choice = a.proof, .files = list }, .{}) catch return;
        c.fc_set_setting("papers", (arena.dupeSentinel(u8, text, 0) catch return).ptr);
    }

    pub fn loadPapers(a: *App) void {
        var buf: [16 * 1024]u8 = undefined;
        buf[0] = 0;
        c.fc_get_setting("papers", &buf, buf.len);
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        const saved = std.json.parseFromSliceLeaky(SavedPapers, arena.allocator(), std.mem.sliceTo(&buf, 0), .{ .ignore_unknown_fields = true }) catch return;
        a.proof = saved.choice;
        for (saved.files) |path| {
            const copy = a.gpa.dupeSentinel(u8, path, 0) catch return;
            a.papers.append(a.gpa, copy) catch return a.gpa.free(copy);
        }
    }

    fn paperVersion(a: *App) void {
        const now = a.paper();
        a.change(.{ .add = true, .name = .of(now.title()), .paper = now }, now.title(), false);
    }

    fn showPaperMenu(a: *App, at: Rect) void {
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        a.buildPaperMenu(arena.allocator(), at) catch a.notify("Not enough memory for the menu", .{});
    }

    fn buildPaperMenu(a: *App, arena: std.mem.Allocator, at: Rect) !void {
        var m: Menu = .{ .arena = arena };
        const now = a.paper();
        for ([_]proof.Kind{ .matte, .glossy, .baryta }) |kind| {
            const p: proof.Paper = .{ .kind = kind };
            try m.add(try std.fmt.allocPrint(arena, "{s} (approximate)", .{p.title()}), c.FC_CMD_PAPER, @tagName(kind), null, now.kind == kind);
        }
        const installed = try arena.alloc(c.FcPaper, 512);
        const found = installed[0..c.fc_installed_papers(installed.ptr, installed.len)];
        if (found.len > 0) try m.separator();
        for (found) |*p| {
            const path = std.mem.sliceTo(&p.path, 0);
            try m.add(std.mem.sliceTo(&p.name, 0), c.FC_CMD_PAPER, path, null, now.kind == .profile and std.mem.eql(u8, path, now.path.slice()));
        }
        var first = true;
        for (a.papers.items) |path| {
            for (found) |*p| {
                if (std.mem.eql(u8, std.mem.sliceTo(&p.path, 0), path)) break;
            } else {
                var name: [128]u8 = @splat(0);
                if (!c.fc_paper_name(path.ptr, &name, name.len)) continue;
                if (first) try m.separator();
                first = false;
                try m.add(std.mem.sliceTo(&name, 0), c.FC_CMD_PAPER, path, null, now.kind == .profile and std.mem.eql(u8, path, now.path.slice()));
            }
        }
        try m.separator();
        try m.add("Choose a Profile…", c.FC_CMD_PAPER_FILE, "", null, false);
        m.show(at);
    }

    /// A choice from a popup menu.
    pub fn menu(a: *App, cmd: c_int, value: []const u8) void {
        if (a.form != null or a.info != null) return;
        a.endPanelTurn();
        a.notice[0] = 0;
        switch (cmd) {
            c.FC_CMD_LENS_AUTO => if (a.lens_match) |m| a.useProfile(m.path),
            c.FC_CMD_LENS_PROFILE => a.useProfile(value),
            c.FC_CMD_ORIGINAL_PROFILE => a.useOriginalProfile(value),
            c.FC_CMD_SMART_LOOK => if (a.doc) |d| a.addLook(d, std.meta.stringToEnum(smart.Look, value) orelse return),
            c.FC_CMD_ORIGINAL_FORMAT => if (a.doc) |d| {
                d.edit.original.format = std.meta.stringToEnum(Format, value) orelse return;
                d.settleOriginal(a.io, &d.edit, false);
            },
            c.FC_CMD_PATHS => return c.fc_show_settings_page("Paths"),
            // Once without a folder to ask for one, then with the answer.
            c.FC_CMD_FOLDER => if (value.len > 0) a.browse(value) else a.chooseFolder(),
            c.FC_CMD_LIBRARY_ADD => return if (value.len > 0) a.addToLibrary(value) else a.askLibrary(),
            c.FC_CMD_LIBRARY_REMOVE => return a.removeFromLibrary(value),
            c.FC_CMD_FLAT_FILE => if (value.len > 0) a.measureFlat(value) else a.chooseFlat(),
            c.FC_CMD_PAPER => a.usePaper(value),
            c.FC_CMD_SHEET_PAPER => {
                var l = a.print.layout;
                l.paper = std.meta.stringToEnum(sheet.Paper, value) orelse return;
                return a.print.setLayout(l);
            },
            c.FC_CMD_SAVE_PDF => return if (value.len > 0) a.output(.{ .pdf = a.gpa.dupeSentinel(u8, value, 0) catch return }) else a.askPdf(),
            c.FC_CMD_ROLL_SHARE => return a.measureRoll(std.mem.eql(u8, value, "both")),
            c.FC_CMD_PAPER_FILE => if (value.len > 0) a.addPaper(value) else c.fc_choose_paper(c.FC_CMD_PAPER_FILE, "Choose the profile for a printer and paper."),
            c.FC_CMD_PROCESS => a.useProcess(value),
            c.FC_CMD_MODEL => return if (value.len > 0) if (models.named(value)) |i| c.fc_model_download(@intCast(i)),
            c.FC_CMD_PROCESS_FILE => if (value.len > 0) a.importProcess(value) else c.fc_choose_process(c.FC_CMD_PROCESS_FILE, "Choose a camera profile (.dcp), a 3D LUT (.cube) or a Lightroom profile (.xmp). The app keeps a copy."),
            c.FC_CMD_PROCESS_FOLDER => return if (camera_profile.library()) |l| a.showFolder(l.folder),
            c.FC_CMD_LENS_OWN => return a.showLensProfiles(),
            c.FC_CMD_LENS_RELOAD => a.setLensFolders(a.lens_folders),
            c.FC_CMD_PRESET_APPLY => a.applyPreset(value, false),
            c.FC_CMD_PRESET_VERSION => a.applyPreset(value, true),
            c.FC_CMD_PRESET_SAVE => a.showForm(.preset, value),
            c.FC_CMD_PRESET_DELETE => a.askPreset(value),
            c.FC_CMD_DEFAULT_SAVE, c.FC_CMD_DEFAULT_RESET, c.FC_CMD_VERSION_NEW, c.FC_CMD_VERSION_DELETE => a.command(cmd),
            c.FC_CMD_VERSION_USE => a.useVersion(std.fmt.parseInt(u32, value, 10) catch return),
            // From the context menu of the browser.
            c.FC_CMD_OPEN,
            c.FC_CMD_EDIT,
            c.FC_CMD_SHOW_IN_FINDER,
            c.FC_CMD_COPY_NAME,
            c.FC_CMD_RATE_0...c.FC_CMD_RATE_5,
            c.FC_CMD_COPY,
            c.FC_CMD_PASTE,
            c.FC_CMD_INFO,
            c.FC_CMD_INSPECT,
            c.FC_CMD_ROLL,
            c.FC_CMD_DEVELOPMENT,
            c.FC_CMD_BEND,
            c.FC_CMD_EXPORT,
            c.FC_CMD_REJECT,
            c.FC_CMD_TRASH,
            c.FC_CMD_TRASH_EDITS,
            => return a.commandFor(cmd, value),
            else => {},
        }
        a.commit();
    }

    // ---- processes

    fn useProcess(a: *App, value: []const u8) void {
        const d = a.doc orelse return;
        const Settings = camera_profile.Settings;
        d.edit.camera_profile = if (camera_profile.isProfile(value))
            .{ .kind = .file, .file = correction.Text(160).from(value) orelse return, .gamma = d.edit.camera_profile.gamma, .tone_curve = d.edit.camera_profile.tone_curve }
        else
            .{ .kind = std.meta.stringToEnum(Settings.Kind, value) orelse return };
        // It was found in one light, and is for pictures in the same.
        if (camera_profile.chartFor(&d.edit.camera_profile)) |of| if (of.suits(&d.source.info)) {
            d.edit.source.wb_r, d.edit.source.wb_b = of.white_balance;
            a.notify("The white balance is that of the chart too", .{});
        };
    }

    /// Find how the camera saw the chart, and keep that as a process.
    fn matchChart(a: *App) void {
        const d = a.doc orelse return;
        const quad = a.chart_at orelse return a.notify("Drag across the chart first, from corner to corner", .{});
        if (!quad.isSound()) return a.notify("The corners are crossed", .{});
        const found = d.matchChart(quad) orelse return;
        const m = found catch |e| return switch (e) {
            error.Outside => a.notify("Part of the chart is outside the picture", .{}),
            error.TooLight => a.notify("The chart is overexposed. Take the picture again with less light", .{}),
            error.TooDark => a.notify("The chart is too dark to go by", .{}),
            error.NoChart => a.notify("These don’t look like the patches of a chart. Drag the corners onto its corner patches", .{}),
        };
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        const info = &d.source.info;
        const l = camera_profile.library() orelse return a.notify("There is no folder to keep processes in", .{});
        const stem = std.fmt.allocPrint(arena.allocator(), "{s} chart", .{std.fs.path.stem(d.path)}) catch return;
        const kept = l.keepChart(arena.allocator(), stem, &.{
            .make = std.mem.sliceTo(&info.make, 0),
            .model = std.mem.sliceTo(&info.model, 0),
            .white_balance = m.gains,
            .matrix = m.matrix,
            .off = m.off,
        }) catch |e| return a.notify("The process could not be saved ({s})", .{@errorName(e)});
        a.useProcess(kept);
        a.setTool(.view);
        a.notify("Saved as {s} · patches off by {d:.1} on average, {d:.1} at most (CIEDE2000)", .{ std.fs.path.stem(kept), m.off, m.furthest });
    }

    fn importProcess(a: *App, path: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        const name = std.fs.path.basename(path);
        const l = camera_profile.library() orelse return a.notify("There is no folder to keep processes in", .{});
        const kept = l.import(arena.allocator(), path) catch |e| return switch (e) {
            error.NoTable => a.notify("{s} has no table of colors, so there is nothing to import", .{name}),
            error.Damaged => a.notify("{s} is damaged or incomplete", .{name}),
            error.Unsupported => a.notify("{s} has a kind of table or matrix that isn’t supported", .{name}),
            else => a.notify("{s} could not be imported ({s})", .{ name, @errorName(e) }),
        };
        const d = a.doc orelse return;
        if (!l.suitsCamera(kept, &d.source.info)) return a.notify("Imported {s}, but it is for another camera ({s})", .{ std.fs.path.stem(kept), l.cameraOf(kept) orelse "see its chart" });
        a.useProcess(kept);
        a.notify("Imported {s}", .{std.fs.path.stem(kept)});
    }

    fn showFolder(a: *App, folder: []const u8) void {
        if (folder.len == 0) return;
        std.Io.Dir.cwd().createDirPath(a.io, folder) catch return a.notify("{s} can’t be made", .{folder});
        const z = a.gpa.dupeSentinel(u8, folder, 0) catch return;
        defer a.gpa.free(z);
        c.fc_show_in_finder(&[_][*c]const u8{z.ptr}, 1);
    }

    fn showLensProfiles(a: *App) void {
        const home = std.c.getenv("HOME") orelse return;
        const folder = std.mem.concat(a.gpa, u8, &.{ std.mem.span(home), library.own }) catch return;
        defer a.gpa.free(folder);
        a.showFolder(folder);
    }

    fn showProcessMenu(a: *App, d: *const Document, at: Rect) void {
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        buildProcessMenu(arena.allocator(), d, at) catch a.notify("Not enough memory for the menu", .{});
    }

    fn buildProcessMenu(arena: std.mem.Allocator, d: *const Document, at: Rect) !void {
        var m: Menu = .{ .arena = arena };
        const now = &d.edit.camera_profile;
        try m.add("Embedded", c.FC_CMD_PROCESS, "embedded", null, now.kind == .embedded);
        if (camera_profile.hasFilm(&d.source.info)) try m.add("Film", c.FC_CMD_PROCESS, "film", null, now.kind == .film);
        const l = camera_profile.library();
        const names: []const []const u8 = if (l) |x| try x.list(arena) else &.{};
        var any = false;
        for (names) |name| {
            // Those for other cameras would only be in the way.
            if (!l.?.suitsCamera(name, &d.source.info)) continue;
            if (!any) try m.separator();
            any = true;
            try m.add(std.fs.path.stem(name), c.FC_CMD_PROCESS, name, null, now.kind == .file and std.mem.eql(u8, name, now.file.slice()));
        }
        try m.separator();
        try m.add("Import…", c.FC_CMD_PROCESS_FILE, "", null, false);
        if (names.len > 0) try m.add("Show in Finder", c.FC_CMD_PROCESS_FOLDER, "", null, false);
        try m.add("Profile Folders…", c.FC_CMD_PATHS, "", null, false);
        m.show(at);
    }

    fn processRow(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const now = &d.edit.camera_profile;
        const row = col.row(24);
        u.label(row, "Process", .body, theme.dim, .left);
        const at = rect(row.x0 + 60, row.y0, row.width() - 60, 24);
        var short: [256]u8 = undefined;
        var buf: [300]u8 = undefined;
        const name = std.fmt.bufPrint(&buf, "{s} ▾", .{u.shortened(&short, .body, now.title(), at.width() - 34)}) catch "Process ▾";
        u.explain(at, "Process");
        if (u.button(at, name, .{})) a.showProcessMenu(d, at);
        var note: [200]u8 = undefined;
        const problem: []const u8 = if (camera_profile.isMissing(now)) "Its file is gone or can’t be read" //
            else if (now.kind == .film and !camera_profile.hasFilm(&d.source.info)) "Not made for this camera" //
            else if (camera_profile.suits(now, &d.source.info)) "" //
            else if (camera_profile.chartFor(now) != null) "The chart was taken with another camera" //
            else if (camera_profile.library().?.cameraOf(now.file.slice())) |camera| std.fmt.bufPrint(&note, "Only for {s}", .{camera}) catch "Only for another camera" //
            else "";
        if (problem.len > 0) {
            const line = col.row(20);
            u.label(line, u.shortened(&short, .body, problem, line.width()), .body, theme.accent, .left);
        }
        if (now.hasGamma() and problem.len == 0) {
            col.y += 4;
            const line = col.row(24);
            u.label(line, "Made for", .body, theme.dim, .left);
            if (u.segmented(rect(line.x0 + 60, line.y0, line.width() - 60, 24), &.{ "Gamma 2.4", "Rec. 709" }, @backingInt(now.gamma))) |i| now.gamma = @fromBackingInt(@intCast(i));
        }
        if (camera_profile.dcpFor(now)) |p| if (problem.len == 0) {
            if (p.curve != null) {
                const line = col.row(22);
                if (u.checkbox(line, "Tone curve", now.tone_curve)) now.tone_curve = !now.tone_curve;
            }
        };
        col.y += 4;
        if (a.tool == .chart) {
            const b = Column.cells(col.row(24), 2);
            if (u.button(b[0], "Match", .{ .enabled = a.chart_at != null })) a.matchChart();
            if (u.button(b[1], "Cancel", .{})) a.setTool(.view);
        } else if (u.button(col.row(24), "Match color chart", .{})) a.setTool(.chart);
        col.y += 6;
    }

    fn showLensMenu(a: *App, which: Which, at: Rect) void {
        const l = a.library orelse return;
        const d = a.doc orelse return;
        var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena_state.deinit();
        a.buildLensMenu(arena_state.allocator(), l, d, which, at) catch a.notify("Not enough memory for the menu", .{});
    }

    fn buildLensMenu(a: *App, arena: std.mem.Allocator, l: *const library.Library, d: *const Document, which: Which, at: Rect) !void {
        var items: std.ArrayList(c.FcMenuItem) = .empty;
        const z = struct {
            fn z(al: std.mem.Allocator, s: []const u8) ![*:0]const u8 {
                return (try al.dupeSentinel(u8, s, 0)).ptr;
            }
        }.z;
        var buf: [256]u8 = undefined;
        const separator = std.mem.zeroes(c.FcMenuItem);
        const original = which == .original;
        const choose: c_int = if (original) c.FC_CMD_ORIGINAL_PROFILE else c.FC_CMD_LENS_PROFILE;
        const current = if (original) d.edit.original.path.slice() else d.edit.lens.path.slice();
        if (original) {
            try items.append(arena, .{ .title = "No Profile", .value = "", .command = choose, .checked = current.len == 0 });
            if (a.originalMatch(d)) |m| try items.append(arena, .{
                .title = try z(arena, try std.fmt.allocPrint(arena, "Lens in the metadata: {s}", .{library.label(&buf, m.title())})),
                .value = try z(arena, m.path),
                .command = choose,
                .checked = std.mem.eql(u8, m.path, current),
            });
            try items.append(arena, separator);
        } else if (a.lens_match) |m| {
            try items.append(arena, .{
                .title = try z(arena, try std.fmt.allocPrint(arena, "Lens in the file: {s}", .{library.label(&buf, m.title())})),
                .command = c.FC_CMD_LENS_AUTO,
                .checked = std.mem.eql(u8, m.path, current),
            });
            try items.append(arena, separator);
        }
        for (std.enums.values(library.Origin)) |origin| for (l.items) |item| {
            if (item.origin != origin) continue;
            try items.append(arena, .{
                .title = try z(arena, library.label(&buf, item.title())),
                .group = switch (origin) {
                    .extra => try z(arena, try std.fmt.allocPrint(arena, "From {s}", .{std.fs.path.basename(item.folder)})),
                    .own, .user => "My Profiles",
                    .builtin => "Adobe Profiles",
                },
                .subgroup = if (origin == .builtin) try z(arena, if (item.header.make.len > 0) item.header.make else "Other") else null,
                .value = try z(arena, item.path),
                .command = choose,
                .checked = std.mem.eql(u8, item.path, current),
            });
        };
        if (items.items.len > 0) try items.append(arena, separator);
        try items.append(arena, .{ .title = "Show My Profiles in Finder", .command = c.FC_CMD_LENS_OWN });
        try items.append(arena, .{ .title = "Reload Profiles", .command = c.FC_CMD_LENS_RELOAD });
        try items.append(arena, .{ .title = "Profile Folders…", .command = c.FC_CMD_PATHS });
        c.fc_popup_menu(items.items.ptr, items.items.len, at.x0, at.y1 + 4);
    }

    // ---- saving and exporting --------------------------------------------------

    /// Write the sidecar if the edit changed since it was last written.
    pub fn save(a: *App) void {
        const d = a.doc orelse return;
        d.save(a.io) catch |e| {
            a.notify("Edits could not be saved next to the RAW ({s})", .{@errorName(e)});
            c.fc_request_redraw();
        };
    }

    /// Keep the open document's thumbnail for when it is no longer open.
    fn storeThumb(a: *App) void {
        const d = a.doc orelse return;
        // Hidden tools are missing from the pixels, but not from the thumbnail.
        if (a.thumb_stale) {
            d.renderSource();
            if (inColor(d)) d.drawColors(&d.edit, false, .srgb) catch {};
        }
        a.updateThumb();
        // Edits that could not be saved would be filed under the wrong ones.
        if (d.needsSaving()) return;
        const stamp = thumbnail.Stamp.of(d.path, sidecar.summary(a.gpa, a.io, d.path).look) orelse return;
        thumbnail.store(a.gpa, a.io, a.browser.cache, d.path, a.browser.cacheStamp(stamp), &a.thumb) catch {}; // only a cache
    }

    fn updateThumb(a: *App) void {
        const d = a.doc orelse return;
        if (!a.thumb_stale or !std.meta.eql(d.rendered, d.edit.rendered())) return;
        if (inColor(d)) {
            if (!d.showsColors(&d.edit)) return;
            // Not in what the scopes measure; `refresh` draws it in that again.
            d.drawColors(&d.edit, false, .srgb) catch return;
        }
        thumbnail.fromDocument(a.gpa, &a.thumb, d, if (a.raster.shows(&d.edit.drawn().masks, d.edit.tone)) &a.raster else null) catch return;
        a.browser.update(d.path, &a.thumb);
        a.thumb_stale = !a.browser.has(d.path);
    }

    pub fn exportTo(a: *App, path: []const u8, options: exporter.Options) void {
        const d = a.doc orelse return;
        if (a.exporting != null) return;
        // Scripts say where themselves.
        var to: [4096]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&to, "{s}", .{path}, 0) catch return;
        if (std.Io.Dir.cwd().access(a.io, z, .{})) {
            if (naming.isOriginal(a.io, z, &.{d.path})) return a.notify("{s} is an original, so it was not replaced. Choose another name.", .{std.fs.path.basename(path)});
        } else |_| {}
        const e = a.gpa.create(Export) catch return;
        const copy = a.gpa.dupe(u8, path) catch return a.gpa.destroy(e);
        e.* = .{ .thread = undefined, .path = copy, .edit = d.edit, .options = options };
        a.exporting = e;
        a.notify("Exporting {s}…", .{std.fs.path.basename(path)});
        e.thread = std.Thread.spawn(.{}, runExport, .{ a, &d.source, e }) catch {
            a.exporting = null;
            a.gpa.free(copy);
            a.gpa.destroy(e);
            a.notify("Export could not start", .{});
            return;
        };
    }

    fn runExport(a: *App, source: *const mono.Source, e: *Export) void {
        if (exporter.run(a.gpa, a.io, source, e.edit, e.path, e.options)) |size| e.size = size else |err| e.failed = err;
        e.done.store(true, .release);
        c.fc_wake();
    }

    fn finishExport(a: *App) void {
        const e = a.exporting orelse return;
        e.thread.join();
        const name = std.fs.path.basename(e.path);
        if (e.failed) |err| {
            a.notify("Export of {s} failed ({s})", .{ name, @errorName(err) });
        } else a.notify("Exported {s}, {d:.1} MB", .{ name, @as(f64, @floatFromInt(e.size)) / 1e6 });
        a.exporting = null;
        a.gpa.free(e.path);
        a.gpa.destroy(e);
    }

    /// Save a way of exporting, or delete it. Only `replace` changes one that
    /// is there. Returns what is wrong, if anything.
    pub fn changeExportPreset(a: *App, name: []const u8, options: ?exporter.Options, replace: bool) ?[*:0]const u8 {
        const p = &a.export_presets;
        defer p.show();
        const o = options orelse {
            const file = p.fileOf(name) orelse return null;
            const gone = if (a.trash_folder.len > 0) blk: {
                var to: [4096]u8 = undefined;
                const path = std.fmt.bufPrint(&to, "{s}/{s}", .{ a.trash_folder, std.fs.path.basename(file) }) catch break :blk false;
                const cwd = std.Io.Dir.cwd();
                cwd.rename(file, cwd, path, a.io) catch break :blk false;
                break :blk true;
            } else c.fc_trash(file.ptr, null, 0);
            p.load();
            return if (gone) null else "The preset could not be moved to the Trash.";
        };
        const trimmed = std.mem.trim(u8, name, " ");
        p.add(trimmed, o, replace) catch |e| return switch (e) {
            error.NameTaken => "Choose another name. This one belongs to a preset that can’t be changed.",
            error.Exists => if (std.fmt.bufPrintSentinel(&a.preset_problem, "There is already a preset called “{s}”. Choose another name, or Update “{s}” in the menu to change it.", .{ trimmed, trimmed }, 0)) |why| why.ptr else |_| "There is already a preset of that name.",
            else => "The preset could not be saved.",
        };
        return null;
    }

    fn showExport(a: *App) void {
        const d = a.doc orelse return;
        if (a.exporting != null or a.asked != null) return;
        var dir: [4096]u8 = undefined;
        const dir_z = std.fmt.bufPrintSentinel(&dir, "{s}", .{std.fs.path.dirname(d.path) orelse "."}, 0) catch return;
        a.export_open = true;
        c.fc_show_export_dialog(dir_z.ptr, "");
    }

    /// Answer to the export dialog.
    pub fn exportChosen(a: *App, folder: []const u8, options: exporter.Options) void {
        if (a.export_open) a.exportOpen(folder, options) else a.exportAll(folder, options);
        a.export_open = false;
    }

    /// Export the open picture where `options` say. `folder` is the one asked
    /// for after them, if it was.
    pub fn exportOpen(a: *App, folder: []const u8, options: exporter.Options) void {
        const d = a.doc orelse return;
        if (a.exporting != null or a.asked != null) return;
        var buf: [4096]u8 = undefined;
        const found = batch.target(&buf, a.io, d, options, folder, 1, null, &.{d.path}) catch |e| {
            if (e != error.Exists) return a.notify("Export could not start ({s})", .{@errorName(e)});
            const path = std.mem.sliceTo(&buf, 0);
            const folder_copy = a.gpa.dupe(u8, folder) catch return;
            const path_copy = a.gpa.dupe(u8, path) catch return a.gpa.free(folder_copy);
            a.asked = .{ .folder = folder_copy, .options = options, .path = path_copy };
            return a.askExisting(path, false);
        };
        const to = found orelse return a.notify("{s} is there already, so it was left alone", .{std.fs.path.basename(std.mem.sliceTo(&buf, 0))});
        a.exportTo(to, options);
    }

    /// Ask what to do about `path`, which is there already. `several` if there
    /// are more pictures to come. Leads to `existingChosen`.
    fn askExisting(a: *App, path: []const u8, several: bool) void {
        if (a.scripted_answer) |s| {
            std.debug.print("Asked about {s}{s}\n", .{ std.fs.path.basename(path), if (several) ", with more to come" else "" });
            return a.existingChosen(s.existing, s.all);
        }
        var buf: [4096]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{path}, 0) catch return a.existingChosen(null, false);
        c.fc_ask_existing(z.ptr, a.batch != null, several);
    }

    /// The answer, null to stop.
    pub fn existingChosen(a: *App, existing: ?naming.Existing, all: bool) void {
        if (a.batch) |b| return if (existing) |x| b.answer(x, all) else b.stop();
        const asked = a.asked orelse return;
        a.asked = null;
        defer a.forgetAsked(asked);
        const d = a.doc orelse return;
        var o = asked.options;
        o.existing = existing orelse return;
        if (o.existing == .replace) {
            // Only the file that was asked about, should the picture have
            // changed its name since, such as by going to another version.
            var buf: [4096]u8 = undefined;
            const to = (batch.target(&buf, a.io, d, o, asked.folder, 1, null, &.{d.path}) catch null) orelse "";
            if (!std.mem.eql(u8, to, asked.path)) o.existing = .ask;
        }
        a.exportOpen(asked.folder, o);
    }

    fn forgetAsked(a: *App, asked: Asked) void {
        a.gpa.free(asked.folder);
        a.gpa.free(asked.path);
    }

    /// Where the first picture the export dialog is for would go, for it to
    /// show. False and why if the options can't be used.
    pub fn exportExample(a: *App, o: exporter.Options, out: []u8) bool {
        var why: [96]u8 = undefined;
        if (naming.check(o.pattern.slice())) |p| return say(out, naming.describe(&why, p), false);
        if (o.place == .folder and o.folder.len == 0) return say(out, "Choose the folder", false);
        if (o.in_subfolder and std.mem.trim(u8, o.subfolder.slice(), " /.").len == 0) return say(out, "Name the subfolder", false);
        const first: naming.Picture = blk: {
            if (a.doc) |d| {
                if (a.export_open or a.to_export.len == 0) break :blk batch.picture(d, 1);
                for (a.to_export, 1..) |p, i| if (std.mem.eql(u8, p, d.path)) break :blk batch.picture(d, i);
            }
            if (a.to_export.len == 0) return say(out, "", true);
            break :blk .{ .path = a.to_export[0] };
        };
        var name_buf: [256]u8 = undefined;
        const name = naming.fileName(&name_buf, o.pattern.slice(), first) catch return say(out, "", false);
        // Shown as it is, so that it reads the same for any picture.
        const base = if (o.place == .folder) o.folder.slice() else ".";
        var dir_buf: [4096]u8 = undefined;
        const dir = naming.folder(&dir_buf, .folder, base, if (o.in_subfolder) o.subfolder.slice() else null, first.path, "") catch return say(out, "", false);
        var path_buf: [4096]u8 = undefined;
        var path: []const u8 = std.fmt.bufPrint(&path_buf, "{s}/{s}{s}", .{ dir, name, o.format.extension() }) catch return say(out, "", false);
        var there: []const u8 = "";
        if (o.place != .later) {
            var real_buf: [4096]u8 = undefined;
            const real = naming.folder(&real_buf, o.place, o.folder.slice(), if (o.in_subfolder) o.subfolder.slice() else null, first.path, "") catch return say(out, "", false);
            var to_buf: [4096]u8 = undefined;
            var own_buf: [4096]u8 = undefined;
            const own = std.fmt.bufPrintSentinel(&own_buf, "{s}", .{first.path}, 0) catch return say(out, "", false);
            if (naming.destination(&to_buf, a.io, real, name, o.format.extension(), o.existing, null, &.{own})) |found| {
                if (found) |to| {
                    path = std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ dir, std.fs.path.basename(to) }) catch path;
                } else there = " · is there already, so it is skipped";
            } else |e| if (e == error.Exists) {
                there = " · is there already, so you will be asked";
            }
        }
        if (std.mem.startsWith(u8, path, "./")) path = path[2..];
        const home = std.c.getenv("HOME");
        const tilde = if (home) |h| std.mem.startsWith(u8, path, std.mem.span(h)) and std.mem.span(h).len > 1 else false;
        const rest = if (tilde) path[std.mem.span(home.?).len..] else path;
        _ = std.fmt.bufPrintSentinel(out, "{s}{s}{s}{s}", .{
            if (tilde) "~" else "",
            rest,
            switch (o.place) {
                .later => ", in the folder you choose next",
                .beside => ", next to the RAW",
                .folder => "",
            },
            there,
        }, 0) catch return say(out, "", true);
        return true;
    }

    fn say(out: []u8, text: []const u8, ok: bool) bool {
        _ = std.fmt.bufPrintSentinel(out, "{s}", .{text[0..@min(text.len, out.len - 1)]}, 0) catch {};
        return ok;
    }

    // ---- ratings, the Trash and exporting several

    /// Whether what is selected in the grid is what commands are for, rather
    /// than the open picture: also on the Print page, whose sheet it is.
    pub fn inGrid(a: *const App) bool {
        return a.page == .grid or a.page == .print;
    }

    /// Rate what is selected, or just the item whose stars were clicked.
    fn rate(a: *App, only: ?usize, rating: u8) void {
        const b = &a.browser;
        a.markAll(only, .{ .rating = rating });
        if (a.solo) a.notify("{d} of 5 stars", .{rating});
        // What no longer passes the filter leaves, and the next takes its place.
        const was = b.current();
        b.applyFilter();
        if (a.page == .edit or was == null or b.isVisible(was.?)) return;
        const next = b.neighbour(1) orelse b.neighbour(-1) orelse return;
        if (a.inGrid()) b.setCurrent(next) else a.openItem(next);
    }

    /// Reject what is selected, or just this item. If all of it is rejected
    /// already, keep it again. Nothing moves, so that culling can go on.
    fn reject(a: *App, only: ?usize) void {
        const b = &a.browser;
        var found = false;
        var all = true;
        if (b.listing) |l| for (l.items, 0..) |item, i| if (a.isMarked(i, only)) {
            found = true;
            all = all and item.rejected;
        };
        if (!found) all = if (a.doc) |d| d.rejected else return;
        a.markAll(only, .{ .rejected = !all });
        if (a.solo) a.notify("{s}", .{if (all) "Kept" else "Rejected"});
    }

    /// Whether rating or rejecting is for this item: what is selected, or
    /// `only` if that is something else.
    fn isMarked(a: *const App, i: usize, only: ?usize) bool {
        const b = &a.browser;
        const item = b.listing.?.items[i];
        if (item.folder) return false;
        if (a.inGrid() and b.picked() > 0 and (only == null or b.tiles[only.?].picked)) return b.tiles[i].picked;
        if (only) |o| return i == o;
        return std.mem.eql(u8, item.name, b.selected) and (!a.inGrid() or b.isVisible(i));
    }

    fn markAll(a: *App, only: ?usize, what: sidecar.Mark) void {
        const b = &a.browser;
        var found = false;
        if (b.listing) |l| for (0..l.items.len) |i| {
            if (!a.isMarked(i, only)) continue;
            found = true;
            var buf: [4096]u8 = undefined;
            const path = b.pathOf(i, &buf) orelse continue;
            if (a.markFile(path, what)) b.noteMark(i, what);
        };
        if (!found and !a.inGrid()) if (a.doc) |d| {
            _ = a.markFile(d.path, what);
        };
    }

    fn markFile(a: *App, path: []const u8, what: sidecar.Mark) bool {
        const d: ?*Document = if (a.doc) |d| if (std.mem.eql(u8, d.path, path)) d else null else null;
        a.setMark(d, path, what) catch |e| {
            if (e == error.UnreadableSidecar) a.notify("{s} has a sidecar that can’t be read, so it was not changed", .{std.fs.path.basename(path)}) else a.notify("The sidecar could not be saved next to the RAW ({s})", .{@errorName(e)});
            return false;
        };
        if (d) |doc| switch (what) {
            .rating => |n| doc.rating = n,
            .rejected => |yes| doc.rejected = yes,
        };
        return true;
    }

    fn setMark(a: *App, doc: ?*Document, path: []const u8, what: sidecar.Mark) !void {
        if (doc) |d| if (d.foreign_sidecar) {
            try sidecar.setAside(a.gpa, a.io, path);
            d.foreign_sidecar = false;
        };
        try sidecar.setMark(a.gpa, a.io, path, what);
    }

    /// Whether a command is for this item. `any`: something is selected in the grid.
    fn isMeant(a: *const App, i: usize, any: bool) bool {
        const b = &a.browser;
        const item = b.listing.?.items[i];
        if (item.folder) return false;
        if (a.inGrid()) return b.isTarget(i, any);
        return if (a.aim.len > 0) b.indexOf(a.aim) == i else std.mem.eql(u8, item.name, b.selected);
    }

    /// Paths of the selected pictures, or of the open one outside the grid.
    fn targets(a: *App) ![][:0]u8 {
        var list: std.ArrayList([:0]u8) = .empty;
        errdefer {
            for (list.items) |p| a.gpa.free(p);
            list.deinit(a.gpa);
        }
        const b = &a.browser;
        const any = a.inGrid() and b.picked() > 0;
        if (b.listing) |l| for (0..l.items.len) |i| {
            if (!a.isMeant(i, any)) continue;
            var buf: [4096]u8 = undefined;
            const path = b.pathOf(i, &buf) orelse continue;
            try list.ensureUnusedCapacity(a.gpa, 1);
            list.appendAssumeCapacity(try a.gpa.dupeSentinel(u8, path, 0));
        };
        return list.toOwnedSlice(a.gpa);
    }

    fn targetCount(a: *const App) usize {
        const n = a.browser.picked();
        if (n > 0) return n;
        const i = a.browser.current() orelse return 0;
        return @intFromBool(a.browser.isVisible(i));
    }

    fn freePaths(a: *App, paths: [][:0]u8) void {
        for (paths) |p| a.gpa.free(p);
        a.gpa.free(paths);
    }

    /// Ask before moving files to the Trash: RAWs with their sidecars, or only
    /// the sidecars.
    fn askTrash(a: *App, whole: bool) void {
        if (a.loader != null or a.exporting != null or a.batch != null or a.pasting != null) return a.notify("Wait until the files have been read or written", .{});
        // So that edits made a moment ago are there to be deleted.
        if (!whole) a.save();
        const paths = a.targets() catch return;
        if (paths.len == 0) return a.freePaths(paths);
        a.freePaths(a.pending.paths);
        a.pending = .{ .paths = paths, .whole = whole };
        var title: [1200]u8 = undefined;
        var one: [1100]u8 = undefined;
        const what = if (paths.len == 1) std.fs.path.basename(paths[0]) else std.fmt.bufPrint(&one, "{d} pictures", .{paths.len}) catch return;
        const t = if (whole)
            std.fmt.bufPrintSentinel(&title, "Move {s} to the Trash?", .{what}, 0) catch return
        else
            std.fmt.bufPrintSentinel(&title, "Delete the edits of {s}?", .{what}, 0) catch return;
        c.fc_confirm(t.ptr, if (whole)
            "The RAW and its saved edits and rating both go to the Trash."
        else
            "The saved edits and the rating go to the Trash. The RAW stays.", if (whole) "Move to Trash" else "Delete Edits");
    }

    /// The rejected pictures that are shown. What the filter hides is left
    /// alone, as nobody would see it go.
    fn rejects(a: *App) ![][:0]u8 {
        var list: std.ArrayList([:0]u8) = .empty;
        errdefer {
            for (list.items) |p| a.gpa.free(p);
            list.deinit(a.gpa);
        }
        const b = &a.browser;
        for (b.visible.items) |i| if (b.listing.?.items[i].rejected) {
            var buf: [4096]u8 = undefined;
            const path = b.pathOf(i, &buf) orelse continue;
            try list.ensureUnusedCapacity(a.gpa, 1);
            list.appendAssumeCapacity(try a.gpa.dupeSentinel(u8, path, 0));
        };
        return list.toOwnedSlice(a.gpa);
    }

    fn anyRejects(a: *const App) bool {
        for (a.browser.visible.items) |i| if (a.browser.listing.?.items[i].rejected) return true;
        return false;
    }

    fn askTrashRejected(a: *App) void {
        if (a.loader != null or a.exporting != null or a.batch != null or a.pasting != null) return a.notify("Wait until the files have been read or written", .{});
        const paths = a.rejects() catch return;
        if (paths.len == 0) {
            a.freePaths(paths);
            return a.notify("No rejected pictures here", .{});
        }
        a.freePaths(a.pending.paths);
        a.pending = .{ .paths = paths, .whole = true };
        var title: [1200]u8 = undefined;
        const t = (if (paths.len == 1)
            std.fmt.bufPrintSentinel(&title, "Move the rejected {s} to the Trash?", .{std.fs.path.basename(paths[0])}, 0)
        else
            std.fmt.bufPrintSentinel(&title, "Move {d} rejected pictures to the Trash?", .{paths.len}, 0)) catch return;
        c.fc_confirm(t.ptr, if (a.browser.filter.active())
            "The RAWs and their saved edits and ratings all go to the Trash. Rejected pictures hidden by the filter stay."
        else
            "The RAWs and their saved edits and ratings all go to the Trash.", "Move to Trash");
    }

    /// `why` is filled in if it fails.
    fn trash(a: *App, path: [:0]const u8, why: *[512]u8) bool {
        if (a.trash_folder.len == 0) return c.fc_trash(path.ptr, why, why.len);
        var buf: [4096]u8 = undefined;
        const to = std.fmt.bufPrint(&buf, "{s}/{s}", .{ a.trash_folder, std.fs.path.basename(path) }) catch return false;
        const cwd = std.Io.Dir.cwd();
        cwd.rename(path, cwd, to, a.io) catch return false;
        return true;
    }

    fn confirmed(a: *App) void {
        const p = a.pending;
        a.pending = .{};
        defer a.freePaths(p.paths);
        switch (p.other) {
            .none => {},
            .preset => |name| return a.deletePreset(name.slice()),
            .default => return a.resetDefault(),
            .version => |number| {
                const d = a.doc orelse return;
                if (p.paths.len != 1 or !std.mem.eql(u8, p.paths[0], d.path) or d.version().number != number) return;
                const frame = d.edit.geometry;
                d.removeVersion();
                a.other_paper = false;
                a.afterReplacing(frame);
                return a.commit();
            },
        }
        const b = &a.browser;
        const next = if (p.whole) b.survivor(p.paths) else null;
        var failed: usize = 0;
        var why: [512]u8 = @splat(0);
        var gone = false;
        for (p.paths) |path| {
            const open_doc = if (a.doc) |d| std.mem.eql(u8, d.path, path) else false;
            if (p.whole) {
                if (!a.trash(path, &why)) {
                    failed += 1;
                    continue;
                }
                if (b.indexOf(path)) |i| if (b.current() == i) {
                    gone = true;
                };
                if (open_doc) a.dropDocument();
            }
            const side = std.fmt.allocPrintSentinel(a.gpa, "{s}" ++ sidecar.extension, .{path}, 0) catch continue;
            defer a.gpa.free(side);
            var modified: i64 = 0;
            var size: u64 = 0;
            const exists = c.fc_file_info(side.ptr, &modified, &size, null);
            if (exists and !a.trash(side, &why)) {
                failed += 1;
                continue;
            }
            if (!p.whole and open_doc) {
                a.doc.?.forgetEdits();
                a.thumb_stale = true;
            }
        }
        if (failed > 0) {
            // Not only in the status bar, where it is easily missed.
            var title: [100]u8 = undefined;
            const t = std.fmt.bufPrintSentinel(&title, "{d} of {d} could not be moved to the Trash", .{ failed, p.paths.len }, 0) catch return;
            a.notify("{s}", .{t});
            c.fc_inform(t.ptr, if (why[0] != 0) @ptrCast(&why) else "Check that the files are not locked and that you may change the folder.");
        } else if (p.whole) a.notify("Moved {d} {s} to the Trash", .{ p.paths.len, if (p.paths.len == 1) "picture" else "pictures" });
        if (gone) if (next) |i| if (a.inGrid()) b.setCurrent(i) else a.openItem(i);
        b.pickNone();
        b.refresh();
    }

    /// Close the open scan without saving it.
    fn dropDocument(a: *App) void {
        a.finishMend();
        const d = a.doc orelse return;
        a.stopNoise();
        a.forgetParts();
        a.doc = null;
        a.showAll();
        a.forgetMasks();
        d.close();
        a.browser.setLive("");
        a.shown_source = null;
        a.shown_flecks = null;
        a.shown_tone = null;
        a.shown_before = null;
        a.forgetBeforeColors();
        a.shown_view = null;
        a.forgetArea();
        a.tool = .view;
        a.lens_match = null;
        c.fc_set_title("Fotochema Monochrome", null);
    }

    fn showBatch(a: *App) void {
        if (a.batch != null or a.exporting != null or a.asked != null or a.pasting != null) return;
        const paths = a.targets() catch return;
        const n = paths.len;
        a.freePaths(a.to_export);
        a.to_export = paths;
        if (n == 0) return;
        var offline: usize = 0;
        for (a.browser.tiles, 0..) |t, i| {
            if (t.state == .offline and a.isMeant(i, a.browser.picked() > 0)) offline += 1;
        }
        var text: [256]u8 = undefined;
        const s = if (n == 1) "" else "s";
        const message = if (offline > 0)
            std.fmt.bufPrintSentinel(&text, "Export {d} picture{s}. {d} only in the cloud will be downloaded first.", .{ n, s, offline }, 0) catch return
        else
            std.fmt.bufPrintSentinel(&text, "Export {d} picture{s}.", .{ n, s }, 0) catch return;
        const z = a.gpa.dupeSentinel(u8, a.browser.folder, 0) catch return;
        defer a.gpa.free(z);
        a.export_open = false;
        c.fc_show_export_dialog(z.ptr, message.ptr);
    }

    pub fn exportAll(a: *App, folder: []const u8, options: exporter.Options) void {
        if (a.batch != null or a.exporting != null or a.pasting != null) return;
        a.save();
        const paths = if (a.to_export.len > 0) a.to_export else a.targets() catch return;
        a.to_export = &.{};
        if (paths.len == 0) return a.freePaths(paths);
        a.batch = Batch.start(a.gpa, a.io, paths, folder, options, &a.start) catch {
            a.freePaths(paths);
            return a.notify("Export could not start", .{});
        };
        a.notice[0] = 0;
    }

    fn finishBatch(a: *App) void {
        const b = a.batch orelse return;
        b.thread.join();
        const done = b.written;
        var skipped: [64]u8 = undefined;
        const left = if (b.skipped == 0) "" else std.fmt.bufPrint(&skipped, ", and left {d} that {s} there already", .{ b.skipped, if (b.skipped == 1) "was" else "were" }) catch "";
        const first = std.mem.sliceTo(&b.first_written, 0);
        if (b.failed > 0) {
            a.notify("Exported {d} of {d}. {d} failed, the first was {s}", .{ done, b.paths.len, b.failed, std.fs.path.basename(b.paths[b.first_failed]) });
        } else if (done + b.skipped < b.paths.len) {
            a.notify("Stopped after {d} of {d}", .{ done + b.skipped, b.paths.len });
        } else if (done == 0) {
            a.notify("Exported nothing{s}", .{left});
        } else a.notify("Exported {d} {s} to {s}{s}", .{ done, if (done == 1) "picture" else "pictures", std.fs.path.basename(std.fs.path.dirname(first) orelse first), left });
        a.batch = null;
        a.freePaths(b.paths);
        b.destroy();
    }

    // ---- copy and paste

    /// Choose which settings of the open picture, or the current one in the grid,
    /// to copy or to save. `preset` is the one to replace, if any.
    fn showForm(a: *App, purpose: @FieldType(clipboard.Form, "purpose"), preset: []const u8) void {
        if (a.form != null) return;
        if (a.solo) a.setSolo(false);
        const old: ?*clipboard.Clip = switch (purpose) {
            .copy => null,
            .preset => if (a.presets.find(preset)) |i| a.presets.list.items[i] else null,
            .default => a.start.preset,
        };
        const parts = if (old) |o| o.parts else if (purpose == .copy) a.copy_parts else settings.look;
        const clip = a.gather(parts) catch |e| return switch (e) {
            error.Opening => a.notify("Wait until the picture has been opened", .{}),
            error.NoEdits => a.notify("{s} has no saved edits to take settings from", .{std.fs.path.basename(if (a.aim.len > 0) a.aim else a.browser.selected)}),
            error.OutOfMemory => a.notify("Not enough memory", .{}),
        };
        clip.parts = clip.parts.intersectWith(clip.offered());
        if (clip.changed) |*set| set.* = set.intersectWith(clip.offered());
        a.form = .{ .clip = clip, .purpose = purpose, .name = .of(preset), .taken = preset.len > 0 and old != null, .typing = purpose == .preset and preset.len == 0 };
    }

    fn gather(a: *App, parts: settings.Set) !*clipboard.Clip {
        const b = &a.browser;
        var buf: [4096]u8 = undefined;
        const path: ?[]const u8 = if (a.aim.len > 0) a.aim else if (!a.inGrid()) null else if (b.current()) |i| b.pathOf(i, &buf) else return error.NoEdits;
        if (path == null and a.loader != null) return error.Opening;
        if (a.doc) |d| if (path == null or std.mem.eql(u8, path.?, d.path)) {
            return clipboard.Clip.create(a.gpa, &d.edit, std.fs.path.basename(d.path), parts, settings.differences(&d.edit, d.origin()));
        };
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        const saved = sidecar.peek(arena.allocator(), a.io, path orelse return error.NoEdits) orelse return error.NoEdits;
        // Without opening it there is no telling what was measured.
        return clipboard.Clip.create(a.gpa, saved.edit() orelse return error.NoEdits, std.fs.path.basename(path.?), parts, null);
    }

    fn answerForm(a: *App, answer: clipboard.Answer) void {
        const form = a.form orelse return;
        if (answer == .yes and form.unseen) {
            a.form.?.unseen = false;
            return;
        }
        if (answer == .yes and !form.isReady()) return;
        a.form = null;
        const clip = form.clip;
        if (answer == .cancel) return clip.destroy();
        switch (form.purpose) {
            .copy => {
                if (a.copied) |old| old.destroy();
                a.copied = clip;
                // Ticks that couldn't be seen are for other pictures.
                a.copy_parts = clip.parts.unionWith(a.copy_parts.differenceWith(clip.offered()));
                var text: [1024]u8 = undefined;
                c.fc_set_setting("copy", settings.format(a.copy_parts, &text).ptr);
                a.notify("Copied from {s} · Cmd V to paste", .{clip.name});
            },
            .preset => {
                a.savePreset(clip, form.name) catch |e| {
                    clip.destroy();
                    return a.notify("The preset could not be saved ({s})", .{@errorName(e)});
                };
                a.notify("Saved the preset {s}", .{form.name.slice()});
            },
            .default => {
                a.presets.storeDefault(clip) catch |e| {
                    clip.destroy();
                    return a.notify("The default could not be saved ({s})", .{@errorName(e)});
                };
                a.changeDefault(clip);
                a.notify("Pictures without saved edits now start with these settings", .{});
            },
        }
    }

    /// Measure the pictures selected in the grid as one roll, asking what they
    /// share unless the Settings say.
    fn askRoll(a: *App) void {
        if (!a.inGrid() or a.browser.picked() < 2) return a.notify("Select the pictures of the roll in the grid", .{});
        switch (preferences.rollChoice()) {
            .both => a.measureRoll(true),
            .base => a.measureRoll(false),
            .ask => {
                var buf: [96]u8 = undefined;
                const title = std.fmt.bufPrintSentinel(&buf, "Measure {d} pictures as one roll?", .{a.browser.picked()}, 0) catch return;
                c.fc_choose(title.ptr, "They all get the film base of the roll, and color negatives its color balance. With the range as well, they print alike, as at one time and grade under an enlarger: thin and dense negatives then print darker or lighter. Settings can answer this for you.", c.FC_CMD_ROLL_SHARE, "Base and Range", "both", "Base Only", "base");
            },
        }
    }

    fn measureRoll(a: *App, range: bool) void {
        if (a.pasting != null or a.batch != null or a.exporting != null) return a.notify("Wait until the files have been read or written", .{});
        // What is measured is what was saved.
        a.save();
        const paths = a.targets() catch return;
        defer a.freePaths(paths);
        if (paths.len < 2) return a.notify("Select the pictures of the roll in the grid", .{});
        a.pasting = Paste.createRoll(a.gpa, a.io, range, paths, &a.start) catch return a.notify("Not enough memory", .{});
        a.notice[0] = 0;
        a.advancePaste();
    }

    /// Judge how the selected pictures, or the open one, were exposed and
    /// developed, changing nothing.
    fn judgeDevelopment(a: *App) void {
        if (a.pasting != null or a.batch != null or a.exporting != null) return a.notify("Wait until the files have been read or written", .{});
        // What is measured is what was saved.
        a.save();
        const paths = a.targets() catch return;
        defer a.freePaths(paths);
        if (paths.len == 0) return a.notify("Select the pictures of the roll in the grid", .{});
        a.pasting = Paste.createJudging(a.gpa, a.io, paths, &a.start) catch return a.notify("Not enough memory", .{});
        a.notice[0] = 0;
        a.advancePaste();
    }

    /// Find the distortion of the lens that took the selected pictures from all
    /// of them together, and correct it in each.
    fn bendAll(a: *App) void {
        if (a.pasting != null or a.batch != null or a.exporting != null) return a.notify("Wait until the files have been read or written", .{});
        // What is measured is what was saved.
        a.save();
        const paths = a.targets() catch return;
        defer a.freePaths(paths);
        if (paths.len == 0) return a.notify("Select pictures taken with the same lens in the grid", .{});
        a.pasting = Paste.createBending(a.gpa, a.io, paths, &a.start) catch return a.notify("Not enough memory", .{});
        a.notice[0] = 0;
        a.advancePaste();
    }

    fn showJudgement(a: *App, p: *Paste, frames: []const ?development.Frame) void {
        defer p.destroy();
        if (p.cancel) return a.notify("Stopped measuring", .{});
        const report = (development.judge(a.gpa, frames) catch return a.notify("Not enough memory", .{})) orelse
            return a.notify("{s}", .{if (p.paths.len == 1) "No film to measure: is it a monochrome negative?" else "No film to measure in these: are they monochrome negatives?"});
        defer a.gpa.free(report.each);
        const names = a.gpa.alloc([]const u8, p.paths.len) catch return a.notify("Not enough memory", .{});
        defer a.gpa.free(names);
        for (names, p.paths) |*n, path| n.* = std.fs.path.stem(std.fs.path.basename(path));
        var text: std.Io.Writer.Allocating = .init(a.gpa);
        defer text.deinit();
        development.describe(&text.writer, report, names) catch return a.notify("Not enough memory", .{});
        text.writer.writeByte(0) catch return a.notify("Not enough memory", .{});
        var buf: [96]u8 = undefined;
        const title = (if (report.frames == 1)
            std.fmt.bufPrintSentinel(&buf, "Exposure and development of {s}", .{names[
                for (report.each, 0..) |j, i| {
                    if (j != null) break i;
                } else 0
            ]}, 0)
        else
            std.fmt.bufPrintSentinel(&buf, "Exposure and development of {d} frames", .{report.frames}, 0)) catch return;
        c.fc_inform(title.ptr, text.written().ptr);
    }

    fn paste(a: *App) void {
        const clip = a.copied orelse return a.notify("Nothing has been copied yet", .{});
        a.change(.{ .from = &clip.edit, .parts = clip.parts }, clip.name, true);
    }

    /// Do something to the open picture, or to what is selected in the grid.
    fn change(a: *App, what: Change, name: []const u8, pasted: bool) void {
        if (a.inGrid() or a.aim.len > 0) return a.changeAll(what, name, pasted);
        // The picture on the screen may already be on its way out.
        if (a.loader != null) return a.notify("Wait until the picture has been opened", .{});
        const d = a.doc orelse return;
        const frame = d.edit.geometry;
        const unfit: settings.Set = if (what.from) |from| d.unfit(&d.edit, from, what.parts) else .empty;
        d.apply(a.io, what) catch return a.notify("Not enough memory", .{});
        a.afterReplacing(frame);
        if (what.add) {
            a.other_paper = false;
            a.notify("This is version {d} now", .{d.version().number});
        } else if (unfit.count() > 0) {
            const from = what.from.?;
            const kind = if (from.medium != d.edit.medium) modes.of(from.medium).pictures else switch (from.source.sensor) {
                .color => "a color sensor",
                .mono => "a monochrome sensor",
                .scan => "a scanner",
                .finished => "an ordinary TIFF",
            };
            if (unfit.eql(what.parts)) a.notify("What is in {s} only suits {s}", .{ name, kind }) //
            else a.notify("{s} {s}, except what only suits {s}", .{ if (pasted) "Pasted from" else "Applied", name, kind });
        } else if (pasted) a.notify("Pasted from {s}", .{name}) else a.notify("Applied {s}", .{name});
        a.commit();
    }

    // ---- presets and versions

    fn savePreset(a: *App, clip: *clipboard.Clip, name: masks.Name) !void {
        clip.name = try clip.arena.allocator().dupe(u8, name.slice());
        try a.presets.add(clip);
    }

    /// Have the preset of this name applied, or the default one without a name.
    fn applyPreset(a: *App, name: []const u8, new: bool) void {
        if (name.len == 0) return a.change(.{ .base = .fresh, .add = new, .name = if (new) .of("Default") else .{} }, "Default", false);
        const clip = a.presets.list.items[a.presets.find(name) orelse return];
        a.change(.{ .base = if (new) .fresh else .current, .from = &clip.edit, .parts = clip.parts, .add = new, .name = .of(clip.name) }, clip.name, false);
    }

    /// Pictures without saved edits look like this from now on, the open one
    /// included. Null for the factory settings.
    fn changeDefault(a: *App, clip: ?*clipboard.Clip) void {
        a.start.setPreset(clip, if (clip) |p| Presets.stamp(p) else 0);
        a.browser.startChanged();
        const d = a.doc orelse return;
        const frame = d.edit.geometry;
        if (d.restart(&a.start)) a.afterReplacing(frame);
        a.thumb_stale = true;
    }

    fn askPreset(a: *App, name: []const u8) void {
        var title: [200]u8 = undefined;
        const t = std.fmt.bufPrintSentinel(&title, "Delete the preset {s}?", .{name}, 0) catch return;
        a.freePaths(a.pending.paths);
        a.pending = .{ .other = .{ .preset = .of(name) } };
        c.fc_confirm(t.ptr, "Pictures it was used on keep their edits.", "Delete Preset");
    }

    fn deletePreset(a: *App, name: []const u8) void {
        const i = a.presets.find(name) orelse return;
        var why: [512]u8 = undefined;
        if (!a.trash(a.presets.list.items[i].file, &why)) return a.notify("The preset could not be deleted", .{});
        a.notify("Deleted the preset {s}", .{name});
        a.presets.drop(i);
    }

    fn askDefault(a: *App) void {
        a.freePaths(a.pending.paths);
        a.pending = .{ .other = .default };
        c.fc_confirm("Reset the default to factory settings?", "Every picture without saved edits goes back to them. Pictures with saved edits stay as they are.", "Reset Default");
    }

    fn resetDefault(a: *App) void {
        const clip = a.start.preset orelse return;
        var why: [512]u8 = undefined;
        if (!a.trash(clip.file, &why)) return a.notify("The default could not be reset", .{});
        a.changeDefault(null);
        a.notify("Pictures without saved edits now start with the factory settings", .{});
    }

    fn useVersion(a: *App, number: u32) void {
        const d = a.doc orelse return;
        const frame = d.edit.geometry;
        for (d.versions.items, 0..) |v, i| if (v.number == number) {
            d.use(i);
            a.other_paper = false;
            return a.afterReplacing(frame);
        };
    }

    fn askVersion(a: *App) void {
        const d = a.doc orelse return;
        if (d.versions.items.len == 1) return;
        var title: [64]u8 = undefined;
        const t = std.fmt.bufPrintSentinel(&title, "Delete version {d}?", .{d.version().number}, 0) catch return;
        const paths = a.gpa.alloc([:0]u8, 1) catch return;
        paths[0] = a.gpa.dupeSentinel(u8, d.path, 0) catch return a.gpa.free(paths);
        a.freePaths(a.pending.paths);
        a.pending = .{ .paths = paths, .other = .{ .version = d.version().number } };
        c.fc_confirm(t.ptr, "This can’t be undone. The other versions stay.", "Delete Version");
    }

    const Menu = struct {
        arena: std.mem.Allocator,
        items: std.ArrayList(c.FcMenuItem) = .empty,

        fn add(m: *Menu, title: []const u8, cmd: c_int, value: []const u8, group: ?[*:0]const u8, checked: bool) !void {
            try m.items.append(m.arena, .{
                .title = (try m.arena.dupeSentinel(u8, title, 0)).ptr,
                .value = (try m.arena.dupeSentinel(u8, value, 0)).ptr,
                .command = cmd,
                .group = group,
                .checked = checked,
            });
        }
        /// The item added last can't be chosen if `when`.
        fn disable(m: *Menu, when: bool) void {
            m.items.items[m.items.items.len - 1].disabled = when;
        }
        fn separator(m: *Menu) !void {
            try m.items.append(m.arena, std.mem.zeroes(c.FcMenuItem));
        }
        /// Every preset, after the default one if `default`.
        fn presets(m: *Menu, a: *const App, cmd: c_int, group: ?[*:0]const u8, default: bool) !void {
            if (default) try m.add("Default", cmd, "", group, false);
            for (a.presets.list.items) |clip| try m.add(clip.name, cmd, clip.name, group, false);
        }
        fn show(m: *const Menu, at: Rect) void {
            c.fc_popup_menu(m.items.items.ptr, m.items.items.len, at.x0, at.y1 + 4);
        }
    };

    fn showPresetMenu(a: *App, at: Rect) void {
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        a.buildPresetMenu(arena.allocator(), at) catch a.notify("Not enough memory for the menu", .{});
    }

    fn buildPresetMenu(a: *App, arena: std.mem.Allocator, at: Rect) !void {
        var m: Menu = .{ .arena = arena };
        try m.presets(a, c.FC_CMD_PRESET_APPLY, null, true);
        try m.separator();
        try m.add("Save Preset…", c.FC_CMD_PRESET_SAVE, "", null, false);
        if (a.presets.list.items.len > 0) {
            try m.presets(a, c.FC_CMD_PRESET_SAVE, "Replace", false);
            try m.presets(a, c.FC_CMD_PRESET_DELETE, "Delete", false);
        }
        try m.separator();
        try m.add("Save as Default…", c.FC_CMD_DEFAULT_SAVE, "", null, false);
        if (a.start.preset != null) try m.add("Reset Default to Factory Settings…", c.FC_CMD_DEFAULT_RESET, "", null, false);
        m.show(at);
    }

    fn showVersionMenu(a: *App, at: Rect) void {
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        a.buildVersionMenu(arena.allocator(), at) catch a.notify("Not enough memory for the menu", .{});
    }

    fn buildVersionMenu(a: *App, arena: std.mem.Allocator, at: Rect) !void {
        const d = a.doc orelse return;
        var m: Menu = .{ .arena = arena };
        for (d.versions.items, 0..) |*v, i| {
            const name = v.name.slice();
            const title = try std.fmt.allocPrint(arena, "Version {d}{s}{s}", .{ v.number, if (name.len > 0) " · " else "", name });
            try m.add(title, c.FC_CMD_VERSION_USE, try std.fmt.allocPrint(arena, "{d}", .{v.number}), null, i == d.current);
        }
        try m.separator();
        try m.add("New Version from This One", c.FC_CMD_VERSION_NEW, "", null, false);
        try m.presets(a, c.FC_CMD_PRESET_VERSION, "New Version from Preset", true);
        if (d.versions.items.len > 1) {
            try m.separator();
            try m.add(try std.fmt.allocPrint(arena, "Delete Version {d}…", .{d.version().number}), c.FC_CMD_VERSION_DELETE, "", null, false);
        }
        m.show(at);
    }

    /// Which version is used, and the presets.
    fn versionButtons(a: *App, r: Rect) void {
        const d = a.doc orelse return;
        var buf: [32]u8 = undefined;
        const version = std.fmt.bufPrint(&buf, "Version {d} ▾", .{d.version().number}) catch "Version ▾";
        const wide = r.width() > 240; // the loupe has no room for more
        const three = Column.cells(r, 3);
        const cells = if (wide) three[0..2].* else Column.cells(r, 2);
        a.ui.explain(cells[0], "Version");
        if (a.ui.button(cells[0], version, .{})) a.showVersionMenu(cells[0]);
        if (a.ui.button(cells[1], "Presets ▾", .{})) a.showPresetMenu(cells[1]);
        if (wide and a.ui.button(three[2], "Metadata…", .{})) a.command(c.FC_CMD_INFO);
    }

    // ---- what is written in the original file

    /// For the picture a command is aimed at, or else the current one.
    fn openInspector(a: *App) void {
        var buf: [4096]u8 = undefined;
        const now = a.currentPath(&buf);
        a.inspect_key = pathKey(now);
        a.inspectFile(if (a.aim.len > 0) a.aim else now orelse return, true);
    }

    /// Let the window show the picture that is now the current one. Before drawing.
    pub fn followInspector(a: *App) void {
        if (!c.fc_inspector_open()) return;
        var buf: [4096]u8 = undefined;
        const now = a.currentPath(&buf) orelse return;
        if (a.inspect_key == pathKey(now)) return;
        a.inspect_key = pathKey(now);
        a.inspectFile(now, false);
    }

    fn pathKey(path: ?[]const u8) u64 {
        return std.hash.Wyhash.hash(0, path orelse "");
    }

    fn currentPath(a: *const App, buf: []u8) ?[]const u8 {
        if (!a.inGrid()) return (a.doc orelse return null).path;
        const i = a.browser.current() orelse return null;
        return if (a.browser.listing.?.items[i].folder) null else a.browser.pathOf(i, buf);
    }

    fn inspectFile(a: *App, path: []const u8, front: bool) void {
        if (a.inspect_next) |p| a.gpa.free(p);
        a.inspect_next = null;
        a.inspect_shown = pathKey(path);
        if (a.inspected) |old| old.destroy(a.gpa);
        a.inspected = null;
        var full: [4096]u8 = undefined;
        const name = std.fmt.bufPrintSentinel(&full, "{s}", .{path}, 0) catch return;
        var modified: i64 = 0;
        var size: u64 = 0;
        var offline = false;
        // Only opening a picture downloads it.
        if (c.fc_file_info(name.ptr, &modified, &size, &offline) and offline) return a.showInspector(path, &.{}, "This file is only in the cloud. Open the picture to download it.", front);
        a.showInspector(path, &.{}, "Reading…", front);
        if (a.reading != null) { // finish this one, then take the latest
            a.inspect_next = a.gpa.dupe(u8, path) catch null;
            return;
        }
        a.reading = inspect.Reading.start(a.gpa, path) catch return a.showInspector(path, &.{}, "Not enough memory", false);
    }

    fn finishReading(a: *App, r: *inspect.Reading) void {
        a.reading = null;
        if (a.inspect_next) |path| {
            a.inspect_next = null;
            defer a.gpa.free(path);
            r.destroy(a.gpa);
            return a.inspectFile(path, false);
        }
        // Closed meanwhile, which showing it would undo, or on to a file that isn't read.
        if (!c.fc_inspector_open() or a.inspect_shown != pathKey(r.path)) return r.destroy(a.gpa);
        a.inspected = r;
        if (r.rows) |rows| a.showInspector(r.path, rows, "", false) else |_| a.showInspector(r.path, &.{}, "The metadata of this file can’t be read", false);
    }

    fn showInspector(a: *App, path: []const u8, rows: []const inspect.Row, note: [:0]const u8, front: bool) void {
        var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const title = std.fmt.allocPrintSentinel(arena, "RAW Metadata · {s}", .{std.fs.path.basename(path)}, 0) catch return;
        const list = arena.alloc(c.FcInspectorRow, rows.len) catch return;
        for (rows, list) |r, *out| out.* = .{ .group = r.group.ptr, .name = r.name.ptr, .value = r.value.ptr };
        c.fc_show_inspector(title.ptr, list.ptr, list.len, note.ptr, front);
    }

    /// What was read last, for scripts.
    pub fn inspectorRows(a: *const App) []const inspect.Row {
        return (a.inspected orelse return &.{}).rows catch &.{};
    }

    // ---- metadata window

    fn openInfo(a: *App) void {
        if (a.info != null) return c.fc_attend_fields();
        if (a.loader != null) return a.notify("Wait until the picture has been opened", .{});
        a.info = (a.doc orelse return).edit.info;
        a.showInfo();
        a.suggestAll();
    }

    /// For what is selected in the grid, or the picture a command is aimed at.
    fn openInfoFor(a: *App) void {
        if (a.info != null) return c.fc_attend_fields();
        if (a.loader != null) return a.notify("Wait until the picture has been opened", .{});
        if (a.pasting != null or a.batch != null or a.exporting != null) return a.notify("Wait until the files have been read or written", .{});
        // What the files say is what is shown.
        a.save();
        const paths = a.targets() catch return a.notify("Not enough memory", .{});
        if (paths.len == 0) return a.freePaths(paths);
        var common: metadata.Common = .of(a.infoOf(paths[0]));
        for (paths[1..]) |path| common.add(&a.infoOf(path));
        a.info = common.values;
        a.info_for = .{ .paths = paths, .was = common, .mixed = common.mixed };
        a.showInfo();
        a.suggestAll();
    }

    /// The metadata of a picture that need not be open.
    fn infoOf(a: *App, path: []const u8) Metadata {
        if (a.doc) |d| if (std.mem.eql(u8, d.path, path)) return d.edit.info;
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        if (sidecar.peek(arena.allocator(), a.io, path)) |saved| if (saved.edit()) |e| return e.info;
        // It starts with that of the default settings.
        var filled: metadata.Filled = .{};
        if (a.start.preset) |p| {
            filled.values = p.edit.info;
            for (std.enums.values(metadata.Field)) |f| if (settings.includes(p.parts, "info", @tagName(f))) filled.fields.insert(f);
        }
        var out: Metadata = .{};
        filled.put(&out);
        return out;
    }

    pub fn fillsInSeveral(a: *const App) bool {
        return a.info_for != null;
    }

    fn suggestAll(a: *App) void {
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        for (std.enums.values(metadata.Field)) |f| a.suggest(arena.allocator(), f) catch {};
    }

    /// Whether a command has to wait for the metadata window.
    fn waitsForInfo(a: *const App, cmd: c_int) bool {
        return a.info != null and switch (cmd) {
            c.FC_CMD_INFO, c.FC_CMD_INFO_RAW, c.FC_CMD_INFO_LENS, c.FC_CMD_INSPECT, c.FC_CMD_FIT, c.FC_CMD_ACTUAL, c.FC_CMD_ZOOM_IN, c.FC_CMD_ZOOM_OUT, c.FC_CMD_PROOF, c.FC_CMD_CLIPPING, c.FC_CMD_ZONES => false,
            else => true,
        };
    }

    /// Make the window say what is in `info`.
    fn showInfo(a: *App) void {
        const now = a.info orelse return;
        var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const fields = std.enums.values(metadata.Field);
        var list: [fields.len]c.FcField = undefined;
        for (fields, &list) |f, *out| {
            const i = f.info();
            var buf: [64]u8 = undefined;
            out.* = .{
                .label = i.label.ptr,
                .hint = if (a.info_for) |s|
                    (s.hint(arena, f) catch return).ptr
                else if (i.hint.len == 0) "" else (std.fmt.allocPrintSentinel(arena, "e.g. {s}", .{i.hint}, 0) catch return).ptr,
                .group = if (i.group) |g| g.ptr else null,
                .value = (arena.dupeSentinel(u8, now.get(f, &buf), 0) catch return).ptr,
                .kind = @backingInt(i.kind),
                .mixed = if (a.info_for) |s| s.mixed.contains(f) else false,
                .changed = if (a.info_for) |s| s.filled.contains(f) else if (a.doc) |d| !metadata.Common.of(d.edit.info).isKept(&now, f) else false,
            };
            // Unknown is a choice as well.
            if (out.mixed) out.value = "";
        }
        if (a.info_for) |s| {
            const title = (if (s.paths.len == 1)
                std.fmt.allocPrintSentinel(arena, "Metadata · {s}", .{std.fs.path.basename(s.paths[0])}, 0)
            else
                std.fmt.allocPrintSentinel(arena, "Metadata · {d} pictures", .{s.paths.len}, 0)) catch return;
            const why = "Only for the open picture, in Loupe or Edit";
            const off = [_]c.FcFieldsButton{
                .{ .title = "Copy from RAW", .help = why, .command = c.FC_CMD_INFO_RAW, .enabled = false },
                .{ .title = "Copy from Taking lens", .help = why, .command = c.FC_CMD_INFO_LENS, .enabled = false },
            };
            c.fc_show_fields(title.ptr, &list, list.len, &off, off.len);
            return a.suggest(arena, .camera) catch {};
        }
        const d = a.doc orelse return;
        const title = std.fmt.allocPrintSentinel(arena, "Metadata · {s}", .{std.fs.path.basename(d.path)}, 0) catch return;
        const chosen = if (modes.of(d.edit.medium).has(.original)) d.edit.original.path.len else d.edit.lens.path.len;
        const lens = a.takingLens(d);
        const about_lens = if (lens) |p|
            std.fmt.allocPrintSentinel(arena, "Fills in the lens, and its maker and focal length if known: {s}", .{p.header.lensName()}, 0) catch return
        else if (chosen > 0) "The file of the profile in Taking lens was not found" else "Choose a lens profile in Taking lens first";
        const buttons = [_]c.FcFieldsButton{
            .{ .title = "Copy from RAW", .help = "Fills in what the camera wrote into the file, if it isn’t a copy of film", .command = c.FC_CMD_INFO_RAW, .enabled = true },
            .{ .title = "Copy from Taking lens", .help = about_lens.ptr, .command = c.FC_CMD_INFO_LENS, .enabled = lens != null },
        };
        c.fc_show_fields(title.ptr, &list, list.len, &buttons, buttons.len);
        a.suggest(arena, .camera) catch {}; // they depend on the maker
    }

    /// The profile chosen for the lens that took the picture, if it is still there
    /// and says what lens that is.
    fn takingLens(a: *App, d: *const Document) ?*const lcp.Profile {
        const film = modes.of(d.edit.medium).has(.original);
        const path = if (film) d.edit.original.path.slice() else d.edit.lens.path.slice();
        if (path.len == 0) return null;
        const p = a.profileAt(if (film) .original else .scan, path) orelse return null;
        return if (p.header.lensName().len > 0) p else null;
    }

    fn suggest(a: *App, arena: std.mem.Allocator, f: metadata.Field) !void {
        switch (f.info().kind) {
            .suggest, .choice, .pick => {},
            .line, .paragraph, .place => return,
        }
        const list = try a.suggestions(arena, f);
        c.fc_suggest(@backingInt(f), list.ptr, list.len);
    }

    /// What was used before comes first, then what the default settings and
    /// the presets fill in, then what is known anyway.
    pub fn suggestions(a: *const App, arena: std.mem.Allocator, f: metadata.Field) ![]const [*:0]const u8 {
        var list: std.ArrayList([*:0]const u8) = .empty;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (a.recent.items.items) |it| if (it.field == f and !(try seen.getOrPut(arena, it.text)).found_existing) try list.append(arena, it.text.ptr);
        if (f.info().kind == .suggest) {
            const default: []const *clipboard.Clip = if (a.start.preset) |*p| p[0..1] else &.{};
            for ([_][]const *clipboard.Clip{ default, a.presets.list.items }) |clips| for (clips) |clip| {
                if (!settings.includes(clip.parts, "info", @tagName(f))) continue;
                var buf: [64]u8 = undefined;
                const text = clip.edit.info.get(f, &buf);
                if (text.len == 0 or seen.contains(text)) continue;
                const own = try arena.dupeSentinel(u8, text, 0);
                try seen.put(arena, own, {});
                try list.append(arena, own.ptr);
            };
        }
        const known: []const [:0]const u8 = switch (f) {
            .camera_make => &cameras.makers,
            .lens_make => &metadata.lens_makers,
            .film => &metadata.films,
            .developer => &metadata.developers,
            .shutter => &metadata.shutters,
            .aperture => &metadata.apertures,
            .status => &metadata.statuses,
            else => &.{},
        };
        for (known) |s| if (!(try seen.getOrPut(arena, s)).found_existing) try list.append(arena, s.ptr);
        if (f == .camera) {
            const info: metadata.Metadata = a.info orelse if (a.doc) |d| d.edit.info else .{};
            const maker = info.camera_make.slice();
            // Models alone say little without their maker.
            if (maker.len > 0) {
                for (cameras.of(maker)) |s| if (!(try seen.getOrPut(arena, s)).found_existing) try list.append(arena, (try arena.dupeSentinel(u8, s, 0)).ptr);
            } else for (cameras.models) |m| for (m[1]) |s| {
                const name = try cameras.fullName(arena, m[0], s);
                if (!(try seen.getOrPut(arena, name)).found_existing) try list.append(arena, name.ptr);
            };
        }
        if (f == .lens) if (a.library) |l| {
            var names: std.ArrayList([]const u8) = .empty;
            for (l.items) |*item| {
                const name = item.lensName();
                // Phones and tablets, of which there are many.
                if (std.mem.find(u8, name, " camera ") != null) continue;
                if (name.len > 0 and !(try seen.getOrPut(arena, name)).found_existing) try names.append(arena, name);
            }
            std.mem.sort([]const u8, names.items, {}, natural.lessThan);
            for (names.items) |name| try list.append(arena, (try arena.dupeSentinel(u8, name, 0)).ptr);
        };
        return list.items;
    }

    /// A field of the window was filled in. False if it makes no sense. Without
    /// the window, the picture is changed at once.
    pub fn fillIn(a: *App, f: metadata.Field, text: []const u8) bool {
        const at_once = a.info == null;
        if (at_once) a.info = (a.doc orelse return false).edit.info;
        a.notice[0] = 0;
        if (a.info_for) |*s| if (f == .frame) if (metadata.Count.parse(std.mem.trim(u8, text, " "))) |count| {
            var buf: [32]u8 = undefined;
            const last = count.number(s.paths.len - 1, &buf);
            if (last == null or last.?.len > 16) {
                a.notify("There are {d} pictures, too many to count from {s}", .{ s.paths.len, text });
                return false;
            }
        };
        const ok = a.info.?.set(f, text);
        if (!ok) a.notify("{s}: '{s}' is not understood{s}{s}", .{ f.info().label, text, if (f.info().hint.len > 0) ", try " else "", f.info().hint });
        if (ok) if (a.info_for) |*s| {
            s.filled.setPresent(f, !s.was.isKept(&a.info.?, f));
            s.mixed.remove(f);
        };
        if (at_once) a.finishInfo(ok) else a.showInfo();
        return ok;
    }

    /// Keep a field of the window as it was after all.
    pub fn takeBack(a: *App, f: metadata.Field) void {
        const now = if (a.info) |*i| i else return;
        a.notice[0] = 0;
        if (a.info_for) |*s| {
            s.was.restore(now, f);
            s.filled.remove(f);
            s.mixed.setPresent(f, s.was.mixed.contains(f));
        } else metadata.Common.of((a.doc orelse return).edit.info).restore(now, f);
        a.showInfo();
    }

    /// The window was closed, with OK or not.
    pub fn finishInfo(a: *App, ok: bool) void {
        const new = a.info orelse return;
        a.info = null;
        if (a.info_for) |s| {
            a.info_for = null;
            defer a.freePaths(s.paths);
            if (!ok or s.filled.count() == 0) return;
            const filled: metadata.Filled = .{ .values = new, .fields = s.filled };
            a.changeThese(s.paths, .{ .info = &filled }, "the metadata", false);
            return a.keepRecent(&new, s.filled);
        }
        const d = a.doc orelse return;
        if (!ok) return;
        a.notice[0] = 0;
        const old = d.edit.info;
        d.edit.info = new;
        // Profiles depend on what the lens was set to.
        if (new.setsLens(&old)) d.settleOriginal(a.io, &d.edit, false);
        a.commit();
        var changed: std.EnumSet(metadata.Field) = .empty;
        for (std.enums.values(metadata.Field)) |f| {
            var buf: [2][64]u8 = undefined;
            if (!std.mem.eql(u8, new.get(f, &buf[0]), old.get(f, &buf[1]))) changed.insert(f);
        }
        a.keepRecent(&new, changed);
    }

    /// Suggest what was filled in from now on.
    fn keepRecent(a: *App, new: *const Metadata, fields: std.EnumSet(metadata.Field)) void {
        var it = fields.iterator();
        while (it.next()) |f| {
            var buf: [64]u8 = undefined;
            if (f.info().kind == .suggest) a.recent.add(f, new.get(f, &buf)) catch return;
        }
        const text = a.recent.format(a.gpa) catch return;
        defer a.gpa.free(text);
        c.fc_set_setting("recent", text.ptr);
    }

    pub fn loadRecent(a: *App) void {
        const buf = a.gpa.alloc(u8, 128 * 1024) catch return;
        defer a.gpa.free(buf);
        buf[0] = 0;
        c.fc_get_setting("recent", buf.ptr, buf.len);
        a.recent.parse(std.mem.sliceTo(buf, 0)) catch {};
    }

    /// The open picture has other settings all at once.
    fn afterReplacing(a: *App, before: geo.Geometry) void {
        a.setTool(.view);
        a.mask = null;
        a.renaming = null;
        if (!std.meta.eql(before, a.doc.?.edit.geometry)) a.fitBoth();
    }

    pub fn changeAll(a: *App, what: Change, name: []const u8, pasted: bool) void {
        if (a.pasting != null or a.batch != null or a.exporting != null) return a.notify("Wait until the files have been read or written", .{});
        const paths = a.targets() catch return;
        defer a.freePaths(paths);
        a.changeThese(paths, what, name, pasted);
    }

    fn changeThese(a: *App, paths: []const [:0]u8, what: Change, name: []const u8, pasted: bool) void {
        if (paths.len == 0) return;
        a.pasting = Paste.create(a.gpa, a.io, what, name, pasted, paths, &a.start) catch return a.notify("Not enough memory", .{});
        a.notice[0] = 0;
        a.advancePaste();
    }

    fn advancePaste(a: *App) void {
        const p = a.pasting orelse return;
        // A picture being opened may have read its old edits already.
        if (a.loader != null) return;
        const at = p.at;
        const finished = p.advance(a.doc);
        if (p.at != at) a.browser.refresh();
        if (!finished) return;
        a.pasting = null;
        const undo = if (a.inGrid()) "Cmd Z to undo" else "Cmd Z in the grid to undo";
        if (p.rolling) |r| if (r.judging) |frames| return a.showJudgement(p, frames);
        if (p.rolling) |r| if (r.bending != null) {
            const f = r.bend orelse {
                a.notify("{s}", .{if (p.cancel) "Stopped measuring" else "Too few long straight lines in these pictures to go by. Add more from the same lens"});
                return p.destroy();
            };
            if (p.failed == 0 and !p.cancel) {
                var left: [96]u8 = undefined;
                const others = if (r.left > 0) std.fmt.bufPrint(&left, " · {d} left alone, with another lens profile or unreadable", .{r.left}) catch "" else "";
                a.notify("Set Distortion to {s}{d:.1}%, give or take {d:.1}, in {d} {s}, by the lines in {d}{s} · {s}", .{ if (f.bend < 0) "−" else "+", @abs(f.bend) * 100, @max(0.1, f.spread * 100), p.done.items.len, if (p.done.items.len == 1) "picture" else "pictures", f.pictures, others, undo });
                return a.keepPasted(p);
            }
        };
        if (p.rolling) |r| if (r.bending == null) {
            if (r.found == null and r.found_colors == null) {
                a.notify("{s}", .{if (p.cancel) "Stopped measuring" else "Fewer than two of these are negatives with film to measure, both in monochrome or both in color"});
                return p.destroy();
            }
            if (p.failed == 0 and !p.cancel) {
                var left: [96]u8 = undefined;
                const others = if (r.left > 0) std.fmt.bufPrint(&left, " · {d} left alone, without film to measure", .{r.left}) catch "" else "";
                if (r.found_colors != null) {
                    a.notify("Gave {d} pictures the film base{s} balance of the roll{s} · {s}", .{ p.done.items.len, if (r.range) ", range, and" else " and", others, undo });
                } else if (r.range) {
                    a.notify("Gave {d} pictures the film base and range of the roll, {d:.2} D{s} · {s}", .{ p.done.items.len, r.found.?.range, others, undo });
                } else a.notify("Gave {d} pictures the film base of the roll{s} · {s}", .{ p.done.items.len, others, undo });
                return a.keepPasted(p);
            }
        };
        if (p.failed > 0) {
            a.notify("Changed {d} of {d}. {d} could not be changed, the first was {s}", .{ p.done.items.len, p.paths.len, p.failed, std.fs.path.basename(p.paths[p.first_failed]) });
        } else if (p.done.items.len < p.paths.len) {
            a.notify("Stopped after {d} of {d} · {s}", .{ p.done.items.len, p.paths.len, undo });
        } else if (p.change.add) {
            a.notify("Started a new version of {d} {s} · {s}", .{ p.done.items.len, if (p.done.items.len == 1) "picture" else "pictures", undo });
        } else if (p.partly > 0) {
            a.notify("{s} {s} to {d} {s}. {d} kept what depends on the sensor or scanner, which is of another kind · {s}", .{ if (p.pasted) "Pasted from" else "Applied", p.name, p.done.items.len, if (p.done.items.len == 1) "picture" else "pictures", p.partly, undo });
        } else a.notify("{s} {s} to {d} {s} · {s}", .{ if (p.pasted) "Pasted from" else "Applied", p.name, p.done.items.len, if (p.done.items.len == 1) "picture" else "pictures", undo });
        a.keepPasted(p);
    }

    /// For Cmd Z in the grid.
    fn keepPasted(a: *App, p: *Paste) void {
        if (p.done.items.len == 0) return p.destroy();
        if (a.pasted) |old| old.destroy();
        a.pasted = p;
    }

    fn undoPaste(a: *App) void {
        if (a.loader != null) return a.notify("Wait until the picture has been opened", .{});
        const p = a.pasted orelse return;
        a.pasted = null;
        defer p.destroy();
        // Unsaved changes would not be noticed.
        a.save();
        const kept = p.undo(a.doc);
        if (kept > 0) {
            a.notify("Undone, except on {d} changed since", .{kept});
        } else a.notify("Undone", .{});
        a.browser.refresh();
    }

    /// The process is about to end.
    pub fn quit(a: *App) void {
        a.finishMend();
        a.save();
        a.storeThumb();
        a.finishExport();
        a.stopBatch();
    }

    /// Finishes the picture being written, and no more.
    fn stopBatch(a: *App) void {
        if (a.batch) |b| b.stop();
        a.finishBatch();
    }

    pub fn deinit(a: *App) void {
        if (a.color_proof) |t| a.gpa.destroy(t);
        if (a.traces) |t| a.gpa.destroy(t);
        a.finishExport();
        a.stopBatch();
        if (a.asked) |x| a.forgetAsked(x);
        if (a.pasting) |p| p.destroy();
        if (a.pasted) |p| p.destroy();
        if (a.form) |f| f.clip.destroy();
        if (a.copied) |clip| clip.destroy();
        a.freePaths(a.pending.paths);
        a.freePaths(a.to_export);
        if (a.info_for) |s| a.freePaths(s.paths);
        if (a.reading) |r| r.destroy(a.gpa);
        if (a.inspected) |r| r.destroy(a.gpa);
        if (a.inspect_next) |p| a.gpa.free(p);
        a.recent.deinit();
        a.finishMend();
        a.stopFog();
        a.forgetDust();
        if (a.measuring) |j| j.destroy();
        for (a.papers.items) |p| a.gpa.free(p);
        a.papers.deinit(a.gpa);
        for (a.flats.items) |f| a.gpa.free(f);
        a.flats.deinit(a.gpa);
        a.waitForScan();
        a.print.deinit();
        while (a.loader != null) {
            a.loader.?.join();
            a.loader = null;
            if (a.load_result) |d| d.close();
            if (a.load_path) |p| a.gpa.free(p);
        }
        // Only now is nothing opening pictures, and so using the profiles.
        a.browser.deinit();
        a.forgetProfile();
        a.start.deinit();
        a.presets.deinit();
        if (a.library) |l| l.destroy();
        a.gpa.free(a.lens_folders);
        if (a.next_path) |p| a.gpa.free(p);
        a.raster.deinit();
        a.gpa.free(a.strip_tables);
        a.layers.deinit();
        a.color_layers.deinit();
        a.export_presets.deinit();
        a.stroke.deinit(a.gpa);
        a.stroke_levels.deinit(a.gpa);
        a.stopNoise();
        a.forgetParts();
        if (a.doc) |d| d.close();
        camera_profile.close();
        a.ui.deinit();
    }

    // ---- input -------------------------------------------------------------

    pub fn event(a: *App, e: c.FcEvent) void {
        const was = a.enter(e.second);
        defer a.leave(was);
        const u = &a.ui;
        if (a.info != null and (e.type == c.FC_EVENT_DOWN or e.type == c.FC_EVENT_MENU or e.type == c.FC_EVENT_KEY)) return c.fc_attend_fields();
        var in: ui_mod.Input = .{
            .shift = e.mods & c.FC_MOD_SHIFT != 0,
            .cmd = e.mods & c.FC_MOD_CMD != 0,
            .alt = e.mods & c.FC_MOD_ALT != 0,
        };
        a.cmd_held = in.cmd;
        a.event_at = if (e.at > 0) @intFromFloat(e.at * 1000) else a.milliseconds();
        // Full effect short of the hardest press, which nobody keeps up.
        a.pen = if (e.pen) .{ .level = @intFromFloat(@round(std.math.clamp(e.pressure / 0.8, 0, 1) * 255)), .eraser = e.eraser } else null;
        // What is done next may depend on the repairs.
        if (e.type == c.FC_EVENT_DOWN or e.type == c.FC_EVENT_KEY) {
            a.endPanelTurn();
            a.finishMend();
        }
        var p: Vec = .{ .x = e.x, .y = e.y };
        if (a.pointer) |now| switch (e.type) {
            c.FC_EVENT_KEY, c.FC_EVENT_KEY_UP, c.FC_EVENT_LEAVE => p = now, // wherever the mouse is
            else => a.pointer = p,
        };
        if (u.down) in.delta = .{ .x = p.x - u.mouse.x, .y = p.y - u.mouse.y };
        u.mouse = p;
        if (a.show_keys and (e.type == c.FC_EVENT_DOWN or e.type == c.FC_EVENT_MENU)) {
            if (a.bare or !a.keys.click(p)) a.show_keys = false;
            return;
        }
        if (a.scope_menu and (e.type == c.FC_EVENT_DOWN or e.type == c.FC_EVENT_MENU) and (a.bare or !a.scopeMenuAt().contains(p))) {
            a.scope_menu = false;
            // The button that opened it would do so again.
            if (!a.bare and scopeCells(a.scope_row).menu.contains(p)) return;
        }
        switch (e.type) {
            c.FC_EVENT_DOWN => {
                u.down = true;
                in.pressed = true;
                in.clicks = e.clicks;
                in.delta = .{ .x = 0, .y = 0 };
            },
            c.FC_EVENT_UP => {
                u.down = false;
                in.released = true;
            },
            c.FC_EVENT_SCROLL => in.scroll = .{ .x = e.dx, .y = e.dy },
            c.FC_EVENT_MAGNIFY => in.magnify = e.magnify,
            c.FC_EVENT_MENU => in.menu = !u.down,
            c.FC_EVENT_KEY => if (!in.cmd) a.key(e.key, in.shift),
            c.FC_EVENT_KEY_UP => switch (e.key) {
                '\\' => a.compare = false,
                c.FC_KEY_SPACE => a.space = false,
                else => {},
            },
            c.FC_EVENT_LEAVE => if (!u.down and a.pointer == null) {
                u.mouse = .{ .x = -1, .y = -1 };
            },
            else => {},
        }
        if (in.pressed and a.exporting == null) a.notice[0] = 0;
        a.layout(in);
        // Moving the mouse is not the end of a turn on the color panel.
        if (!u.down and a.panel_turn == null) a.commit();
        a.pollFog();
    }

    // ---- the color panel

    /// From the first movement of a knob or ring until it rests, which is one
    /// step to undo.
    /// A movement of a ball that begins to change something, and one that
    /// begins to tone a picture without any color, which shouldn't happen by
    /// touching it. Slow rolls get to about 40,000.
    const ball_starts = 10_000;
    const toning_starts = 80_000;

    const PanelTurn = struct {
        dial: color_panel.Dial,
        shift: dials.Shift,
        mask: ?usize,
        /// As it was when the turn began, so that going back and forth changes
        /// nothing.
        frame: geo.Geometry,
        pace: color_panel.Pace = .{},
        /// In milliseconds: the last movement, and when a redraw is due that
        /// sees whether it was.
        last: i64 = 0,
        look: i64 = 0,

        const rest = 500;
    };

    /// `listens` is whether the window is in front, with nothing else in it that
    /// waits for an answer. Otherwise nothing is done, now or later.
    pub fn panelEvent(a: *App, e: color_panel.Event, listens: bool) void {
        const ready = listens and a.doc != null and a.form == null and a.info == null and !a.show_keys;
        const free = ready and !a.ui.down;
        switch (e.what) {
            .buttons => |now| {
                const pressed = now & ~a.panel_held;
                const released = a.panel_held & ~now;
                a.panel_held = now;
                if (released & color_panel.Button.select.bit() != 0) a.panelSelect(false);
                if (released & color_panel.Button.wipe_still.bit() != 0) a.endWipe();
                for (std.enums.values(color_panel.Button)) |b| if (free and pressed & b.bit() != 0) a.panelPress(b);
            },
            .turn => |t| if (free and a.page == .edit and a.loader == null) a.panelTurn(t.dial, t.by, e.at),
            .roll => |r| if ((free or ready and a.selecting) and a.page == .edit and a.loader == null) a.panelRoll(r.dial, r.x, r.y, e.at),
        }
        c.fc_request_redraw();
    }

    /// The lights that show whether something is on, however that came about.
    pub fn panelLights(a: *const App) color_panel.Lights {
        if (a.page != .edit or a.doc == null) return .{};
        const mask = a.panelMask() != null;
        return .{
            .bypass = a.bypassed,
            .user = a.proofing,
            .disable = a.isHidden(a.panelEye()),
            .play_still = a.split,
            .wipe_still = a.wipe != null,
            .offset = a.offset,
            .cursor = a.pointer != null,
            .h_lite = a.marked() != .none or mask and a.mask_red,
            .shift_up = a.panelShift() == .up,
            .shift_down = a.panelShift() == .down,
        };
    }

    /// What DISABLE is for.
    fn panelEye(a: *const App) Eye {
        return if (a.panelMask()) |i| .{ .mask = i } else .{ .section = a.panelSection() };
    }

    /// What RESET and DISABLE are for.
    fn panelSection(a: *const App) Section {
        return if (a.doc == null or suits(a.doc.?, .grade)) .grade else .source;
    }

    fn panelShift(a: *const App) dials.Shift {
        if (a.panel_held & color_panel.Button.shift_up.bit() != 0) return .up;
        return if (a.panel_held & color_panel.Button.shift_down.bit() != 0) .down else .none;
    }

    /// The mask that the panel is for: the one being worked on. After Esc it is
    /// the picture again.
    fn panelMask(a: *const App) ?usize {
        return if (a.onMask()) a.selectedMask() else null;
    }

    fn panelTarget(a: *App, dial: color_panel.Dial, shift: dials.Shift) dials.Target {
        const e = &a.doc.?.edit;
        return dials.target(dial, shift, e, if (a.panelMask()) |i| &e.masks.items[i].grade else null, if (a.offset) a.doc.?.origin() else null);
    }

    fn panelPress(a: *App, b: color_panel.Button) void {
        const shift = a.panelShift();
        // The two keys that lead to the grid also lead back.
        if (shift == .down and (b == .play_still or b == .viewer)) {
            a.notice[0] = 0;
            if (a.page == .edit) a.setPage(.grid) else if (a.page == .grid) a.setPage(.edit);
            return;
        }
        if (a.page != .edit) return;
        // Going on to another picture doesn't have to wait for the last one.
        switch (b) {
            .prev_clip, .next_clip, .prev_frame, .next_frame => {
                const on = b == .next_clip or b == .next_frame;
                if (shift != .up) return a.panelStep(on, shift == .down);
                if (b == .prev_frame or b == .next_frame) return a.notify("Does nothing together with Shift", .{});
            },
            else => {},
        }
        if (a.loader != null) return;
        const i = @backingInt(b);
        if (i < color_panel.Dial.knobs) return a.panelReset(@fromBackingInt(i));
        a.endPanelTurn();
        // Where Shift gives a key another meaning, that is below.
        const shifted = switch (b) {
            .shift_up, .shift_down, .reset_lift, .reset_gamma, .reset_gain => true,
            .prev_clip, .next_clip, .loop, .h_lite, .viewer, .paste, .add_node, .add_window => shift != .down,
            .prev_node, .next_node => shift != .up,
            .delete, .reset => true,
            else => false,
        };
        if (shift != .none and !shifted) return a.notify("Does nothing together with Shift", .{});
        switch (b) {
            .shift_up, .shift_down => {},
            .auto_color => {
                a.command(c.FC_CMD_AUTO);
                a.notify("Measured film base and range", .{});
            },
            .copy => a.panelCopy(),
            .paste => if (shift == .up) a.showPresetMenu(rect(a.viewer().x0 + 12, toolbar_h + 8, 90, 0)) else a.command(c.FC_CMD_PASTE),
            .delete => if (shift != .down) a.panelDelete() else if (a.commandEnabled(c.FC_CMD_VERSION_DELETE)) a.command(c.FC_CMD_VERSION_DELETE) else a.notify("The only version can’t be deleted", .{}),
            .reset => a.panelResetTools(shift),
            .bypass => {
                a.bypassed = !a.bypassed;
                a.notify("{s}", .{if (a.bypassed) "Before editing" else "As edited"});
            },
            .disable => {
                const eye = a.panelEye();
                const off = !a.isHidden(eye);
                a.setHidden(eye, off);
                var buf: [80]u8 = undefined;
                const name = switch (eye) {
                    .mask => |m| maskName(&a.doc.?.edit.masks, m, &buf),
                    .section => |s| s.titleFor(a.doc.?.edit.medium),
                    .mask_tool => unreachable, // it has no key
                    .look => |l| l.title(),
                };
                a.notify("{s} {s}", .{ name, if (off) "hidden · exports still use it" else "shown" });
            },
            .loop => if (shift == .up) {
                a.mask_red = !a.mask_red;
                a.notify("{s}", .{if (a.mask_red) "Masks shown in red" else "Masks not shown in red"});
            } else {
                a.cycleStrip();
                a.notify("Test strip {s}", .{if (a.tool != .strip) "off" else if (a.strip.turned(a.rectToScreen(a.shown(a.doc.?).geometry.crop)) == .vertical) "with upright bands" else "with level bands"});
            },
            .play_still => {
                a.command(c.FC_CMD_SPLIT);
                a.notify("Compare {s}", .{if (a.split) "on" else "off"});
            },
            .h_lite => {
                // Lit, it goes out, whatever is marked.
                if (shift == .up) a.command(c.FC_CMD_ZONES) else if (a.marked() != .none) {
                    a.marks = .none;
                } else if (a.panelMask() != null) {
                    a.mask_red = !a.mask_red;
                    return a.notify("{s}", .{if (a.mask_red) "Mask shown in red" else "Mask not shown in red"});
                } else a.command(c.FC_CMD_CLIPPING);
                a.notify("{s}", .{switch (a.marked()) {
                    .none => "Nothing marked",
                    .clipping => "Pure black in blue, pure white in red",
                    .zones => "Each zone in its own grey",
                }});
            },
            .offset => {
                a.offset = !a.offset;
                a.notify("{s}", .{if (a.offset) "Rings: film base, range, exposure" else "Rings: lift, gamma, gain"});
            },
            .user => {
                a.command(c.FC_CMD_PROOF);
                a.notify("Proof {s}", .{if (a.proofing) "on" else "off"});
            },
            .grab_still => a.command(c.FC_CMD_COPY_PICTURE),
            .cursor => {
                const v = a.viewer();
                a.pointer = if (a.pointer != null) null else if (v.contains(a.ui.mouse)) a.ui.mouse else v.center();
                if (a.pointer) |p| a.pointTo(p);
                a.notify("{s}", .{if (a.pointer != null) "The right trackball moves the pointer, and Select clicks" else "Pointer off"});
            },
            .select => if (a.pointer != null) a.panelSelect(true) else a.notify("Turn on Cursor first, to have something to click with", .{}),
            .wipe_still => {
                a.wipe = .{ .was = a.split };
                a.bypassed = false;
                if (!a.split) a.command(c.FC_CMD_SPLIT);
                a.notify("Compare · turn the right ring to move the line", .{});
            },
            .viewer => a.command(if (shift == .up) c.FC_CMD_BROWSER else c.FC_CMD_FULLSCREEN),
            .add_keyframe => a.command(c.FC_CMD_VERSION_NEW),
            .add_node => {
                if (a.doc.?.edit.masks.len == masks.most) return a.notify("{d} masks is the most a picture can have", .{masks.most});
                if (shift == .up) {
                    a.newMask(.brush);
                    if (a.placing == .brush) a.notify("Paint the new mask", .{});
                } else {
                    a.newTones();
                    a.commit();
                    a.notify("Click the tone in the picture that the new mask is for", .{});
                }
            },
            .add_window => a.panelWindow(if (shift == .up) .linear else .radial),
            .prev_node, .next_node => a.panelNode(b == .next_node, shift == .down),
            .prev_keyframe, .prev_clip => a.panelVersion(false),
            .next_keyframe, .next_clip => a.panelVersion(true),
            .play_backward, .play_forward, .stop => {
                const now = a.currentRating() orelse 0;
                const new = switch (b) {
                    .play_backward => now -| 1,
                    .play_forward => @min(now + 1, 5),
                    else => 0,
                };
                a.rate(null, new);
                if (new == 0) a.notify("No stars", .{}) else a.notify("{d} of 5 stars", .{new});
            },
            .reset_lift => a.panelResetWheel(.left_ring, .left_ball),
            .reset_gamma => a.panelResetWheel(.middle_ring, .middle_ball),
            .reset_gain => a.panelResetWheel(.right_ring, .right_ball),
            .undo, .redo => {
                a.endPanelTurn();
                const undo = b == .undo;
                const cmd: c_int = if (undo) c.FC_CMD_UNDO else c.FC_CMD_REDO;
                if (!a.commandEnabled(cmd)) return a.notify("Nothing to {s}", .{if (undo) "undo" else "redo"});
                a.command(cmd);
                a.notify("{s}", .{if (undo) "Undone" else "Redone"});
            },
            else => a.notify("This key doesn’t do anything yet", .{}),
        }
    }

    fn pointTo(a: *App, p: Vec) void {
        a.event(.{ .type = c.FC_EVENT_MOVE, .x = p.x, .y = p.y });
    }

    fn panelSelect(a: *App, down: bool) void {
        if (down == a.selecting) return;
        a.selecting = down;
        const p = a.pointer orelse a.ui.mouse;
        if (!down) return a.event(.{ .type = c.FC_EVENT_UP, .x = p.x, .y = p.y });
        const now = a.milliseconds();
        const again = now - a.selected.time < 450 and masks.length(masks.sub(p, a.selected.at)) < 4;
        a.selected = .{ .at = p, .time = if (again) now - 1000 else now }; // a third one begins anew
        a.event(.{ .type = c.FC_EVENT_DOWN, .x = p.x, .y = p.y, .clicks = if (again) 2 else 1 });
    }

    /// Compare goes off again if it was only held to have a look.
    fn endWipe(a: *App) void {
        const w = a.wipe orelse return;
        a.wipe = null;
        if (!w.was and !w.moved and a.split) a.command(c.FC_CMD_SPLIT);
    }

    /// To the picture before or after, or the first or last that passes the filter.
    fn panelStep(a: *App, on: bool, end: bool) void {
        const b = &a.browser;
        const all = b.visible.items;
        const to: ?usize = if (!end) b.neighbour(if (on) 1 else -1) else if (all.len == 0) null else if (on) all[all.len - 1] else all[0];
        if (to == null or to == b.current()) return a.notify("This is the {s} picture", .{if (on) "last" else "first"});
        a.openItem(to.?);
    }

    /// From the picture through its masks, or straight to the first or last of
    /// them, which for the first is the picture.
    fn panelNode(a: *App, on: bool, end: bool) void {
        const list = &a.doc.?.edit.masks;
        if (list.len == 0) return a.notify("There are no masks yet", .{});
        const now = if (a.panelMask()) |i| i + 1 else 0;
        const to = if (end) (if (on) list.len else 0) else if (on) @min(now + 1, list.len) else now -| 1;
        if (to == 0) {
            a.setTool(.view);
            a.mask = null;
            return a.notify("Picture", .{});
        }
        a.selectMask(to - 1);
        a.reveal(.masks);
        var buf: [80]u8 = undefined;
        a.notify("{s} · mask {d} of {d}", .{ maskName(list, to - 1, &buf), to, list.len });
    }

    fn panelDelete(a: *App) void {
        const i = a.panelMask() orelse return a.notify("Choose a mask to delete first", .{});
        var buf: [80]u8 = undefined;
        const name = maskName(&a.doc.?.edit.masks, i, &buf);
        a.removeMask();
        a.commit();
        a.notify("{s} deleted", .{name});
    }

    /// A new mask in the middle of what can be seen, to be moved from there.
    fn panelWindow(a: *App, kind: MaskKind) void {
        const d = a.doc.?;
        const look = a.shown(d);
        const crop = look.geometry.crop;
        const k = a.scale / a.zoom;
        const v = a.viewer();
        const m = if (a.fit) crop.center() else a.center;
        const whole = @min(crop.width(), crop.height());
        const r = 0.25 * if (a.fit) whole else @min(whole, @min(v.width(), v.height()) * k);
        const view = look.view();
        const at = view.toSource(m);
        const shape: masks.Shape = if (kind == .linear) .{ .linear = .{ .from = view.toSource(.{ .x = m.x, .y = m.y - r }), .to = at } } else blk: {
            const axis = masks.sub(view.toSource(.{ .x = m.x + r, .y = m.y }), at);
            break :blk .{ .radial = .{ .center = at, .axis = axis, .other = masks.length(axis) } };
        };
        const i = d.edit.masks.append(.{ .shape = shape }) orelse return a.notify("{d} masks is the most a picture can have", .{masks.most});
        a.selectMask(i);
        a.reveal(.masks);
        a.commit();
        var buf: [80]u8 = undefined;
        a.notify("{s} added · hold Shift Up to move and shape it", .{maskName(&d.edit.masks, i, &buf)});
    }

    fn panelVersion(a: *App, on: bool) void {
        const d = a.doc.?;
        const all = d.versions.items;
        const last = if (on) all.len - 1 else 0;
        if (all.len == 1) return a.notify("This is the only version", .{});
        if (d.current == last) return a.notify("This is the {s} version", .{if (on) "last" else "first"});
        a.finishMend();
        a.useVersion(all[if (on) d.current + 1 else d.current - 1].number);
        a.commit();
        const v = d.version();
        const name = v.name.slice();
        const dot = if (name.len > 0) " · " else "";
        // Those that are left keep their number when one is deleted.
        if (v.number == d.current + 1) return a.notify("Version {d} of {d}{s}{s}", .{ v.number, all.len, dot, name });
        a.notify("Version {d}{s}{s}, {d} of {d}", .{ v.number, dot, name, d.current + 1, all.len });
    }

    /// What was ticked last under *Copy…*, without asking.
    fn panelCopy(a: *App) void {
        if (a.copy_parts.count() == 0) return a.showForm(.copy, "");
        const clip = a.gather(a.copy_parts) catch return a.notify("Not enough memory", .{});
        if (a.copied) |old| old.destroy();
        a.copied = clip;
        a.notify("Copied from {s}, what was ticked last under Copy…", .{clip.name});
    }

    fn panelResetTools(a: *App, shift: dials.Shift) void {
        const d = a.doc.?;
        a.finishMend();
        switch (shift) {
            .none => if (a.panelMask()) |i| {
                const m = &d.edit.masks;
                m.items[i].grade = .{};
                var buf: [80]u8 = undefined;
                a.notify("{s} reset", .{maskName(m, i, &buf)});
            } else {
                a.resetTool(a.panelSection());
                a.notify("{s} reset", .{a.panelSection().titleFor(d.edit.medium)});
            },
            // The tool that was used last, going by the last step.
            .up => {
                const v = d.version();
                const steps = v.history.items;
                const used: ?Section = if (v.position == 0) null else for (Section.tools) |s| {
                    if (settings.differs(s, &steps[v.position - 1], &steps[v.position])) break s;
                } else null;
                const s = used orelse return a.notify("No tool was used yet", .{});
                // Not all masks because of one.
                if (s == .masks and a.panelMask() != null) return a.panelResetTools(.none);
                a.resetTool(s);
                a.notify("{s} reset", .{s.titleFor(d.edit.medium)});
            },
            // The film and its framing and repairs stay.
            .down => {
                for ([_]Section{ .grade, .curve, .slices, .toning, .presence, .detail, .vignette, .hdr, .masks }) |s| a.resetTool(s);
                a.notify("Everything reset but film, frame and repairs", .{});
            },
        }
        a.commit();
    }

    fn panelReset(a: *App, dial: color_panel.Dial) void {
        a.endPanelTurn();
        a.finishMend();
        const target = a.panelTarget(dial, a.panelShift());
        a.setBack(target);
        a.panelSays(target);
        a.commit();
    }

    fn setBack(a: *App, target: dials.Target) void {
        if (target != .nothing) a.bypassed = false; // even if it was reset already
        const usual: toning.Toning = .{};
        switch (target) {
            .slider => |s| s.value.* = s.limits.default,
            .film_base => |s| s.value.* = -s.limits.default,
            .paper_grade => if (a.panelMask()) |i| {
                a.doc.?.edit.masks.items[i].grade.printing = null;
            } else {
                a.doc.?.edit.tone.printing = .{};
            },
            .toning_amount => |t| {
                t.shadows.amount = usual.shadows.amount;
                if (t.mode == .tritone) t.midtones.amount = usual.midtones.amount;
                t.highlights.amount = usual.highlights.amount;
            },
            .toning_hue => |t| {
                t.shadows.hue = usual.shadows.hue;
                if (t.mode == .tritone) t.midtones.hue = usual.midtones.hue;
                t.highlights.hue = usual.highlights.hue;
            },
            .tints => |t| {
                var plain = usual;
                for (dials.parts) |p| if (t.part.has(p)) {
                    dials.tintOf(t.of, p).* = dials.tintOf(&plain, p).*;
                };
            },
            .wheel => |w| w.of.* = .{},
            .nothing => {},
        }
    }

    /// A ring and its ball, or with Shift Up only the ball and with Shift Down
    /// only the ring, as in Resolve.
    fn panelResetWheel(a: *App, ring: color_panel.Dial, ball: color_panel.Dial) void {
        a.endPanelTurn();
        a.finishMend();
        const shift = a.panelShift();
        const level = a.panelTarget(ring, .none);
        const aim = a.panelTarget(ball, .none);
        if (shift == .up and aim == .nothing) return a.panelSays(aim);
        if (shift != .up) a.setBack(level);
        var toned = false;
        if (aim == .tints) for (dials.parts) |p| {
            if (aim.tints.part.has(p) and dials.tintOf(aim.tints.of, p).amount > 0) toned = true;
        };
        if (aim == .wheel) toned = !std.meta.eql(aim.wheel.of.*, .{});
        if (shift != .down) a.setBack(aim);
        a.panelSays(if (shift == .up) aim else level);
        if (shift == .none and toned) switch (level) {
            .slider, .film_base => |s| a.notify("{s} and its {s} reset", .{ s.name, if (aim == .wheel) "color" else "toning" }),
            else => {},
        };
        a.commit();
    }

    fn panelTurn(a: *App, dial: color_panel.Dial, by: i32, at: f64) void {
        // Pressing a knob turns it a little.
        const knob = @backingInt(dial);
        if (knob < color_panel.Dial.knobs and a.panel_held & @as(u64, 1) << @intCast(knob) != 0) return;
        const shift = a.panelShift();
        const mask = a.panelMask();
        if (dial.wheel()) |w| if (!a.panel_wheels[w].takes(dial, @abs(@as(f32, @floatFromInt(by))), at, 0)) return;
        if (dial == .right_ring) if (a.wipe) |*w| {
            const r = a.splitArea() orelse return;
            w.moved = true;
            a.split_at = a.splitIn(r) + a.panel_glide.go(dial, by, at);
            a.split_at = a.splitIn(r);
            return;
        };
        const turn = a.beginPanelTurn(dial, shift, mask);
        defer a.waitForRest(turn);
        const share = turn.pace.go(dial, by, at);
        if (shift == .up and dial.wheel() != null) return a.panelShape(dial, .{ share, 0 });
        if (shift == .down and (dial == .middle_ring or dial == .right_ring)) return a.panelFrame(turn, .{ share, 0 });
        const target = a.panelTarget(dial, shift);
        if (target != .nothing) a.bypassed = false; // even if it can go no further
        switch (target) {
            .slider => |s| s.value.* = std.math.clamp(s.value.* + share * s.reach(), s.limits.min, s.limits.max),
            .film_base => |s| s.value.* = -std.math.clamp(-s.value.* + share * s.reach(), s.limits.min, s.limits.max),
            .paper_grade => a.panelGrade(mask, share),
            .toning_amount => |t| dials.turnAmount(t, share),
            .toning_hue => |t| dials.turnHue(t, share),
            .tints, .wheel, .nothing => {},
        }
        a.panelSays(target);
    }

    fn beginPanelTurn(a: *App, dial: color_panel.Dial, shift: dials.Shift, mask: ?usize) *PanelTurn {
        if (a.panel_turn) |t| if (t.dial != dial or t.shift != shift or t.mask != mask) a.endPanelTurn();
        if (a.panel_turn == null) {
            a.finishMend();
            a.commit(); // what was done before is a step of its own
            a.panel_turn = .{ .dial = dial, .shift = shift, .mask = mask, .frame = a.doc.?.edit.geometry };
        }
        const turn = &a.panel_turn.?;
        turn.last = a.milliseconds();
        return turn;
    }

    fn panelRoll(a: *App, dial: color_panel.Dial, x: i32, y: i32, at: f64) void {
        // A ball is easily touched while turning its ring, so without a use
        // for it, it says nothing.
        const shift = a.panelShift();
        const mask = a.panelMask();
        const path = std.math.hypot(@as(f32, @floatFromInt(x)), @as(f32, @floatFromInt(y)));
        const wheel = &a.panel_wheels[dial.wheel().?];
        if (a.pointer != null and shift == .none and dial == .right_ball) {
            if (!wheel.takes(dial, path, at, 0)) return;
            const by = a.panel_glide.roll(dial, x, y, at);
            const v = a.viewer();
            const long = @max(v.width(), v.height());
            const p = a.pointer.?;
            return a.pointTo(.{ .x = std.math.clamp(p.x + by[0] * long, v.x0 + 1, v.x1 - 1), .y = std.math.clamp(p.y - by[1] * long, v.y0 + 1, v.y1 - 1) });
        }
        if (a.selecting) return;
        const target = a.panelTarget(dial, shift);
        const frames = shift == .down and dial != .left_ball;
        const shapes = shift == .up and dial != .left_ball and mask != null;
        const colors = target == .tints or target == .wheel;
        if (!colors and !frames and !shapes) return;
        const untouched = switch (target) {
            .tints => |t| t.of.isNeutral(),
            .wheel => |w| std.meta.eql(w.of.*, .{}),
            else => false,
        };
        const least: f32 = if (untouched) toning_starts else ball_starts;
        if (!wheel.takes(dial, path, at, least)) return;
        const goes_on = if (a.panel_turn) |t| t.dial == dial else false;
        if (colors and !goes_on) a.reveal(if (mask != null) .masks else if (target == .wheel) .grade else .toning); // to see where the ball leads
        const turn = a.beginPanelTurn(dial, shift, mask);
        defer a.waitForRest(turn);
        const by = turn.pace.roll(dial, x, y, at);
        if (target == .tints) {
            a.bypassed = false;
            dials.push(target.tints.of, target.tints.part, by);
            return a.panelSays(target);
        }
        if (target == .wheel) {
            a.bypassed = false;
            target.wheel.of.push(by, target.wheel.most);
            return a.panelSays(target);
        }
        if (frames) return a.panelFrame(turn, by);
        a.panelShape(dial, if (preferences.reversesBalls()) .{ -by[0], -by[1] } else by);
    }

    /// Straightens, tilts, punches in and moves the picture in its frame, by a
    /// share of the whole range of the control.
    fn panelFrame(a: *App, turn: *const PanelTurn, by: [2]f32) void {
        const g = &a.doc.?.edit.geometry;
        a.bypassed = false;
        var buf: [2][32]u8 = undefined;
        switch (turn.dial) {
            .middle_ring => {
                // Not over all of the range, or a level horizon is hard to hit.
                const s = dials.straighten;
                g.straighten(std.math.clamp(g.angle + by[0] * 30, s.min, s.max), turn.frame.crop);
                a.notify("Straighten {s}", .{ui_mod.formatValue(&buf[0], g.angle, s)});
            },
            .right_ring => {
                const s = dials.punch;
                g.punchIn(std.math.clamp(g.punch * @exp2(by[0] * 2), s.min, s.max), turn.frame);
                a.notify("Punch in {s}", .{ui_mod.formatValue(&buf[0], g.punch, s)});
            },
            .middle_ball => {
                const s = dials.tilt;
                var p = g.perspective;
                p.vertical = std.math.clamp(p.vertical + by[1] * 45, s.min, s.max);
                p.horizontal = std.math.clamp(p.horizontal + by[0] * 45, s.min, s.max);
                a.setTilt(p);
                a.notify("Perspective: vertical {s}, horizontal {s}", .{ ui_mod.formatValue(&buf[0], p.vertical, s), ui_mod.formatValue(&buf[1], p.horizontal, s) });
            },
            .right_ball => {
                if (std.meta.eql(g.crop, g.full())) return a.notify("Crop or punch in first, to move the picture in its frame", .{});
                const was = g.crop;
                // What moves on the screen follows the hand: the frame while
                // cropping, and the picture in it otherwise.
                const cropping = a.tool == .crop;
                const all = if (cropping) g.full() else was;
                const k = @max(all.width(), all.height()) * @as(f32, if (cropping) 1 else -1);
                const m = was.center();
                const size: Rect = .centered(was.width(), was.height());
                // One axis at a time, so it slides along the edge of the picture.
                g.dragCrop(size.at(.{ .x = m.x + by[0] * k, .y = m.y }));
                g.dragCrop(size.at(.{ .x = g.crop.center().x, .y = m.y - by[1] * k }));
                a.aspect_of = g.crop;
                if (!cropping and !a.fit) a.center = add(a.center, masks.sub(g.crop.center(), m));
                a.notify("{s}", .{if (cropping) "Position of the frame" else "Position in the frame"});
            },
            else => {},
        }
    }

    /// Moves and shapes the mask, by a share of the whole range of the control.
    /// Directions are those on the screen, however the scan lies.
    fn panelShape(a: *App, dial: color_panel.Dial, by: [2]f32) void {
        const d = a.doc.?;
        const i = a.panelMask() orelse return a.notify("Choose a mask first, to shape it", .{});
        const s = &d.edit.masks.items[i].shape;
        const m = d.edit.masks.items[i].anchor() orelse return a.notify("Only gradients and radial masks can be shaped", .{});
        if (!hasHandles(s.*)) return a.notify("Only gradients and radial masks can be shaped", .{});
        a.bypassed = false;
        const crop = a.rectToScreen(a.shown(d).geometry.crop);
        const long = @max(crop.width(), crop.height());
        const on_screen = a.sourceToScreen(m);
        const across = masks.sub(a.sourceAt(.{ .x = on_screen.x + 1, .y = on_screen.y }), m);
        const down = masks.sub(a.sourceAt(.{ .x = on_screen.x, .y = on_screen.y + 1 }), m);
        const g = d.edit.geometry;
        const most = 2 * @max(g.src_w, g.src_h);
        const grow = 4; // doublings over the whole range
        switch (dial) {
            .left_ring => switch (s.*) {
                .radial => |*r| r.feather = std.math.clamp(r.feather + by[0], 0, 1),
                else => dials.resize(s, @exp2(by[0] * grow), most),
            },
            .right_ring => dials.resize(s, @exp2(by[0] * grow), most),
            .middle_ring => {
                // The scan may lie mirrored.
                const same: f32 = if (across.x * down.y - across.y * down.x < 0) -1 else 1;
                dials.rotate(s, by[0] * std.math.pi * same);
            },
            .middle_ball => {
                if (s.* != .radial) return a.notify("A gradient has no proportions", .{});
                dials.proportion(s, across, @exp2(by[0] * grow), @exp2(by[1] * grow), most);
            },
            .right_ball => {
                // Its middle stays on the picture, where it can be found.
                const to: Vec = .{ .x = std.math.clamp(on_screen.x + by[0] * long, crop.x0, crop.x1), .y = std.math.clamp(on_screen.y - by[1] * long, crop.y0, crop.y1) };
                dials.move(s, masks.sub(a.sourceAt(to), m));
            },
            else => return,
        }
        var name_buf: [80]u8 = undefined;
        const name = maskName(&d.edit.masks, i, &name_buf);
        // In percent of the longer side of the picture.
        const percent = 100 / @max(1, long * masks.length(across));
        switch (s.*) {
            .radial => |r| switch (dial) {
                .left_ring => a.notify("{s} · Feather {d:.0}%", .{ name, r.feather * 100 }),
                .middle_ring => {
                    const end = a.sourceToScreen(add(r.center, r.axis));
                    const half = std.math.pi;
                    // Half a turn looks the same.
                    const angle = @mod(std.math.atan2(end.y - on_screen.y, end.x - on_screen.x) + half / 2.0, half) - half / 2.0;
                    a.notify("{s} · Angle {d:.0}°", .{ name, std.math.radiansToDegrees(angle) + 0.0 });
                },
                .right_ball => a.notify("{s} · Position", .{name}),
                else => {
                    const level = dials.isLevel(r, across);
                    const axis = 2 * masks.length(r.axis) * percent;
                    const other = 2 * r.other * percent;
                    a.notify("{s} · Width {d:.0}%, height {d:.0}%", .{ name, if (level) axis else other, if (level) other else axis });
                },
            },
            .linear => |l| switch (dial) {
                .middle_ring => {
                    const p = masks.sub(a.sourceToScreen(l.to), a.sourceToScreen(l.from));
                    a.notify("{s} · Angle {d:.0}°", .{ name, std.math.radiansToDegrees(std.math.atan2(p.y, p.x)) + 0.0 });
                },
                .right_ball => a.notify("{s} · Position", .{name}),
                else => a.notify("{s} · Fades over {d:.0}%", .{ name, masks.length(masks.sub(l.to, l.from)) * percent }),
            },
            .brush, .found => {},
        }
    }

    /// Goes smoothly, and the grade follows in halves, as with the slider.
    fn panelGrade(a: *App, mask: ?usize, share: f32) void {
        const e = &a.doc.?.edit;
        const which = @intFromBool(mask != null);
        const p = if (mask) |i| blk: {
            const own = &e.masks.items[i].grade.printing;
            // One that prints as the picture does starts from there.
            if (own.* == null) own.* = .{ .grade = e.tone.printing.grade };
            break :blk &own.*.?;
        } else &e.tone.printing;
        if (p.split) return;
        const drag = &a.grade_drag[which];
        if (tone.Printing.snap(drag.*) != p.grade) drag.* = p.grade;
        const all = tone.Printing.hardest - tone.Printing.softest;
        drag.* = std.math.clamp(drag.* + share * all, tone.Printing.softest, tone.Printing.hardest);
        p.grade = tone.Printing.snap(drag.*);
    }

    /// Names what was changed and its value in the status bar.
    fn panelSays(a: *App, target: dials.Target) void {
        const e = &a.doc.?.edit;
        const mask = a.panelMask();
        var name_buf: [80]u8 = undefined;
        const of = if (mask) |i| maskName(&e.masks, i, &name_buf) else "";
        const dot = if (mask != null) " · " else "";
        var buf: [32]u8 = undefined;
        switch (target) {
            .film_base => |s| a.notify("{s} {s}", .{ s.name, ui_mod.formatValue(&buf, -s.value.*, s.limits) }),
            .slider => |s| a.notify("{s}{s}{s} {s}", .{ of, dot, s.name, ui_mod.formatValue(&buf, s.value.*, s.limits) }),
            .paper_grade => {
                const p = if (mask) |i| e.masks.items[i].grade.printing orelse return a.notify("{s}{s}Paper grade as picture", .{ of, dot }) else e.tone.printing;
                if (p.split) return a.notify("{s}{s}Split grade is on, which has no single paper grade", .{ of, dot });
                a.notify("{s}{s}Paper grade {s}", .{ of, dot, tone.Printing.name(p.grade, buf[0..8]) });
            },
            .wheel => |w| a.notify("{s}{s}{s}: red {d:.0}, green {d:.0}, blue {d:.0}", .{ of, dot, w.name, w.of.red * 100, w.of.green * 100, w.of.blue * 100 }),
            .toning_amount => |t| if (t.hasMidtones())
                a.notify("Toning: shadows {d:.0}, midtones {d:.0}, highlights {d:.0}", .{ t.shadows.amount * 100, t.midtones.amount * 100, t.highlights.amount * 100 })
            else
                a.notify("Toning: shadows {d:.0}, highlights {d:.0}", .{ t.shadows.amount * 100, t.highlights.amount * 100 }),
            .toning_hue => |t| if (t.hasMidtones())
                a.notify("Toning hue: shadows {d:.0}°, midtones {d:.0}°, highlights {d:.0}°", .{ t.shadows.hue, t.midtones.hue, t.highlights.hue })
            else
                a.notify("Toning hue: shadows {d:.0}°, highlights {d:.0}°", .{ t.shadows.hue, t.highlights.hue }),
            .tints => |t| switch (t.part) {
                .shadows, .midtones, .highlights => {
                    const one = dials.tintOf(t.of, t.part);
                    a.notify("Toning of the {s}: hue {d:.0}°, amount {d:.0}", .{ @tagName(t.part), one.hue, one.amount * 100 });
                },
                .both => a.notify("Toning: shadows {d:.0}° {d:.0}, highlights {d:.0}° {d:.0}", .{ t.of.shadows.hue, t.of.shadows.amount * 100, t.of.highlights.hue, t.of.highlights.amount * 100 }),
            },
            .nothing => |why| a.notify("{s}", .{why}),
        }
    }

    /// The sliders that are being turned on the panel, to light them up.
    fn panelLit(a: *App) [4]ui_mod.Id {
        const t = a.panel_turn orelse return @splat(0);
        if (a.doc == null or t.mask != a.panelMask()) return @splat(0);
        const id = ui_mod.id;
        if (t.shift == .down) switch (t.dial) {
            .middle_ring => return .{ id("Straighten"), 0, 0, 0 },
            .right_ring => return .{ id("Punch in"), 0, 0, 0 },
            .middle_ball => return .{ id("Vertical"), id("Horizontal"), 0, 0 },
            else => {},
        };
        return switch (a.panelTarget(t.dial, t.shift)) {
            .film_base => |s| .{ id(s.name), 0, 0, 0 },
            .slider => |s| .{ id(s.name) +% s.limits.salt, 0, 0, 0 },
            .paper_grade => .{ id("Paper grade") +% @intFromBool(t.mask != null), 0, 0, 0 },
            .toning_amount => |x| .{ id("Shadow amount"), id("Highlight amount"), if (x.hasMidtones()) id("Midtone amount") else 0, 0 },
            .wheel => |w| blk: {
                var out: [4]ui_mod.Id = if (std.mem.eql(u8, w.name, "Lift"))
                    .{ id("Lift red"), id("Lift green"), id("Lift blue"), 0 }
                else if (std.mem.eql(u8, w.name, "Gamma"))
                    .{ id("Gamma red"), id("Gamma green"), id("Gamma blue"), 0 }
                else
                    .{ id("Gain red"), id("Gain green"), id("Gain blue"), 0 };
                if (t.mask != null) for (out[0..3]) |*v| {
                    v.* +%= dials.mask_salt;
                };
                break :blk out;
            },
            .toning_hue => .{ id("Shadow hue"), id("Highlight hue"), id("Midtone hue"), 0 },
            .tints => |x| switch (x.part) {
                .shadows => .{ id("Shadow hue"), id("Shadow amount"), 0, 0 },
                .midtones => .{ id("Midtone hue"), id("Midtone amount"), 0, 0 },
                .highlights => .{ id("Highlight hue"), id("Highlight amount"), 0, 0 },
                .both => .{ id("Shadow hue"), id("Shadow amount"), id("Highlight hue"), id("Highlight amount") },
            },
            .nothing => @splat(0),
        };
    }

    /// Sees to a redraw once the turn may have come to rest.
    fn waitForRest(a: *App, t: *PanelTurn) void {
        const now = a.milliseconds();
        if (now < t.look) return;
        const left = t.last + PanelTurn.rest - now;
        t.look = now + left;
        c.fc_request_redraw_in(@as(f64, @floatFromInt(left)) / 1000 + 0.01);
    }

    /// On each redraw.
    fn followPanelTurn(a: *App) void {
        const t = if (a.panel_turn) |*t| t else return;
        if (a.milliseconds() - t.last >= PanelTurn.rest) a.endPanelTurn() else a.waitForRest(t);
    }

    /// What was turned becomes a step to undo.
    fn endPanelTurn(a: *App) void {
        if (a.panel_turn != null) a.commit();
    }

    /// A completed change: remember it for undo, and save it shortly.
    pub fn commit(a: *App) void {
        a.panel_turn = null;
        const d = a.doc orelse return;
        d.commit();
        if (d.needsSaving()) c.fc_save_soon();
    }

    fn key(a: *App, k: u32, shift: bool) void {
        if (a.form != null) return switch (k) {
            c.FC_KEY_ENTER => a.answerForm(.yes),
            c.FC_KEY_ESCAPE => a.answerForm(.cancel),
            else => {},
        };
        if (k == '?') return a.toggleKeys();
        if (a.show_keys) {
            if (a.keys.panel and k == c.FC_KEY_LEFT) return a.keys.show(.keyboard);
            if (a.keys.panel and k == c.FC_KEY_RIGHT) return a.keys.show(.panel);
            a.show_keys = false;
            // Any other does what the overview says.
            if (k == c.FC_KEY_ESCAPE or k == c.FC_KEY_ENTER or k == c.FC_KEY_DELETE) return;
        }
        if (a.scope_menu and k == c.FC_KEY_ESCAPE) {
            a.scope_menu = false;
            return;
        }
        switch (k) {
            '0'...'5' => return a.rate(null, @intCast(k - '0')),
            'x' => return a.reject(null),
            'g' => return a.setPage(.grid),
            'e' => return a.setPage(.loupe),
            'd' => return a.setPage(.edit),
            else => {},
        }
        if (a.page == .print) {
            switch (k) {
                c.FC_KEY_LEFT, c.FC_KEY_UP => a.turnPage(-1),
                c.FC_KEY_RIGHT, c.FC_KEY_DOWN => a.turnPage(1),
                c.FC_KEY_ESCAPE => a.setPage(.grid),
                else => {},
            }
            return;
        }
        if (a.inGrid()) {
            const row: isize = @intCast(a.browser.grid.columns);
            switch (k) {
                c.FC_KEY_LEFT => a.browser.move(-1, shift),
                c.FC_KEY_RIGHT => a.browser.move(1, shift),
                c.FC_KEY_UP => a.browser.move(-row, shift),
                c.FC_KEY_DOWN => a.browser.move(row, shift),
                c.FC_KEY_SPACE, c.FC_KEY_ENTER => a.setPage(.loupe),
                c.FC_KEY_ESCAPE => a.browser.pickNone(),
                c.FC_KEY_DELETE => a.askTrash(true),
                else => {},
            }
            return;
        }
        if (a.page == .loupe and !a.solo and a.held_section == null) switch (k) {
            c.FC_KEY_ENTER, c.FC_KEY_ESCAPE => return a.setPage(.grid),
            c.FC_KEY_DELETE => return a.askTrash(true),
            else => {},
        };
        switch (k) {
            '\\' => {
                a.compare = true;
                a.bypassed = false;
            },
            'y' => a.command(c.FC_CMD_SPLIT),
            'p' => a.command(if (shift) c.FC_CMD_HDR else c.FC_CMD_PROOF),
            'j' => a.command(if (shift) c.FC_CMD_ZONES else c.FC_CMD_CLIPPING),
            c.FC_KEY_SPACE => a.space = true,
            'c', 'r' => a.command(c.FC_CMD_CROP),
            'i' => a.command(c.FC_CMD_INVERT),
            'f' => a.command(c.FC_CMD_FIT),
            'z' => a.command(if (a.fit) c.FC_CMD_ACTUAL else c.FC_CMD_FIT),
            'b' => a.setTool(.pick_base),
            'w' => a.setTool(.pick_white),
            'm' => a.newMask(if (shift) .radial else .linear),
            'k' => a.newMask(.brush),
            'n' => if (a.tool == .heal) a.healAgain(),
            'h' => a.command(c.FC_CMD_HEAL),
            't' => a.cycleStrip(),
            's' => a.toggleArea(),
            'a' => if (a.tool == .heal and a.canFind()) a.toggleDust(),
            'l' => if (a.tool == .heal) if (a.doc) |d| a.nextHealing(d),
            'o' => if (a.tool == .heal) {
                a.heal_outlines = !a.heal_outlines;
            } else {
                a.mask_red = !a.mask_red;
            },
            '[', ',' => a.resizeBrush(-0.25),
            ']', '.' => a.resizeBrush(0.25),
            c.FC_KEY_DELETE => if (a.tool == .mask) a.removeMask() else if (a.tool == .heal) a.removeHeal() else if (a.tool == .guide and a.guide_count > 0) {
                a.guide_count -= 1;
                a.followGuides();
                a.commit();
            },
            c.FC_KEY_LEFT => a.step(-1),
            c.FC_KEY_RIGHT => a.step(1),
            c.FC_KEY_UP => a.step(-browser.columns),
            c.FC_KEY_DOWN => a.step(browser.columns),
            c.FC_KEY_ENTER, c.FC_KEY_ESCAPE => {
                if (a.tool == .heal and a.heal_side != null) {
                    a.heal_side = null;
                } else if (a.tool == .heal and a.finding != null) {
                    // Return may be meant for what is about to be found.
                    if (k == c.FC_KEY_ESCAPE) a.forgetDust();
                } else if (a.tool == .heal and a.foundDust() != null) {
                    if (k == c.FC_KEY_ENTER) a.repairDust() else a.forgetDust();
                } else if (a.fogging != null and k == c.FC_KEY_ESCAPE) {
                    a.stopFog();
                } else if (a.level_from != null or a.leveling) {
                    a.level_from = null;
                    a.leveling = false;
                    a.drag_cancelled = true;
                } else if (a.held_section != null) a.held_section = null else if (a.solo or a.bare and a.tool == .view) a.setSolo(false) else if (a.tool == .chart and a.chart_at != null and k == c.FC_KEY_ENTER) a.matchChart() else a.setTool(.view);
            },
            else => {},
        }
    }

    /// Open another picture in the same folder.
    fn step(a: *App, by: isize) void {
        if (a.inGrid()) return a.browser.move(by, false);
        if (a.browser.neighbour(by)) |i| a.openItem(i);
    }

    fn openItem(a: *App, i: usize) void {
        var buf: [4096]u8 = undefined;
        if (a.browser.pathOf(i, &buf)) |path| a.open(path);
    }

    pub fn setPage(a: *App, page: Page) void {
        if (page == a.page) return;
        a.typing_search = false;
        a.endPanelTurn();
        a.save();
        if (a.solo) a.setSolo(false);
        a.setTool(.view);
        a.space = false;
        a.compare = false;
        a.bypassed = false;
        a.pointer = null;
        a.page = page;
        a.fitBoth();
        c.fc_set_setting("page", switch (page) {
            .grid => "grid",
            .print => "print",
            .loupe, .edit => "edit",
        });
        const b = &a.browser;
        if (page == .print) {
            a.sheet_key = 0; // edits may have changed since
            return;
        }
        if (page == .grid) {
            if (b.selected.len > 0) b.setFilter(b.filter); // scrolls to the current picture
            return;
        }
        // The grid may have moved on to a picture that is not open yet.
        b.pickNone();
        const i = b.current() orelse return;
        var buf: [4096]u8 = undefined;
        const path = b.pathOf(i, &buf) orelse return;
        if (a.load_path orelse if (a.doc) |d| d.path else null) |now| if (std.mem.eql(u8, now, path) and a.next_path == null) return;
        a.open(path);
    }

    /// Go to a folder, where it can be seen. The open picture stays open.
    fn browse(a: *App, folder: []const u8) void {
        a.browser.go(folder, "");
        if (!a.browser.shown and !a.inGrid()) a.toggleBrowser();
    }

    fn chooseFolder(a: *App) void {
        const z = a.gpa.dupeSentinel(u8, a.browser.folder, 0) catch return;
        defer a.gpa.free(z);
        c.fc_choose_folder(c.FC_CMD_FOLDER, "Choose a folder of scans to browse.", z.ptr);
    }

    // ---- the library

    /// Type what to search for, once there are folders to search.
    fn startSearch(a: *App) void {
        a.setPage(.grid);
        if (a.solo) a.setSolo(false);
        if (a.browser.library.roots.items.len == 0) return a.askLibrary();
        a.typing_search = true;
    }

    fn askLibrary(a: *App) void {
        const z = a.gpa.dupeSentinel(u8, a.browser.folder, 0) catch return;
        defer a.gpa.free(z);
        c.fc_choose_folder(c.FC_CMD_LIBRARY_ADD, "Choose a folder to search in. Folders inside it are included.", z.ptr);
    }

    fn addToLibrary(a: *App, folder: []const u8) void {
        const l = &a.browser.library;
        const first = l.roots.items.len == 0;
        if (!l.addRoot(folder)) return a.notify("{s} is searched already", .{std.fs.path.basename(folder)});
        a.libraryChanged();
        if (first) a.startSearch();
    }

    fn removeFromLibrary(a: *App, folder: []const u8) void {
        a.browser.library.removeRoot(folder);
        a.libraryChanged();
    }

    fn libraryChanged(a: *App) void {
        const b = &a.browser;
        if (b.library.rootsText(a.gpa)) |z| {
            defer a.gpa.free(z);
            c.fc_set_setting("library", z.ptr);
        } else |_| {}
        if (b.query.len == 0) return b.library.refresh();
        const query = a.gpa.dupe(u8, b.query) catch return;
        defer a.gpa.free(query);
        b.search(query);
    }

    fn showLibraryMenu(a: *App, at: Rect) void {
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        a.buildLibraryMenu(arena.allocator(), at) catch a.notify("Not enough memory for the menu", .{});
    }

    fn buildLibraryMenu(a: *App, arena: std.mem.Allocator, at: Rect) !void {
        var m: Menu = .{ .arena = arena };
        try m.add("Add Folder…", c.FC_CMD_LIBRARY_ADD, "", null, false);
        const roots = a.browser.library.roots.items;
        if (roots.len > 0) try m.separator();
        for (roots) |root| try m.add(try std.fmt.allocPrint(arena, "Stop Searching {s}", .{std.fs.path.basename(root)}), c.FC_CMD_LIBRARY_REMOVE, root, null, false);
        m.show(at);
    }

    /// Above the grid.
    fn searchBar(a: *App, bar: Rect) void {
        const u = &a.ui;
        const b = &a.browser;
        const l = &b.library;
        u.box(bar, theme.panel, 0);
        u.box(rect(bar.x0, bar.y1 - 1, bar.width(), 1), theme.line, 0);
        const field = rect(bar.x0 + 12, bar.y0 + 5, @min(300, bar.width() - 220), 24);
        const inner: Rect = .{ .x0 = field.x0 + 8, .y0 = field.y0, .x1 = field.x1 - 8, .y1 = field.y1 };
        u.called(field, "Search");
        if (u.button(field, "", .{})) a.command(c.FC_CMD_SEARCH);
        u.box(field, theme.well, 4);
        if (a.typing_search) {
            a.renaming_shown = true;
            if (a.gpa.dupeSentinel(u8, b.query, 0)) |z| {
                defer a.gpa.free(z);
                c.fc_edit_text(z.ptr, inner.x0 - 2, field.y0 + 4, inner.width() + 4, field.height() - 6);
            } else |_| {}
        } else {
            var short: [1100]u8 = undefined;
            const text = if (b.query.len > 0) u.shortened(&short, .body, b.query, inner.width()) else "Search the library";
            u.label(inner, text, .body, if (b.query.len > 0) theme.text else theme.dim, .left);
        }
        var x = field.x1 + 6;
        if (b.query.len > 0) {
            if (u.button(rect(x, field.y0, 52, 24), "Clear", .{})) return b.endSearch();
            x += 58;
        }
        const folders = rect(x, field.y0, 76, 24);
        u.called(folders, "Library folders");
        if (u.button(folders, "Folders ▾", .{})) a.showLibraryMenu(folders);

        var buf: [128]u8 = undefined;
        const n = l.roots.items.len;
        const text = if (b.query.len > 0) blk: {
            const listing = b.listing orelse break :blk "Searching…";
            const more = if (l.busy()) " so far" else "";
            const in = listing.folders();
            break :blk std.fmt.bufPrint(&buf, "{d} found in {d} {s}{s}", .{ listing.items.len, in, if (in == 1) "folder" else "folders", more }) catch "";
        } else if (n == 0) "Choose folders to search for what you have edited or rated" else if (l.index) |index|
            std.fmt.bufPrint(&buf, "{d} edited or rated pictures", .{index.count()}) catch ""
        else
            "";
        const rest: Rect = .{ .x0 = folders.x1 + 12, .y0 = field.y0, .x1 = bar.x1 - 12, .y1 = field.y1 };
        if (u.textWidth(.body, text) <= rest.width()) u.label(rest, text, .body, theme.dim, .left);
    }

    fn toggleBrowser(a: *App) void {
        a.browser.shown = !a.browser.shown;
        c.fc_set_setting("browser", if (a.browser.shown) "1" else "0");
    }

    /// The folders above the one being browsed, nearest first.
    fn showFolderMenu(a: *App, at: Rect) void {
        var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var items: std.ArrayList(c.FcMenuItem) = .empty;
        var path: ?[]const u8 = a.browser.folder;
        while (path) |p| : (path = std.fs.path.dirname(p)) {
            const z = arena.dupeSentinel(u8, p, 0) catch return;
            const name = std.fs.path.basename(p);
            items.append(arena, .{
                .title = (arena.dupeSentinel(u8, if (name.len > 0) name else "/", 0) catch return).ptr,
                .value = z.ptr,
                .command = c.FC_CMD_FOLDER,
                .checked = p.len == a.browser.folder.len,
            }) catch return;
        }
        items.append(arena, std.mem.zeroes(c.FcMenuItem)) catch return;
        items.append(arena, .{ .title = "Choose Folder…", .command = c.FC_CMD_FOLDER }) catch return;
        c.fc_popup_menu(items.items.ptr, items.items.len, at.x0, at.y1 + 4);
    }

    /// What can be done with an item of the browser, or with all that are
    /// selected if it is one of them.
    fn showItemMenu(a: *App, i: usize, at: Vec) void {
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        a.buildItemMenu(arena.allocator(), i, at) catch a.notify("Not enough memory for the menu", .{});
    }

    fn buildItemMenu(a: *App, arena: std.mem.Allocator, i: usize, at: Vec) !void {
        const b = &a.browser;
        const items = (b.listing orelse return).items;
        const item = items[i];
        var buf: [4096]u8 = undefined;
        const path = b.pathOf(i, &buf) orelse return;
        var m: Menu = .{ .arena = arena };
        const place: Rect = .{ .x0 = at.x, .y0 = at.y, .x1 = at.x, .y1 = at.y - 4 };
        if (item.folder) {
            try m.add("Open", c.FC_CMD_FOLDER, path, null, false);
            try m.separator();
            try m.add("Show in Finder", c.FC_CMD_SHOW_IN_FINDER, path, null, false);
            try m.add("Copy Folder Name", c.FC_CMD_COPY_NAME, path, null, false);
            return m.show(place);
        }

        const many = if (a.inGrid()) b.picked() else 0;
        const count = if (many > 1) try std.fmt.allocPrint(arena, "{d} ", .{many}) else "";
        const s = if (many > 1) "s" else "";
        const live = if (a.doc) |d| if (std.mem.eql(u8, d.path, path)) d else null else null;
        // The files may not say yet what was just changed.
        const edited = if (live) |d| d.has_edits or d.needsSaving() else false;
        var same = true;
        var rejected = item.rejected;
        var saved = edited or item.sidecar;
        if (many > 1) for (items, b.tiles) |other, tile| if (tile.picked) {
            same = same and other.rating == item.rating;
            rejected = rejected and other.rejected;
            saved = saved or other.sidecar;
        };
        const busy = a.batch != null or a.exporting != null or a.pasting != null;

        if (a.inGrid()) {
            try m.add("Edit", c.FC_CMD_EDIT, path, null, false);
        } else {
            try m.add("Open", c.FC_CMD_OPEN, path, null, false);
            m.disable(std.mem.eql(u8, item.name, b.selected));
        }
        try m.separator();
        try m.add("Show in Finder", c.FC_CMD_SHOW_IN_FINDER, path, null, false);
        try m.add(try std.fmt.allocPrint(arena, "Copy {s}File Name{s}", .{ count, s }), c.FC_CMD_COPY_NAME, path, null, false);
        try m.separator();
        for ([_][]const u8{ "None", "★", "★★", "★★★", "★★★★", "★★★★★" }, 0..) |stars, n| {
            try m.add(stars, c.FC_CMD_RATE_0 + @as(c_int, @intCast(n)), path, "Rating", same and item.rating == n);
        }
        try m.add("Rejected", c.FC_CMD_REJECT, path, null, rejected);
        try m.add("Copy Settings…", c.FC_CMD_COPY, path, null, false);
        m.disable(live == null and item.stamp.edits == 0);
        try m.add("Paste Settings", c.FC_CMD_PASTE, path, null, false);
        m.disable(a.copied == null or busy);
        if (a.inGrid() and many > 1) {
            try m.add(try std.fmt.allocPrint(arena, "Measure {d} Pictures as One Roll…", .{many}), c.FC_CMD_ROLL, path, null, false);
            m.disable(busy);
            try m.add(try std.fmt.allocPrint(arena, "Find Distortion from {d} Pictures", .{many}), c.FC_CMD_BEND, path, null, false);
            m.disable(busy);
        }
        try m.add(if (many > 1) try std.fmt.allocPrint(arena, "Metadata of {d} Pictures…", .{many}) else "Metadata…", c.FC_CMD_INFO, path, null, false);
        m.disable(busy);
        try m.add("Show RAW Metadata", c.FC_CMD_INSPECT, path, null, false);
        try m.add("Judge Exposure and Development…", c.FC_CMD_DEVELOPMENT, path, null, false);
        m.disable(busy);
        try m.separator();
        try m.add(if (many > 1) try std.fmt.allocPrint(arena, "Export {d} Pictures…", .{many}) else "Export…", c.FC_CMD_EXPORT, path, null, false);
        m.disable(busy);
        try m.separator();
        try m.add("Delete Saved Edits…", c.FC_CMD_TRASH_EDITS, path, null, false);
        m.disable(!saved);
        try m.add(if (many > 1) try std.fmt.allocPrint(arena, "Move {d} Pictures to Trash…", .{many}) else "Move to Trash…", c.FC_CMD_TRASH, path, null, false);
        m.show(place);
    }

    /// Carry out a choice from that menu. `path` is the item it was opened for.
    fn commandFor(a: *App, cmd: c_int, path: []const u8) void {
        const b = &a.browser;
        const l = b.listing orelse return;
        const i = l.at(path) orelse return;
        const folder = l.items[i].folder;
        if (!folder and !a.inGrid() and !std.mem.eql(u8, l.items[i].name, b.selected)) a.aim = path;
        defer a.aim = "";
        switch (cmd) {
            c.FC_CMD_OPEN => a.open(path),
            c.FC_CMD_SHOW_IN_FINDER, c.FC_CMD_COPY_NAME => a.passOn(cmd, if (folder) i else null) catch a.notify("Not enough memory", .{}),
            c.FC_CMD_RATE_0...c.FC_CMD_RATE_5 => a.rate(i, @intCast(cmd - c.FC_CMD_RATE_0)),
            c.FC_CMD_REJECT => a.reject(i),
            c.FC_CMD_EXPORT => if (a.aim.len > 0) a.showBatch() else a.command(cmd),
            else => a.command(cmd),
        }
    }

    /// Show files in the Finder, or copy their names, one on each line.
    fn passOn(a: *App, cmd: c_int, folder: ?usize) !void {
        var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const b = &a.browser;
        const any = a.inGrid() and b.picked() > 0;
        var paths: std.ArrayList([*:0]const u8) = .empty;
        var names: std.ArrayList([]const u8) = .empty;
        for (b.listing.?.items, 0..) |item, i| {
            if (if (folder) |f| i != f else !a.isMeant(i, any)) continue;
            var buf: [4096]u8 = undefined;
            const path = b.pathOf(i, &buf) orelse continue;
            try paths.append(arena, (try arena.dupeSentinel(u8, path, 0)).ptr);
            try names.append(arena, item.label);
        }
        if (names.items.len == 0) return;
        if (cmd == c.FC_CMD_SHOW_IN_FINDER) return c.fc_show_in_finder(paths.items.ptr, paths.items.len);
        c.fc_copy_text((try std.mem.joinZ(arena, "\n", names.items)).ptr);
        if (names.items.len == 1) a.notify("Copied {s}", .{names.items[0]}) else a.notify("Copied {d} file names", .{names.items.len});
    }

    pub fn commandEnabled(a: *const App, cmd: c_int) bool {
        if (a.renaming != null or a.typing_search or a.form != null or a.waitsForInfo(cmd)) return false;
        switch (cmd) {
            c.FC_CMD_PATHS, c.FC_CMD_FOLDER, c.FC_CMD_KEYS, c.FC_CMD_SEARCH, c.FC_CMD_LIBRARY_ADD => return true,
            c.FC_CMD_RESET_PANELS, c.FC_CMD_BROWSER => return !a.solo,
            c.FC_CMD_NEXT, c.FC_CMD_PREVIOUS => return a.browser.selected.len > 0,
            c.FC_CMD_GRID, c.FC_CMD_LOUPE, c.FC_CMD_EDIT, c.FC_CMD_PRINT_PAGE, c.FC_CMD_CONFIRMED => return true,
            c.FC_CMD_INSPECT => return if (a.inGrid()) a.browser.current() != null else a.doc != null,
            c.FC_CMD_PRINT, c.FC_CMD_SAVE_PDF => return a.page != .print or a.print.count() > 0,
            c.FC_CMD_SELECT_ALL => return a.inGrid(),
            c.FC_CMD_DEFAULT_RESET => return a.start.preset != null,
            c.FC_CMD_COPY, c.FC_CMD_PRESET_SAVE, c.FC_CMD_DEFAULT_SAVE => return if (a.inGrid()) a.browser.current() != null else a.doc != null,
            c.FC_CMD_VERSION_NEW => return if (a.inGrid()) a.targetCount() > 0 and a.pasting == null else a.doc != null,
            c.FC_CMD_INFO => if (a.inGrid()) return a.targetCount() > 0 and a.pasting == null and a.batch == null and a.exporting == null,
            c.FC_CMD_ROLL => return a.inGrid() and a.browser.picked() > 1 and a.pasting == null and a.batch == null and a.exporting == null,
            c.FC_CMD_DEVELOPMENT => return (if (a.inGrid()) a.targetCount() > 0 else a.doc != null) and a.pasting == null and a.batch == null and a.exporting == null,
            c.FC_CMD_BEND => return (if (a.inGrid()) a.targetCount() > 0 else if (a.doc) |d| modes.of(d.edit.medium).has(.original) else false) and a.pasting == null and a.batch == null and a.exporting == null,
            c.FC_CMD_PASTE => return a.copied != null and if (a.inGrid()) a.targetCount() > 0 and a.pasting == null else a.doc != null,
            c.FC_CMD_UNDO => if (a.inGrid()) return a.pasted != null and a.pasting == null,
            c.FC_CMD_TRASH_REJECTED => return a.anyRejects(),
            c.FC_CMD_RATE_0...c.FC_CMD_RATE_5, c.FC_CMD_REJECT, c.FC_CMD_TRASH, c.FC_CMD_TRASH_EDITS => return a.targetCount() > 0 or a.doc != null and !a.inGrid(),
            c.FC_CMD_ZOOM_IN, c.FC_CMD_ZOOM_OUT => if (a.inGrid()) return a.page == .grid,
            c.FC_CMD_EXPORT => if (a.inGrid()) return a.targetCount() > 0 and a.batch == null and a.exporting == null and a.pasting == null,
            else => {},
        }
        // The rest is about the open picture, which the grid doesn't show.
        if (a.inGrid()) return false;
        const d = a.doc orelse return false;
        return switch (cmd) {
            c.FC_CMD_UNDO => d.canUndo(),
            c.FC_CMD_REDO => d.canRedo(),
            c.FC_CMD_VERSION_DELETE => d.versions.items.len > 1,
            c.FC_CMD_INVERT => modes.of(d.edit.medium).polarity,
            c.FC_CMD_HEAL => suits(d, .heal),
            c.FC_CMD_HDR => suits(d, .hdr),
            c.FC_CMD_RESET_GRADE => suits(d, .grade),
            c.FC_CMD_MASK_LINEAR, c.FC_CMD_MASK_RADIAL, c.FC_CMD_MASK_BRUSH, c.FC_CMD_MASK_OVERLAY => suits(d, .masks),
            c.FC_CMD_ZONES => !inColor(d),
            c.FC_CMD_EXPORT => a.exporting == null and a.batch == null,
            else => true,
        };
    }

    pub fn command(a: *App, cmd: c_int) void {
        if (a.form != null) return;
        if (a.waitsForInfo(cmd)) return c.fc_attend_fields();
        if (cmd == c.FC_CMD_KEYS) return a.toggleKeys();
        if (cmd == c.FC_CMD_INSPECT) return a.openInspector();
        a.show_keys = false;
        a.endPanelTurn();
        a.finishMend();
        switch (cmd) { // what needs no open document
            c.FC_CMD_PATHS => return c.fc_show_settings_page("Paths"),
            c.FC_CMD_FOLDER => return a.chooseFolder(),
            c.FC_CMD_SEARCH => return a.startSearch(),
            c.FC_CMD_LIBRARY_ADD => return a.askLibrary(),
            c.FC_CMD_BROWSER => return a.toggleBrowser(),
            c.FC_CMD_NEXT => return a.step(1),
            c.FC_CMD_PREVIOUS => return a.step(-1),
            c.FC_CMD_RESET_PANELS => {
                a.panels = .{};
                return a.savePanels();
            },
            c.FC_CMD_GRID => return a.setPage(.grid),
            c.FC_CMD_LOUPE => return a.setPage(.loupe),
            c.FC_CMD_EDIT => return a.setPage(.edit),
            c.FC_CMD_PRINT_PAGE => return a.setPage(.print),
            c.FC_CMD_PRINT => return a.output(.print),
            c.FC_CMD_SAVE_PDF => return a.askPdf(),
            c.FC_CMD_SELECT_ALL => return if (a.inGrid()) a.browser.pickAll(),
            c.FC_CMD_RATE_0...c.FC_CMD_RATE_5 => return a.rate(null, @intCast(cmd - c.FC_CMD_RATE_0)),
            c.FC_CMD_REJECT => return a.reject(null),
            c.FC_CMD_TRASH_REJECTED => return a.askTrashRejected(),
            c.FC_CMD_TRASH => return a.askTrash(true),
            c.FC_CMD_TRASH_EDITS => return a.askTrash(false),
            c.FC_CMD_CONFIRMED => return a.confirmed(),
            c.FC_CMD_COPY => return a.showForm(.copy, ""),
            c.FC_CMD_PRESET_SAVE => return a.showForm(.preset, ""),
            c.FC_CMD_DEFAULT_SAVE => return a.showForm(.default, ""),
            c.FC_CMD_DEFAULT_RESET => return a.askDefault(),
            c.FC_CMD_PASTE => return a.paste(),
            c.FC_CMD_ROLL => return a.askRoll(),
            c.FC_CMD_DEVELOPMENT => return a.judgeDevelopment(),
            c.FC_CMD_BEND => return if (a.inGrid()) a.bendAll() else a.autoBend(),
            c.FC_CMD_INFO => if (a.inGrid() or a.aim.len > 0) return a.openInfoFor(),
            c.FC_CMD_INFO_RAW, c.FC_CMD_INFO_LENS => if (a.info_for != null) return,
            c.FC_CMD_VERSION_NEW => return a.change(.{ .add = true }, "", false),
            else => {},
        }
        if (a.page == .print and (cmd == c.FC_CMD_ZOOM_IN or cmd == c.FC_CMD_ZOOM_OUT)) return;
        if (a.inGrid()) return switch (cmd) {
            c.FC_CMD_ZOOM_IN => a.browser.resizeCells(1.25),
            c.FC_CMD_ZOOM_OUT => a.browser.resizeCells(0.8),
            c.FC_CMD_EXPORT => a.showBatch(),
            c.FC_CMD_UNDO => a.undoPaste(),
            else => {},
        };
        const d = a.doc orelse return;
        // Keys get here without asking.
        if (inColor(d) and !a.commandEnabled(cmd)) return a.notify("Not there for pictures in color yet", .{});
        const g = &d.edit.geometry;
        switch (cmd) {
            c.FC_CMD_UNDO => {
                const before = d.edit.masks;
                d.undo();
                a.followMask(&before, &d.edit.masks);
                a.selectHeal(null);
            },
            c.FC_CMD_REDO => {
                const before = d.edit.masks;
                d.redo();
                a.followMask(&before, &d.edit.masks);
                a.selectHeal(null);
            },
            c.FC_CMD_COPY_PICTURE => a.copyPicture(d),
            c.FC_CMD_FULLSCREEN => a.setSolo(!a.solo and !a.second),
            c.FC_CMD_FIT => a.fit = true,
            c.FC_CMD_SPLIT => {
                a.split = !a.split;
                a.bypassed = false;
                a.split_at = 0.5;
            },
            c.FC_CMD_PROOF => a.proofing = !a.proofing,
            c.FC_CMD_HDR => {
                d.edit.hdr.enabled = !d.edit.hdr.enabled or a.hidden.contains(.hdr);
                a.hidden.remove(.hdr);
            },
            c.FC_CMD_CLIPPING => a.marks = if (a.marks == .clipping) .none else .clipping,
            c.FC_CMD_ZONES => a.marks = if (a.marks == .zones) .none else .zones,
            c.FC_CMD_PAPER_VERSION => return a.paperVersion(),
            c.FC_CMD_ACTUAL => a.zoomTo(1, a.viewer().center()),
            c.FC_CMD_ZOOM_IN => a.zoomTo(a.zoom * 1.5, a.viewer().center()),
            c.FC_CMD_ZOOM_OUT => a.zoomTo(a.zoom / 1.5, a.viewer().center()),
            c.FC_CMD_CROP => a.setTool(if (a.tool == .crop) .view else .crop),
            c.FC_CMD_INVERT => a.setInvert(!d.edit.tone.invert),
            c.FC_CMD_HEAL => a.setTool(if (a.tool == .heal) .view else .heal),
            c.FC_CMD_MASK_LINEAR => a.newMask(.linear),
            c.FC_CMD_MASK_RADIAL => a.newMask(.radial),
            c.FC_CMD_MASK_BRUSH => a.newMask(.brush),
            c.FC_CMD_MASK_OVERLAY => a.mask_red = !a.mask_red,
            c.FC_CMD_FLIP_H => g.flipHorizontal(),
            c.FC_CMD_FLIP_V => g.flipVertical(),
            c.FC_CMD_ROTATE_CW => g.rotateClockwise(),
            c.FC_CMD_ROTATE_CCW => g.rotateCounterClockwise(),
            c.FC_CMD_AUTO => d.autoLevels() catch {},
            c.FC_CMD_RESET_GRADE => a.resetTool(.grade),
            c.FC_CMD_EXPORT => a.showExport(),
            c.FC_CMD_INFO => return a.openInfo(),
            c.FC_CMD_INFO_RAW => if (a.info) |*info| {
                info.takeFrom(&d.source.info);
                return a.showInfo();
            },
            c.FC_CMD_INFO_LENS => if (a.info) |*info| {
                const p = a.takingLens(d) orelse return;
                info.takeLens(p.header.lensName(), p.header.make, p.fixedFocal());
                return a.showInfo();
            },
            c.FC_CMD_VERSION_DELETE => return a.askVersion(),
            else => {},
        }
        a.commit();
    }

    fn inColor(d: *const Document) bool {
        return modes.of(d.edit.medium).channels == .three;
    }
    fn suits(d: *const Document, s: Section) bool {
        return s.suits(d.edit.medium);
    }

    /// Whether the picture has the tool section that a tool belongs to.
    fn hasTool(d: *const Document, tool: Tool) bool {
        return switch (tool) {
            .view, .area => true,
            .crop => suits(d, .frame),
            .pick_base, .pick_white => suits(d, .film),
            .pick_wb => suits(d, .source),
            .chart => modes.of(d.edit.medium).light == .kelvin,
            .mask, .pick_tone, .pick_color => suits(d, .masks),
            .heal => suits(d, .heal),
            .guide => suits(d, .perspective),
            .strip => suits(d, .grade),
            .people => suits(d, .smart),
        };
    }

    fn setTool(a: *App, tool: Tool) void {
        if (!hasTool(a.doc orelse return, tool)) return a.notify("Not there for pictures in color yet", .{});
        // Tools need the panels around the picture.
        if (a.solo and tool != .view) a.setSolo(false);
        if (a.page == .loupe and tool != .view) a.setPage(.edit);
        // The crop tool shows the whole scan, so refit when entering or leaving.
        if ((a.tool == .crop) != (tool == .crop)) a.fitBoth();
        a.stopPainting();
        a.placing = null;
        a.mask_handle = .none;
        a.leveling = false;
        a.level_from = null;
        a.area_drag = null;
        switch (tool) {
            .view, .area => {},
            .crop => a.hide(.frame, false),
            .pick_base, .pick_white => a.hide(.film, false),
            .pick_wb => a.hide(.source, false),
            .chart => {
                a.hide(.source, false);
                a.chart_at = null;
                a.chart_drag = null;
            },
            .mask, .pick_tone, .pick_color => a.hide(.masks, false),
            .heal => {
                a.hide(.heal, false);
                a.reveal(.heal);
            },
            .guide => {
                a.hide(.perspective, false);
                a.guide_count = 0;
                a.guide_drag = null;
            },
            .strip => {
                a.hide(.grade, false);
                a.strip_press = null;
            },
            .people => a.hide(.smart, false),
        }
        a.selectHeal(null);
        a.forgetDust();
        a.heal_drag = .none;
        a.tool = tool;
    }

    /// Only the picture, over the whole screen: the one the program is on, or
    /// another that the user chose for it.
    fn setSolo(a: *App, on: bool) void {
        if (on == (a.solo or a.second)) return;
        if (!on) {
            a.leftFullscreen();
            _ = c.fc_set_fullscreen(false);
        } else if (c.fc_set_fullscreen(true)) {
            a.second = true;
            a.other = .{};
        } else {
            a.setTool(.view);
            a.solo = true;
            a.fit = true;
        }
    }

    /// Full screen ended, here or some other way.
    pub fn leftFullscreen(a: *App) void {
        if (a.solo) a.fit = true;
        a.solo = false;
        if (!a.second) return;
        if (a.mouse_bare) {
            a.ui.mouse = .{ .x = -1, .y = -1 };
            a.pointer = null;
            a.mouse_bare = false;
        }
        a.swapSurface(false);
        a.second = false;
        a.keys_bare = false;
    }

    // ---- two windows with the picture ------------------------------------------

    const Surface = struct {
        size: Vec = .{ .x = 0, .y = 0 },
        scale: f32 = 1,
        zoom: f32 = 1,
        center: Vec = .{ .x = 0, .y = 0 },
        fit: bool = true,
        /// The frame that `center` is in.
        geometry: ?geo.Geometry = null,
    };

    const Entered = struct { bare: bool };

    /// Deal with the window on the other screen, or with the program's own.
    /// Undone by `leave`.
    pub fn enter(a: *App, bare: bool) Entered {
        const was: Entered = .{ .bare = a.bare };
        const to = bare and a.second;
        const moves = a.mouse_bare != to;
        const ends = [2]?Vec{ a.ui.mouse, a.pointer };
        var spots: [2]?Vec = @splat(null);
        if (moves) {
            a.swapSurface(a.mouse_bare);
            if (a.doc != null and !a.inGrid()) for (ends, &spots) |end, *spot| if (end) |p| {
                if (a.viewer().contains(p)) spot.* = a.toFrame(p);
            };
        }
        a.swapSurface(to);
        if (moves) {
            a.updateFit();
            a.ui.mouse = if (spots[0]) |p| a.toScreen(p) else .{ .x = -1, .y = -1 };
            if (a.pointer != null) a.pointer = if (spots[1]) |p| a.toScreen(p) else a.viewer().center();
            a.mouse_bare = to;
        }
        return was;
    }

    pub fn leave(a: *App, was: Entered) void {
        a.swapSurface(was.bare and a.second);
    }

    fn swapSurface(a: *App, bare: bool) void {
        if (a.bare == bare) return;
        const now: ?geo.Geometry = if (a.doc) |d| a.shown(d).geometry else null;
        const o = a.other;
        a.other = .{ .size = a.size, .scale = a.scale, .zoom = a.zoom, .center = a.center, .fit = a.fit, .geometry = now };
        a.size = o.size;
        a.scale = o.scale;
        a.zoom = o.zoom;
        a.fit = o.fit;
        a.center = o.center;
        // Straightening turned the frame, so find the same spot again.
        if (now) |g| if (o.geometry) |old| if (!std.meta.eql(g, old)) {
            a.center = g.toFrame(old.toSource(o.center));
        };
        a.bare = bare;
    }

    fn fitBoth(a: *App) void {
        a.fit = true;
        a.other.fit = true;
    }

    fn setInvert(a: *App, invert: bool) void {
        if (!modes.of(a.doc.?.edit.medium).polarity) return a.notify("Only pictures of film can be negatives", .{});
        const d = a.doc.?;
        d.setInvert(invert) catch {};
    }

    // ---- view transform ------------------------------------------------------

    /// Where the controls on the right begin.
    fn right(a: *const App) f32 {
        return if (a.page == .edit or a.page == .print) a.size.x - inspector_w else a.size.x;
    }

    fn viewer(a: *const App) Rect {
        if (a.solo or a.bare) return .{ .x0 = 0, .y0 = 0, .x1 = a.size.x, .y1 = a.size.y };
        return .{ .x0 = if (a.browser.shown) browser.width else 0, .y0 = toolbar_h, .x1 = a.right(), .y1 = a.size.y - status_h };
    }

    fn updateFit(a: *App) void {
        const d = a.doc orelse return;
        if (!a.fit) return;
        const g = a.shown(d).geometry;
        const target = if (a.tool == .crop) g.bounds() else g.crop;
        const v = inset(a.viewer(), if (a.tool == .crop) 36 else if (a.solo or a.bare) 0 else 20);
        a.zoom = @max(1e-4, @min(v.width() / target.width(), v.height() / target.height()) * a.scale);
        a.center = target.center();
    }

    fn zoomTo(a: *App, zoom: f32, anchor: Vec) void {
        const f = a.toFrame(anchor);
        const z = std.math.clamp(zoom, 0.02, 16);
        const k = a.zoom / z;
        a.center = .{ .x = f.x - (f.x - a.center.x) * k, .y = f.y - (f.y - a.center.y) * k };
        a.zoom = z;
        a.fit = false;
    }

    fn toFrame(a: *const App, p: Vec) Vec {
        const m = a.viewer().center();
        const k = a.scale / a.zoom;
        return .{ .x = a.center.x + (p.x - m.x) * k, .y = a.center.y + (p.y - m.y) * k };
    }
    fn toScreen(a: *const App, p: Vec) Vec {
        const m = a.viewer().center();
        const k = a.zoom / a.scale;
        return .{ .x = m.x + (p.x - a.center.x) * k, .y = m.y + (p.y - a.center.y) * k };
    }
    fn rectToScreen(a: *const App, r: Rect) Rect {
        const p = a.toScreen(.{ .x = r.x0, .y = r.y0 });
        const q = a.toScreen(.{ .x = r.x1, .y = r.y1 });
        return .{ .x0 = p.x, .y0 = p.y, .x1 = q.x, .y1 = q.y };
    }

    // ---- drawing -----------------------------------------------------------------

    /// `second` for the window on the other screen, which has only the picture.
    pub fn render(a: *App, second: bool, w: f32, h: f32, scale: f32) void {
        const u = &a.ui;
        const kept = .{ u.mouse, a.pointer, a.mouse_bare, u.active };
        const was = a.enter(second);
        a.passive = a.mouse_bare != kept[2];
        // What is held belongs to the other window.
        if (a.passive and u.down) u.active = 1;
        u.quiet = a.passive;
        defer {
            if (a.passive) {
                u.mouse, a.pointer, a.mouse_bare, u.active = kept;
            }
            a.passive = false;
            u.quiet = false;
            a.leave(was);
        }
        a.size = .{ .x = w, .y = h };
        a.scale = scale;
        // Both screens have the letters of the program's.
        if (!a.bare) a.ui.ensureFonts(scale);
        a.followPanelTurn();
        a.ui.lit = a.panelLit();
        a.stepSwitch();
        a.refreshSome(if (a.gradual) .in(a.io, repair_slice) else null);
        if (a.mend != null or a.remade != null) c.fc_request_redraw_in(0);
        a.pointer_zone = null;
        // Not going by `compare`, which is only held for a moment.
        c.fc_show_wide_color(a.screen_colors != .srgb and if (a.doc) |d| !a.inGrid() and modes.of(d.edit.medium).channels == .three else false);
        c.fc_show_hdr(if (a.doc) |d| !a.inGrid() and a.shownHdr(d).enabled else false);
        if (a.browser.shown and !a.ui.down and a.panel_turn == null and !a.bare) a.updateThumb();
        a.layout(.{});

        var frame = std.mem.zeroes(c.FcFrame);
        frame.instances = a.ui.list.items.ptr;
        frame.count = a.ui.list.items.len;
        if (a.doc) |d| if (!a.inGrid()) {
            frame.has_image = true;
            const look = a.shown(d);
            const k = a.scale / a.zoom;
            const v = a.viewer();
            const m = v.center();
            frame.image = a.picture(&look, v, k, a.center.x - m.x * k, a.center.y - m.y * k);
            frame.own_before = a.beforeIsOwn(&look);
        };
        c.fc_submit(&frame);
    }

    /// How to draw the picture into `v`, in points of `k` pixels of the frame,
    /// the first of them at `tx`, `ty`.
    fn picture(a: *const App, look: *const Edit, v: Rect, k: f32, tx: f32, ty: f32) c.FcImageView {
        const g = look.geometry;
        const seen = look.view();
        const warp = seen.warp;
        const film = seen.film;
        const to_frame: geo.Projection = .{ .a = k, .d = k, .tx = tx, .ty = ty };
        const t = g.frameToSource().after(to_frame);
        const crop: Rect = .{ .x0 = (g.crop.x0 - tx) / k, .y0 = (g.crop.y0 - ty) / k, .x1 = (g.crop.x1 - tx) / k, .y1 = (g.crop.y1 - ty) / k };
        const edges = (if (a.compare) Vignette{} else look.vignette).over(crop);
        var image: c.FcImageView = .{
            .vignette_at = .{ edges.center.x, edges.center.y, edges.scale.x, edges.scale.y },
            .vignette = .{ edges.from, edges.to, edges.stops, 0 },
            .view = .{ v.x0, v.y0, v.x1, v.y1 },
            .to_source_x = .{ t.a / g.src_w, t.b / g.src_w, t.tx / g.src_w, 0 },
            .to_source_y = .{ t.c / g.src_h, t.d / g.src_h, t.ty / g.src_h, 0 },
            .to_source_w = .{ t.gx, t.gy, t.w, 0 },
            .crop = .{ crop.x0, crop.y0, crop.x1, crop.y1 },
            .proof = .{ if (a.printed() != null) 1 else 0, if (a.proof.warnings) 1 else 0, 0, 0 },
            .marks = .{ @floatFromInt(@backingInt(a.marked())), a.pointer_zone orelse -1, 0, 0 },
            .background = if (a.printed()) |p| .{ p[0], p[1], p[2], 1 } else if (a.solo or a.bare) .{ 0, 0, 0, 1 } else theme.viewer,
            .outside = if (a.tool == .crop) 0.3 else 0,
            .nearest = if (a.scale / k >= 2) 1 else 0,
            .lens_center = .{ warp.center.x, warp.center.y, g.src_w, g.src_h },
            .lens_k = .{ warp.k[0], warp.k[1], warp.k[2], warp.fill },
            .undistort = if (warp.active) warp.limit else 0,
            .film_center = .{ film.center.x, film.center.y, film.middle.x, film.middle.y },
            .film_k = .{ film.k[0], film.k[1], film.k[2], film.fill },
            .film_r = .{ film.inv_r2, film.limit, if (film.active) 1 else 0, 0 },
            .overlay = if (a.redMask(look)) |i| @floatFromInt(i + 1) else 0,
            .mask_scale = .{ g.src_w / (@as(f32, @floatFromInt(a.raster.w)) * a.raster.factor), g.src_h / (@as(f32, @floatFromInt(a.raster.h)) * a.raster.factor) },
            .mask_count = @floatFromInt(a.curves.count),
            .split = if (a.splitArea()) |r| std.math.lerp(v.x0, v.x1, a.splitIn(r)) else -1e6,
        };
        const s = a.strip;
        // By what is on the GPU, as the strip may just have been changed.
        if (a.shown_grades) |bands| {
            image.strip_line = .{ s.from.x, s.from.y, s.to.x, s.to.y };
            image.strip = .{ @floatFromInt(bands.len), 0, @floatFromInt(a.curves.count + 1), 0 };
        } else if (a.tool == .strip and !a.compare and s.tests == .exposure) {
            image.strip_line = .{ s.from.x, s.from.y, s.to.x, s.to.y };
            image.strip = .{ @floatFromInt(s.steps), strip_mod.shift(s.step, look.tone.invert), 0, 0 };
        }
        if (a.ahead != 0) if (a.doc.?.flecks) |f| {
            const cell: f32 = @floatFromInt(f.cell);
            // Before editing is the same light unless it has pixels of its own.
            const own = a.beforeIsOwn(look);
            image.mottle = .{ a.ahead, if (own) 0 else a.ahead, g.src_w / (cell * @as(f32, @floatFromInt(f.w))), g.src_h / (cell * @as(f32, @floatFromInt(f.h))) };
        };
        // Marks are about the tones themselves, and paper is never brighter
        // than its white.
        if (!a.compare and a.marks == .none and a.printed() == null) {
            var best: f32 = 1;
            const room = c.fc_hdr_room(&best);
            image.hdr = hdr.of(&a.curves.tables[0], look.tone.invert, look.hdr, room);
            if (a.shown_grades) |bands| for (image.strip_hdr[0..bands.len], 0..) |*x, i| {
                x.* = hdr.of(&a.strip_tables[i * (a.curves.count + 1)], look.tone.invert, look.hdr, room);
            };
            const guide = &a.raster.reading.guide;
            if (a.shown_layers[c.FC_LAYER_GUIDE]) image.hdr_smooth = .{ look.hdr.smooth, 0, g.src_w / (@as(f32, @floatFromInt(guide.w)) * guide.factor), g.src_h / (@as(f32, @floatFromInt(guide.h)) * guide.factor) };
            image.hdr_smooth[1] = hdr.dimming(look.hdr, room);
            // In color the tables have the rest of it.
            if (a.doc) |d| if (inColor(d)) {
                const own = a.shownHdr(d);
                if (own.enabled) image.hdr[2] = @log2(@max(room, 1));
                image.hdr_smooth = .{ 0, hdr.dimming(own, room), 0, 0 };
                const calm = &a.calm;
                if (calm.w > 0) image.hdr_smooth = .{ own.smooth, hdr.dimming(own, room), g.src_w / (@as(f32, @floatFromInt(calm.w)) * calm.factor), g.src_h / (@as(f32, @floatFromInt(calm.h)) * calm.factor) };
            };
        }
        const shape = a.curves.shape;
        const l = &a.layers;
        if (a.curves.any_local and l.bands.len > 0) {
            image.detail = .{ shape.masking, shape.keep_edges, if (shape.invert) 1 else 0, 1 };
            image.detail_tone = .{ shape.base, shape.range, g.src_w / (@as(f32, @floatFromInt(l.w)) * l.factor), g.src_h / (@as(f32, @floatFromInt(l.h)) * l.factor) };
            for (a.curves.mixes[0 .. a.curves.count + 1], 0..) |x, i| {
                image.mix_a[i] = .{ x.sharpen, x.blur, x.texture, x.clarity };
                image.mix_b[i] = .{ x.dehaze, 0, 0, 0 };
            }
        }
        const b = &a.color_layers.base;
        if (b.bands.len > 0) if (a.doc) |d| if (inColor(d)) {
            const done = a.finishedLook(d);
            const of = detail.InColors.shapeOf(done.detail);
            image.detail = .{ of.masking, of.keep_edges, 1, 1 };
            image.detail_tone = .{ of.base, of.range, g.src_w / (@as(f32, @floatFromInt(b.w)) * b.factor), g.src_h / (@as(f32, @floatFromInt(b.h)) * b.factor) };
            for (image.mix_a[0 .. done.masks.len + 1], image.mix_b[0 .. done.masks.len + 1], 0..) |*x, *y, i| {
                const m = color.mixOf(&done, if (i == 0) null else i - 1);
                x.* = .{ m.sharpen, m.blur, m.texture, m.clarity };
                y.* = .{ m.dehaze, 0, 0, 0 };
            }
        };
        if (a.curves.any_fog) {
            image.detail_tone[0] = shape.base;
            image.mix_b[0][1] = 1;
            for (a.curves.fogs[0..a.curves.count], image.mix_b[1..][0..a.curves.count]) |f, *x| x[1] = f;
        }
        return image;
    }

    const Whole = struct { image: c.FcImageView, w: f32, h: f32, own_before: bool };

    /// The picture as it is shown, with what is marked in red, but whole and
    /// without anything drawn on top. `part` is the part of it to take, in
    /// fractions, and `longest` how many pixels its long side has at most.
    pub fn wholePicture(a: *App, d: *const Document, part: Rect, longest: f32) Whole {
        a.refresh();
        const look = a.shown(d);
        const full = look.geometry.crop;
        const crop: Rect = .{
            .x0 = std.math.lerp(full.x0, full.x1, part.x0),
            .y0 = std.math.lerp(full.y0, full.y1, part.y0),
            .x1 = std.math.lerp(full.x0, full.x1, part.x1),
            .y1 = std.math.lerp(full.y0, full.y1, part.y1),
        };
        const k = @max(1, @max(crop.width(), crop.height()) / longest);
        const w = @max(1, @round(crop.width() / k));
        const h = @max(1, @round(crop.height() / k));
        const all: Rect = .{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h };
        var image = a.picture(&look, all, k, crop.x0, crop.y0);
        image.crop = .{ -1, -1, w + 1, h + 1 }; // rounding leaves no line at the edges
        image.outside = 0;
        image.nearest = 0;
        image.marks[1] = -1; // where the pointer happens to be
        a.moveSplit(&image, k, crop.x0);
        return .{ .image = image, .w = w, .h = h, .own_before = a.beforeIsOwn(&look) };
    }

    /// Puts the split where it is in the window, in a picture drawn as by `picture`.
    fn moveSplit(a: *const App, image: *c.FcImageView, k: f32, tx: f32) void {
        const r = a.splitArea() orelse return;
        const v = a.viewer();
        const x = std.math.lerp(v.x0, v.x1, a.splitIn(r));
        image.split = (a.center.x + (x - v.center().x) * a.scale / a.zoom - tx) / k;
    }

    /// The same whole picture as large as it gets in the middle of a frame of
    /// video. Black around it, or the color of the paper while proofing. Goes
    /// by what the last `render` brought up to date.
    pub fn videoPicture(a: *const App, w: f32, h: f32) ?Whole {
        const d = a.doc orelse return null;
        const look = a.shown(d);
        const crop = look.geometry.crop;
        const k = @max(crop.width() / w, crop.height() / h);
        if (!(k > 0)) return null;
        const tx = crop.center().x - w * k / 2;
        const ty = crop.center().y - h * k / 2;
        var image = a.picture(&look, .{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h }, k, tx, ty);
        if (a.printed() == null) image.background = .{ 0, 0, 0, 1 };
        image.outside = 0;
        image.nearest = 0;
        image.marks[1] = -1; // where the pointer happens to be
        a.moveSplit(&image, k, tx);
        return .{ .image = image, .w = w, .h = h, .own_before = a.beforeIsOwn(&look) };
    }

    fn copyPicture(a: *App, d: *const Document) void {
        const p = a.wholePicture(d, .{ .x0 = 0, .y0 = 0, .x1 = 1, .y1 = 1 }, 2048);
        if (c.fc_copy_picture(&p.image, p.own_before, @intFromFloat(p.w), @intFromFloat(p.h))) a.notify("Copied the preview, {d:.0} × {d:.0} pixels", .{ p.w, p.h }) else a.notify("The preview could not be copied", .{});
    }

    /// Scroll the side panel so that this place in it comes into view.
    pub fn scrollTo(a: *App, r: Rect, clip: Rect) void {
        if (r.x0 >= a.size.x - inspector_w) a.inspector_scroll += r.center().y - clip.center().y;
    }

    /// Whether something is still being worked on in the background.
    pub fn isBusy(a: *const App) bool {
        return a.browser.busy() or a.loader != null or a.reading != null or a.batch != null or a.pasting != null or a.exporting != null or a.asked != null or a.measuring != null or a.scanner != null or a.finding != null or a.fogging != null or a.denoising != null or a.look_search != null or a.mend != null or a.remade != null or a.switching != null or a.print.busy();
    }

    /// Bring everything derived from the edit up to date.
    fn refresh(a: *App) void {
        a.refreshSome(null);
    }

    /// The same, but if there are many repairs to make, the picture stays as it was
    /// until a later call has made the last of them.
    fn refreshSome(a: *App, until: ?document.Until) void {
        a.remade = null;
        const d = a.doc orelse return;
        // The brush may have been used on a picture in another mode.
        if (!modes.of(d.edit.medium).repairs.get(a.healing)) a.setHealing(.film);
        if (!modes.of(d.edit.medium).grades) a.strip.tests = .exposure;
        a.stepMend(until);
        if (a.seen_edit) |seen| {
            // Using a hidden tool brings it back, or nothing would happen.
            for (Section.tools) |s| if (settings.differs(s, &seen, &d.edit)) {
                a.bypassed = false;
                a.hide(s, false);
                a.thumb_stale = true;
            };
            // It belongs to no tool.
            if (seen.medium != d.edit.medium) a.thumb_stale = true;
            // It may see something else then.
            if (seen.medium != d.edit.medium or seen.tone.invert != d.edit.tone.invert) a.forgetParts();
            // Hardly anything is found in a picture on its side.
            if (seen.geometry.turns != d.edit.geometry.turns) a.forgetMisses();
            a.hidden_masks = bypass.follow(a.hidden_masks, &seen.masks, &d.edit.masks);
            a.hidden_mask_tools = bypass.followTools(&a.hidden_mask_tools, &seen.masks, &d.edit.masks);
            a.hidden_looks = bypass.followLooks(a.hidden_looks, &seen.smart, &d.edit.smart);
        }
        a.seen_edit = d.edit;
        if (a.finding) |f| if (!sameScan(d.edit.rendered(), f.scan)) {
            a.forgetDust();
            a.notify("The search stopped, as the scan was changed", .{});
        };
        if (a.fogging) |f| if (!sameFog(fogOf(d), f.of)) {
            a.stopFog();
            a.notify("The search stopped, as the picture was changed", .{});
        };
        const look = a.shown(d);
        a.ahead = 0;
        // The GPU holds one or the other.
        if (inColor(d) != (a.shown_colors != null)) a.shown_source = null;
        // Another picture may need the same as the last one.
        if (!inColor(d) or a.shown_source == null) a.shown_colors = null;
        var stale = false;
        // Film says which way vignetting goes, but hiding it does not change
        // the light.
        var light = look;
        light.tone.invert = d.edit.tone.invert;
        if (a.compare) {
            light.heal = heal.none;
            light.mottle = .{};
        }
        var rendered = light.rendered();
        if (a.gradual and (a.ui.down or a.panel_turn != null)) rendered.source = quickest(rendered.source, d.rendered.source);
        if (a.dragsMottle(d, rendered)) |stops| {
            a.ahead = stops;
        } else if (a.mend != null) {
            // The pixels are ahead of the edit.
        } else if (a.shown_source == null or !std.meta.eql(a.shown_source.?, rendered) or !std.meta.eql(d.rendered, rendered)) render: {
            // There has to be a picture to show meanwhile.
            if (!d.renderSome(rendered, if (a.shown_source == null) null else until)) {
                a.remade = d.repairedShare(rendered.heal);
                break :render;
            }
            const part = d.takeChanged();
            const whole = part.width() == d.source.info.width and part.height() == d.source.info.height;
            if (inColor(d)) {
                // It gets the colors, below.
            } else if (a.shown_source == null or whole) {
                if (!c.fc_upload_image(d.pixels.ptr, d.source.info.width, d.source.info.height)) return;
            } else if (!part.isEmpty()) c.fc_update_image(d.pixels.ptr, @intCast(part.x0), @intCast(part.y0), @intCast(part.width()), @intCast(part.height()));
            a.shown_source = rendered;
            a.layers_stale = true;
            a.guide_stale = true;
            stale = true;
        }
        if (inColor(d)) {
            if (a.refreshColors(d)) stale = true;
            a.refreshColorLayers(d);
            a.refreshCalm(d);
        } else {
            a.forgetCalm();
            a.color_layers.deinit();
            a.color_layers_of = null;
            if (!a.compare and a.refreshLayers(d, look.layers())) stale = true;
        }
        a.refreshBefore(d, &look);
        a.seekParts(d);
        const local: masks.List = if (a.compare) .{} else look.masks;
        var params: ShownTone = .{
            .tone = a.visibleTone(&look),
            .detail = if (a.compare) .{} else look.detail,
            .presence = if (a.compare) .{} else look.presence,
            .vignette = if (a.compare) .{} else look.vignette,
            .count = local.len,
        };
        // Only the layers go by these, and not the tables or the scopes.
        params.detail.radius = 0;
        params.detail.blur_radius = 0;
        for (local.slice(), params.grades[0..local.len]) |m, *g| g.* = m.grade;
        if (a.shown_tone == null or !std.meta.eql(a.shown_tone.?, params)) {
            a.curves.bake(params.tone, params.detail, params.presence, &local);
            a.shown_tone = params;
            a.uploadCurves(&params.tone, &local, a.testedGrades(d));
            stale = true;
        } else {
            const grades = a.testedGrades(d);
            if (!std.meta.eql(a.shown_grades, grades)) a.uploadCurves(&params.tone, &local, grades);
        }
        const tint: toning.Toning = if (a.compare or look.toning.isNeutral()) .{} else look.toning;
        if (a.shown_toning == null or !std.meta.eql(a.shown_toning.?, tint)) {
            const table: toning.Table = .of(tint);
            c.fc_upload_toning(&table.data[0], toning.Table.size * 4);
            a.shown_toning = tint;
        }
        if (a.proofing) a.refreshProof(look.toning);
        // In color the tones are finished with them already, but the shader needs
        // to know where they are.
        const placed: masks.List = if (inColor(d)) a.finishedLook(d).masks else local;
        if (!a.compare) a.refreshGuide(d, &placed, look.hdr.enabled and look.hdr.smooth > 0);
        if (!a.compare) a.refreshHues(d, &placed);
        for (placed.slice(), 0..) |m, i| {
            const live: ?masks.Stroke = if (a.painting and a.mask == i) a.liveStroke() else null;
            if (!(a.raster.draw(i, m, live) catch continue)) continue;
            c.fc_upload_mask(@intCast(i), a.raster.layers[i].cover.ptr, @intCast(a.raster.w), @intCast(a.raster.h));
            stale = true;
        }
        const view = look.view();
        if (a.shown_view == null or !std.meta.eql(a.shown_view.?, view)) {
            a.shown_view = view;
            stale = true;
        }
        const area = a.measuredArea(view.geometry) orelse view.geometry.crop;
        if (a.shown_area == null or !std.meta.eql(a.shown_area.?, area)) {
            a.shown_area = area;
            stale = true;
        }
        if (stale) {
            const coarse = a.layers.coarse();
            a.scopes.update(d.seen() orelse &d.proxy, &a.curves, &a.raster, &coarse, view, area, params.vignette, if (inColor(d)) &d.colors.?.done else null);
            c.fc_upload_waveform(&a.scopes.waveform, analysis.Scopes.wave_w, analysis.Scopes.wave_h);
            a.traces_stale = true;
        }
        if (inColor(d)) a.refreshTraces(d, view, area, params.vignette);
    }

    fn refreshTraces(a: *App, d: *const Document, view: geo.View, area: Rect, vignette: Vignette) void {
        const choice = a.scopes_shown;
        if (!a.traces_stale or choice.wave == .grey and !choice.vectors) return;
        const done = d.finished() orelse return;
        const Traces = color_scopes.Traces;
        if (a.traces == null) a.traces = a.gpa.create(Traces) catch return a.notify("Not enough memory for the scopes", .{});
        const t = a.traces.?;
        t.update(done, view, area, vignette, choice);
        if (choice.wave != .grey) c.fc_upload_scope(c.FC_SCOPE_WAVE, &t.wave[0], Traces.wave_w, Traces.wave_h);
        if (choice.vectors) c.fc_upload_scope(c.FC_SCOPE_VECTORS, &t.vectors[0], Traces.side, Traces.side);
        a.traces_stale = false;
    }

    pub fn measureIn(a: *App, gamut: fwg.Gamut) void {
        if (a.measured_colors == gamut) return;
        a.measured_colors = gamut;
        c.fc_request_redraw_in(0);
    }

    pub fn showScopes(a: *App, choice: color_scopes.Shown) void {
        if (std.meta.eql(a.scopes_shown, choice)) return;
        a.scopes_shown = choice;
        a.traces_stale = true;
        c.fc_request_redraw_in(0);
    }

    pub fn exportIn(a: *App, gamut: fwg.Gamut) void {
        if (a.export_colors == gamut) return;
        a.export_colors = gamut;
        c.fc_request_redraw_in(0);
    }

    fn chooseScopes(a: *App, choice: color_scopes.Shown) void {
        var buf: [32]u8 = undefined;
        c.fc_set_setting("scopes", choice.format(&buf).ptr);
        a.showScopes(choice);
    }

    /// Returns whether the picture in color is another one now.
    fn refreshColors(a: *App, d: *Document) bool {
        if (a.proofing) a.refreshColorProof();
        const dragging = a.gradual and (a.ui.down or a.panel_turn != null);
        a.seekNoise(d, dragging);
        const look = a.finishedLook(d);
        // While a slider moves, the scan can wait. Somebody who holds an eye is looking at it.
        d.drawColors(&look, dragging and a.held_eye == null, a.measured_colors) catch {
            a.notify("Not enough memory for color", .{});
            return false;
        };
        const s = &d.colors.?;
        var changed = false;
        const part = s.repairs.for_gpu;
        s.repairs.for_gpu = .{};
        if (a.shown_colors == null or !std.meta.eql(a.shown_colors, s.held)) {
            if (!c.fc_upload_colors(s.planes[0].ptr, s.planes[1].ptr, s.planes[2].ptr, d.source.info.width, d.source.info.height)) return false;
            a.shown_colors = s.held;
            a.shown_finish = null;
            changed = true;
        } else if (!part.isEmpty()) {
            c.fc_update_colors(s.planes[0].ptr, s.planes[1].ptr, s.planes[2].ptr, @intCast(part.x0), @intCast(part.y0), @intCast(part.width()), @intCast(part.height()));
            changed = true;
        }
        const strip: ?Strip = if (a.tool == .strip and !a.compare) a.strip else null;
        var finished = color.Finish.from(&d.source, &look, s.held.?.wb);
        a.goes_above = finished.goesAbove();
        var wanted: ShownFinish = .{ .key = s.drawn.?, .strip = strip, .gamut = a.screen_colors, .measured = a.measured_colors, .stops = finished.hdr_stops, .shine = if (finished.shine) |*of| .{ of.start, of.color } else null };
        // Changes the scan, not the tables, but what the scopes show.
        const presence = wanted.key.presence;
        wanted.key.presence = .{};
        if (a.shown_presence == null or !std.meta.eql(a.shown_presence.?, presence)) changed = true;
        a.shown_presence = presence;
        if (a.shown_finish) |now| if (std.meta.eql(now, wanted)) return changed;
        // Large for the stack, and rarely needed.
        const bands = if (strip) |of| of.count() else 1;
        const normal = bands * (1 + look.masks.len);
        const above = finished.hdr_stops > 0;
        const own: []color.Curves = if (strip == null and !above) &.{} else a.gpa.alloc(color.Curves, if (above) 2 * normal else normal) catch {
            a.notify("Not enough memory for color", .{});
            return changed;
        };
        defer a.gpa.free(own);
        const curves = if (own.len == 0) s.curves else own;
        if (own.len > 0) {
            if (strip == null) @memcpy(own[0..normal], s.curves);
            const first = if (strip == null) normal else 0;
            parallel.rows(own.len - first, ColorBands{ .curves = own, .first = first, .normal = normal, .bands = bands, .app = a, .source = &d.source, .look = &look }, ColorBands.bake);
        }
        // A table is large, and stays while the sliders move.
        const look_at = if (finished.look) |*l| l.address() else 0;
        if (a.shown_look == null or a.shown_look.? != look_at) {
            if (finished.look) |*t| {
                const values = t.forShader(a.gpa) catch {
                    a.notify("Not enough memory for color", .{});
                    return changed;
                };
                defer a.gpa.free(values);
                c.fc_upload_color_look(values.ptr, values.len);
            } else c.fc_upload_color_look(&camera_profile.Table.none, camera_profile.Table.none.len);
            a.shown_look = look_at;
        }
        finished.gamut = a.screen_colors;
        finished.measured = a.measured_colors;
        const finish = finished.forShader(bands, .window);
        c.fc_upload_color_finish(&finish, &finished.forShader(bands, .video), &finished.forShader(bands, .hdr_video), @ptrCast(curves.ptr), curves.len * color.Curves.floats);
        a.shown_finish = wanted;
        return true;
    }
    const ShownFinish = struct { key: color.Key, strip: ?Strip, gamut: fwg.Gamut, measured: fwg.Gamut, stops: f32, shine: ?[2]f32 };
    const ColorBands = struct {
        /// Those of the normal picture, then as many for HDR if it has that.
        curves: []color.Curves,
        /// The first to make.
        first: usize,
        normal: usize,
        bands: usize,
        app: *const App,
        source: *const mono.Source,
        look: *const Edit,

        fn bake(b: ColorBands, from: usize, to: usize) void {
            const each = 1 + b.look.masks.len;
            for (b.curves[b.first..][from..to], b.first + from..) |*curves, n| {
                const i = n % b.normal;
                const look = if (b.bands > 1) b.app.bandLook(b.look, i / each) else b.look.*;
                const finish: color.Finish = .of(b.source, &look);
                if (n < b.normal) curves.bakeOne(&finish, i % each) else curves.bakeAbove(&finish, i % each);
            }
        }
    };

    /// The edit that finishes the picture in color on the screen. While
    /// comparing, that is the scan as it came from the camera.
    fn finishedLook(a: *const App, d: *const Document) Edit {
        var look = a.unhidden(d);
        if (a.compare) {
            look.colors.measured = false;
            look.masks = .{};
            look.heal = heal.none;
            look.detail = .{};
            look.presence = .{};
            look.wheels = .{};
            look.chroma = .{};
            look.slices = .{};
            look.channel_curves = .{};
            look.tone = .{ .invert = look.tone.invert, .toe = color.soft_end, .shoulder = color.soft_end };
        }
        return look;
    }

    /// `look` as band `i` of the test strip has it.
    fn bandLook(a: *const App, look: *const Edit, i: usize) Edit {
        var out = look.*;
        switch (a.strip.tests) {
            .exposure => out.tone.exposure += a.strip.offset(i),
            .grade => {}, // not in color
        }
        return out;
    }

    /// The grades of the test strip, if it is one of grades.
    fn testedGrades(a: *const App, d: *const Document) ?strip_mod.Grades {
        if (a.tool != .strip or a.compare or a.strip.tests != .grade) return null;
        return a.strip.grades(d.edit.tone.printing.grade);
    }

    /// The tone tables for the GPU: those of the picture, or for each band of
    /// the test strip those on its grade.
    fn uploadCurves(a: *App, p: *const tone.Params, list: *const masks.List, grades: ?strip_mod.Grades) void {
        a.shown_grades = null;
        if (grades) |g| bands: {
            const each = list.len + 1;
            if (a.strip_tables.len != g.len * each) {
                a.gpa.free(a.strip_tables);
                a.strip_tables = &.{};
                a.strip_tables = a.gpa.alloc(tone.Lut, g.len * each) catch {
                    a.notify("Not enough memory for a strip of grades", .{});
                    break :bands;
                };
            }
            parallel.rows(g.len, Bands{ .tables = a.strip_tables, .each = each, .tone = p, .list = list, .grades = &g }, Bands.bake);
            c.fc_upload_curve(&a.strip_tables[0].data, a.strip_tables.len * tone.Lut.size);
            a.shown_grades = g;
            return;
        }
        c.fc_upload_curve(&a.curves.tables[0].data, (list.len + 1) * tone.Lut.size);
    }
    const Bands = struct {
        tables: []tone.Lut,
        each: usize,
        tone: *const tone.Params,
        list: *const masks.List,
        grades: *const strip_mod.Grades,

        fn bake(b: Bands, from: usize, to: usize) void {
            for (from..to) |i| {
                var p = b.tone.*;
                p.printing = .{ .grade = b.grades.list[i] };
                masks.Curves.bakeTables(b.tables[i * b.each ..][0..b.each], p, b.list);
            }
        }
    };

    fn refreshProof(a: *App, tint: toning.Toning) void {
        var want: proof.Key = .{ .choice = a.proof, .toning = if (tint.isNeutral()) .{} else tint };
        want.choice.paper = a.paper();
        if (a.shown_proof) |now| if (std.meta.eql(now, want)) return;
        a.shown_proof = want;
        a.proof_table = proof.Table.of(want) catch null;
        if (a.proof_table) |*t| c.fc_upload_proof(&t.data[0], proof.Table.size * 4);
    }

    fn refreshColorProof(a: *App) void {
        var want = a.proof;
        want.paper = a.paper();
        // The shader marks them.
        want.warnings = false;
        if (a.shown_color_proof) |now| if (std.meta.eql(now, want)) return;
        a.shown_color_proof = want;
        if (a.color_proof) |t| a.gpa.destroy(t);
        a.color_proof = proof.InColors.of(a.gpa, &want) catch null;
        if (a.color_proof) |t| c.fc_upload_color_proof(&t.grids[0][0][0], t.grids.len * proof.InColors.nodes * 4);
    }

    /// What masks limited to some tones read them from. Hiding *Film* does not
    /// move such a mask.
    /// The tones without grain, for masks and, if `shine`, for HDR on the GPU.
    fn refreshGuide(a: *App, d: *const Document, list: *const masks.List, shine: bool) void {
        const r = &a.raster.reading;
        r.tone = d.edit.tone;
        var changed = false;
        if (!list.readsTones() and !shine) {
            r.guide.deinit(a.gpa);
        } else if (r.guide.data.len == 0 or a.guide_stale and !a.ui.down) {
            // As with the layers, the last one is good enough during a drag.
            r.guide.deinit(a.gpa);
            r.stamp +%= 1;
            a.guide_stale = false;
            changed = true;
            r.guide = detail.Guide.of(a.gpa, d.pixels, d.source.info.width) catch blk: {
                a.notify("Not enough memory to go by tones without grain", .{});
                break :blk .{};
            };
        }
        const g = &r.guide;
        const there = shine and g.data.len > 0;
        if (!there or !changed and a.shown_layers[c.FC_LAYER_GUIDE]) return a.sendLayer(c.FC_LAYER_GUIDE, g.data.ptr, there, false, g.w, g.h);
        const small = a.gpa.alloc(f16, g.data.len) catch return a.sendLayer(c.FC_LAYER_GUIDE, g.data.ptr, false, false, 0, 0);
        defer a.gpa.free(small);
        for (small, g.data) |*o, v| o.* = @floatCast(v);
        a.sendLayer(c.FC_LAYER_GUIDE, small.ptr, true, true, g.w, g.h);
    }

    /// The colors that masks limited to some go by.
    fn refreshHues(a: *App, d: *const Document, list: *const masks.List) void {
        const r = &a.raster.reading;
        if (!inColor(d) or !list.readsColors()) {
            if (!r.hues.isEmpty()) r.setHues(a.gpa, .{});
            a.hues_of = null;
            return;
        }
        const s = if (d.colors) |*s| s else return;
        const look = a.finishedLook(d);
        const want: color.Origin = .of(&look, s.held orelse return);
        if (!r.hues.isEmpty()) {
            if (a.hues_of) |now| if (std.meta.eql(now, want)) return;
            // As with tones, the last ones are good enough during a drag.
            if (a.hues_of != null and (a.ui.down or a.panel_turn != null)) return;
        }
        a.hues_of = want;
        r.setHues(a.gpa, d.huesOf(a.gpa, &look) catch blk: {
            a.notify("Not enough memory to go by colors", .{});
            break :blk .{};
        });
    }

    /// While something is dragged that needs the demosaic again, the quick one will do. What
    /// is there already stays as it is.
    fn quickest(want: mono.Settings, now: mono.Settings) mono.Settings {
        var out = want;
        out.demosaic = now.demosaic;
        if (!std.meta.eql(out, now)) out.demosaic = .linear;
        return out;
    }

    /// While the amount of mottle to take away is being changed, the GPU does it,
    /// as doing it properly takes all repairs again. How much it has to add.
    fn dragsMottle(a: *App, d: *Document, want: Rendered) ?f32 {
        if (!a.ui.down or a.shown_source == null or !std.meta.eql(a.shown_source.?, d.rendered)) return null;
        if (std.meta.eql(d.rendered.mottle, want.mottle)) return null;
        const stops = d.mottleAhead(want) orelse return null;
        if (a.shown_flecks == null or a.shown_flecks.? != d.flecks_stamp) {
            const f = d.flecks.?;
            const small = a.gpa.alloc(f16, f.data.len) catch return null;
            defer a.gpa.free(small);
            for (small, f.data) |*o, v| o.* = @floatCast(v);
            c.fc_upload_layer(c.FC_LAYER_MOTTLE, small.ptr, @intCast(f.w), @intCast(f.h));
            a.shown_flecks = d.flecks_stamp;
        }
        return stops;
    }

    /// Returns whether anything that can be seen from afar did change.
    fn refreshLayers(a: *App, d: *const Document, need: detail.Need) bool {
        const l = &a.layers;
        // While something is dragged that changes the pixels a little, the
        // layers are still good enough.
        const again = a.layers_stale;
        if (again and a.ui.down and l.bands.len > 0 and l.have.invert == need.invert and a.made_radii[c.FC_LAYER_FINE] == need.sharpen and a.made_radii[c.FC_LAYER_SOFT] == need.blur) return false;
        // Those of single pixels are made on the GPU, from the picture it has.
        const did = l.update(d.pixels, d.source.info.width, .{ .any = need.any, .invert = need.invert }, again) catch blk: {
            l.deinit();
            a.notify("Not enough memory for sharpening and local contrast", .{});
            break :blk detail.Layers.Changed{};
        };
        a.layers_stale = false;
        const there = l.bands.len > 0;
        a.sendLayer(c.FC_LAYER_BANDS, l.bands.ptr, there, did.bands, l.w, l.h);
        const radii = if (there) [2]f32{ need.sharpen, need.blur } else @as([2]f32, @splat(0));
        a.makeLayer(c.FC_LAYER_FINE, radii[0], &detail.recipe(.fine, detail.only(0), radii[0], detail.all_light), again);
        a.makeLayer(c.FC_LAYER_SOFT, radii[1], &detail.recipe(.soft, detail.only(0), radii[1], detail.all_light), again);
        for ([_]usize{ c.FC_LAYER_SOFT_GREEN, c.FC_LAYER_SOFT_BLUE }) |which| a.dropLayer(which);
        return did.bands;
    }

    /// The layers of a picture in color. The scopes have small ones of their own, from
    /// `Document.drawColors`.
    fn refreshColorLayers(a: *App, d: *const Document) void {
        const l = &a.color_layers;
        a.layers.deinit();
        a.layers_stale = true;
        const s = if (d.colors) |*s| s else return;
        const look = a.finishedLook(d);
        const need = color.layersFor(&look);
        const tones = color.tonesFor(&.of(&d.source, &look), &look);
        const again = a.color_layers_of != s.stamp;
        // As with the others, the last ones are good enough during a drag.
        if (again and a.color_layers_of != null and a.ui.down and l.base.bands.len > 0 and a.made_radii[c.FC_LAYER_FINE] == need.sharpen and a.made_radii[c.FC_LAYER_SOFT] == need.blur and (l.tones == null) == (tones == null)) return;
        const planes: [3][]const f16 = .{ s.planes[0], s.planes[1], s.planes[2] };
        const full = color.fullAt(&d.edit, s.held.?.wb);
        // Those of single pixels are made on the GPU, from the scan it has.
        const did = l.update(planes, full, d.source.info.width, .{ .any = need.any }, tones, again) catch blk: {
            a.notify("Not enough memory for detail and presence", .{});
            break :blk detail.InColors.Changed{};
        };
        a.color_layers_of = s.stamp;
        const b = &l.base;
        a.sendLayer(c.FC_LAYER_BANDS, b.bands.ptr, b.bands.len > 0, did.base.bands, b.w, b.h);
        const radii = if (b.bands.len > 0) [2]f32{ need.sharpen, need.blur } else @as([2]f32, @splat(0));
        a.makeLayer(c.FC_LAYER_FINE, radii[0], &detail.recipe(.fine, detail.InColors.light, radii[0], full), again);
        for ([_]usize{ c.FC_LAYER_SOFT, c.FC_LAYER_SOFT_GREEN, c.FC_LAYER_SOFT_BLUE }, 0..) |which, k| a.makeLayer(which, radii[1], &detail.recipe(.soft, detail.only(k), radii[1], full), again);
    }

    /// For *Smooth grain* of film in color in HDR.
    fn refreshCalm(a: *App, d: *const Document) void {
        const s = if (d.colors) |*s| s else return a.forgetCalm();
        const own = a.shownHdr(d);
        if (!own.enabled or !(own.smooth > 0) or d.edit.medium != .color_film) return a.forgetCalm();
        const negative = d.edit.tone.invert;
        // As with the layers, the last one is good enough during a drag.
        if (a.calm_of == s.stamp and a.calm_negative == negative or a.calm_of != null and a.ui.down) return;
        a.calm.deinit(a.gpa);
        a.calm_of = s.stamp;
        a.calm_negative = negative;
        a.makeCalm(s.planes, d.source.info.width, negative) catch {
            a.calm.deinit(a.gpa);
            a.notify("Not enough memory for Smooth grain", .{});
        };
        a.sendLayer(c.FC_LAYER_CALM, undefined, a.calm.w > 0 and a.shown_layers[c.FC_LAYER_CALM], false, 0, 0);
    }
    fn makeCalm(a: *App, planes: color.Planes, w: usize, negative: bool) !void {
        a.calm = try .of(a.gpa, .{ planes[0], planes[1], planes[2] }, w, negative);
        const small = try a.gpa.alloc([4]f16, a.calm.texels.len);
        defer a.gpa.free(small);
        for (small, a.calm.texels) |*to, texel| for (to, texel) |*o, v| {
            o.* = @floatCast(v);
        };
        a.sendLayer(c.FC_LAYER_CALM, small.ptr, true, true, a.calm.w, a.calm.h);
    }
    fn forgetCalm(a: *App) void {
        a.calm.deinit(a.gpa);
        a.calm_of = null;
        a.dropLayer(c.FC_LAYER_CALM);
    }

    /// Has the GPU make a layer of single pixels, or drop it if the radius is 0.
    fn makeLayer(a: *App, which: usize, radius: f32, recipe: *const c.FcLayerRecipe, again: bool) void {
        if (radius == 0) return a.dropLayer(which);
        if (!again and a.made_radii[which] == radius) return;
        a.made_radii[which] = radius;
        a.shown_layers[which] = true;
        if (c.fc_make_layer(@intCast(which), recipe)) return;
        a.dropLayer(which);
        a.made_radii[which] = radius; // not to try again in each frame of a drag
        a.notify("Not enough memory for sharpening and blur", .{});
    }
    fn dropLayer(a: *App, which: usize) void {
        a.made_radii[which] = 0;
        if (a.shown_layers[which]) c.fc_upload_layer(@intCast(which), null, 0, 0);
        a.shown_layers[which] = false;
    }
    fn sendLayer(a: *App, which: usize, data: *const anyopaque, there: bool, changed: bool, w: usize, h: usize) void {
        if (there and (changed or !a.shown_layers[which])) {
            c.fc_upload_layer(@intCast(which), data, @intCast(w), @intCast(h));
        } else if (!there and a.shown_layers[which]) c.fc_upload_layer(@intCast(which), null, 0, 0);
        a.shown_layers[which] = there;
    }

    /// Whether "before" differs in more than tone.
    /// `finishedLook` before editing, for the left of the split.
    fn refreshBeforeColors(a: *App, d: *Document) void {
        // Beside a print it is the edited picture.
        if (a.compare or a.printed() != null) return;
        const s = if (d.colors) |*s| s else return;
        const held = s.held orelse return;
        var bare_scan = held;
        bare_scan.noise = .{};
        if (s.repairs.made.items.len == 0 and held.noise.isNone()) {
            if (a.shown_before_scan != null) _ = c.fc_upload_before_colors(null, null, null, 0, 0);
            a.shown_before_scan = null;
        } else if (!std.meta.eql(a.shown_before_scan, @as(?color.Scan, bare_scan))) {
            a.shown_before_scan = null;
            const gpa = std.heap.page_allocator;
            const n = s.planes[0].len;
            const all = gpa.alloc(f16, 3 * n) catch return a.notify("Not enough memory to show all of before", .{});
            defer gpa.free(all);
            const bare: color.Planes = .{ all[0..n], all[n..][0..n], all[2 * n ..] };
            if (held.noise.isNone()) {
                s.repairs.without(.{ s.planes[0], s.planes[1], s.planes[2] }, d.source.info.width, bare);
            } else {
                var then = d.edit;
                then.source.wb_r = held.wb[0];
                then.source.wb_b = held.wb[1];
                d.scanWithout(&then, &.{}, bare);
            }
            if (c.fc_upload_before_colors(bare[0].ptr, bare[1].ptr, bare[2].ptr, d.source.info.width, d.source.info.height)) a.shown_before_scan = bare_scan;
        }
        const now = a.unhidden(d);
        const b = settings.before(&now, d.origin());
        const want: BeforeFinish = .{ .key = .of(&b), .held = held.wb, .gamut = a.screen_colors, .measured = a.measured_colors };
        if (std.meta.eql(a.shown_before_finish, @as(?BeforeFinish, want))) return;
        a.shown_before_finish = null;
        var finish = color.Finish.from(&d.source, &b, held.wb);
        finish.hdr_stops = -1; // no HDR, nor dimmed shadows
        finish.gamut = a.screen_colors;
        finish.measured = a.measured_colors;
        const failed = "Not enough memory to show before";
        const curves = a.gpa.create(color.Curves) catch return a.notify(failed, .{});
        defer a.gpa.destroy(curves);
        curves.bakeOne(&finish, 0);
        const table: ?[]f32 = if (finish.look) |t| t.forShader(a.gpa) catch return a.notify(failed, .{}) else null;
        defer if (table) |t| a.gpa.free(t);
        const values: []const f32 = table orelse &camera_profile.Table.none;
        c.fc_upload_before_finish(&finish.forShader(1, .window), &finish.forShader(1, .video), &finish.forShader(1, .hdr_video), @ptrCast(curves), color.Curves.floats, values.ptr, values.len);
        a.shown_before_finish = want;
    }
    const BeforeFinish = struct { key: color.Key, held: [2]f32, gamut: fwg.Gamut, measured: fwg.Gamut };

    fn forgetBeforeColors(a: *App) void {
        if (a.shown_before_finish != null) c.fc_upload_before_finish(null, null, null, null, 0, null, 0);
        if (a.shown_before_scan != null) _ = c.fc_upload_before_colors(null, null, null, 0, 0);
        a.shown_before_finish = null;
        a.shown_before_scan = null;
    }

    /// Whether what is left of the split has pixels of its own on the GPU.
    fn beforeIsOwn(a: *const App, look: *const Edit) bool {
        if (inColor(a.doc.?)) return a.shown_before_scan != null;
        return a.shown_before != null and a.ownBefore(look);
    }

    fn ownBefore(a: *const App, look: *const Edit) bool {
        return !std.meta.eql(settings.before(look, a.doc.?.origin()).rendered(), look.rendered());
    }

    /// Have the GPU hold the picture before editing as well, while it is wanted.
    fn refreshBefore(a: *App, d: *Document, look: *const Edit) void {
        if (inColor(d) and a.split) a.refreshBeforeColors(d) else a.forgetBeforeColors();
        if (!a.split or inColor(d)) {
            if (a.shown_before != null) _ = c.fc_upload_before(null, 0, 0);
            a.shown_before = null;
            return;
        }
        const b = settings.before(look, d.origin());
        if (a.before_tone == null or !std.meta.eql(a.before_tone.?, b.tone)) {
            a.before_curve.bake(b.tone, .{}, .{}, &.{});
            c.fc_upload_before_curve(&a.before_curve.tables[0].data, tone.Lut.size);
            a.before_tone = b.tone;
        }
        const want = b.rendered();
        if (!a.ownBefore(look) or a.shown_before != null and std.meta.eql(a.shown_before.?, want)) return;
        a.shown_before = null;
        const gpa = std.heap.page_allocator;
        const pixels = gpa.alloc(f16, d.pixels.len) catch return a.notify("Not enough memory to show all of before", .{});
        defer gpa.free(pixels);
        d.develop(want, pixels);
        if (c.fc_upload_before(pixels.ptr, d.source.info.width, d.source.info.height)) a.shown_before = want;
    }

    /// The part of the picture that can be seen, if it is split.
    fn splitArea(a: *const App) ?Rect {
        if (!a.split or a.compare or a.tool == .crop or a.inGrid()) return null;
        const r = a.rectToScreen(a.shown(a.doc orelse return null).geometry.crop);
        const v = a.viewer();
        const out: Rect = .{ .x0 = @max(r.x0, v.x0), .y0 = @max(r.y0, v.y0), .x1 = @min(r.x1, v.x1), .y1 = @min(r.y1, v.y1) };
        return if (out.x0 < out.x1 and out.y0 < out.y1) out else null;
    }

    /// What is marked in the open picture. Zones are only for monochrome, where
    /// they are back with the next picture.
    fn marked(a: *const App) Marks {
        if (a.marks == .zones) if (a.doc) |d| if (inColor(d)) return .none;
        return a.marks;
    }

    /// The color of the paper, if the picture is shown on one now.
    fn printed(a: *const App) ?[3]f32 {
        if (!a.proofing or a.compare or a.tool == .crop or a.inGrid()) return null;
        if (a.doc) |d| if (inColor(d)) return if (a.color_proof) |t| t.paper else null;
        return if (a.proof_table) |*t| t.paper else null;
    }

    /// Where the split is, kept on the picture.
    fn splitIn(a: *const App, r: Rect) f32 {
        const v = a.viewer();
        return std.math.clamp(a.split_at, (r.x0 - v.x0) / v.width(), (r.x1 - v.x0) / v.width());
    }

    /// The line between before and after. Comes before the tools, which would
    /// take the mouse otherwise.
    fn splitHandle(a: *App) void {
        const r = a.splitArea() orelse return;
        const u = &a.ui;
        const v = a.viewer();
        const who = ui_mod.id("split");
        var x = std.math.lerp(v.x0, v.x1, a.splitIn(r));
        const y = (r.y0 + r.y1) / 2;
        // Painting needs to get past the line, so leave it only the knob.
        const knob = rect(x - 13, y - 13, 26, 26);
        const line: Rect = .{ .x0 = x - 5, .y0 = r.y0, .x1 = x + 5, .y1 = r.y1 };
        if (!a.space and (u.grab(knob, who) or a.tool == .view and u.grab(line, who))) a.split_offset = x - u.mouse.x;
        if (u.active == who) {
            a.split_at = (u.mouse.x + a.split_offset - v.x0) / v.width();
            a.split_at = a.splitIn(r);
            x = std.math.lerp(v.x0, v.x1, a.split_at);
        }
    }

    fn drawSplit(a: *App) void {
        const r = a.splitArea() orelse return;
        const u = &a.ui;
        const v = a.viewer();
        const who = ui_mod.id("split");
        const x = std.math.lerp(v.x0, v.x1, a.splitIn(r));
        const y = (r.y0 + r.y1) / 2;
        const knob = rect(x - 13, y - 13, 26, 26);
        const line: Rect = .{ .x0 = x - 5, .y0 = r.y0, .x1 = x + 5, .y1 = r.y1 };
        if (!a.space and (u.hot(knob, who) or a.tool == .view and u.hot(line, who) or u.active == who)) u.cursor = c.FC_CURSOR_EW;
        u.box(rect(x - 1.5, r.y0, 3, r.height()), .{ 0, 0, 0, 0.35 }, 0);
        u.box(rect(x - 0.5, r.y0, 1, r.height()), grey(0.95), 0);
        u.box(inset(knob, -1), .{ 0, 0, 0, 0.35 }, 14);
        u.box(knob, grey(0.95), 13);
        for ([_]f32{ -1, 1 }) |side| {
            u.line(.{ .x = x + side * 4, .y = y - 4 }, .{ .x = x + side * 8, .y = y }, grey(0.1), 1.5);
            u.line(.{ .x = x + side * 8, .y = y }, .{ .x = x + side * 4, .y = y + 4 }, grey(0.1), 1.5);
        }
        const names: [2][]const u8 = if (a.printed() != null) .{ "Edited", "Printed" } else .{ "Before", "After" };
        for (names, 0..) |name, i| {
            const w = u.textWidth(.body, name) + 16;
            const chip = rect(if (i == 0) r.x0 + 10 else r.x1 - 10 - w, r.y0 + 10, w, 20);
            if (if (i == 0) chip.x1 > x - 4 else chip.x0 < x + 4) continue;
            u.box(chip, .{ 0, 0, 0, 0.55 }, 10);
            u.label(chip, name, .body, grey(0.95), .center);
        }
    }

    /// While comparing, show the scan as it came from the camera.
    fn visibleTone(a: *const App, look: *const Edit) tone.Params {
        const p = look.tone;
        if (inColor(a.doc.?)) return p;
        return if (a.compare) .{ .invert = false, .base = p.base, .toe = 0, .shoulder = 0 } else p;
    }

    /// The edit as it is on the screen, without the tools that are hidden, or
    /// that the mode doesn't have. In color, tones are finished before this.
    fn shown(a: *const App, d: *const Document) Edit {
        const e = a.unhidden(d);
        return if (inColor(d)) color.plain(e) else e;
    }

    /// With what color shows of it, which `shown` leaves out.
    fn shownHdr(a: *const App, d: *const Document) hdr.Settings {
        return if (suits(d, .hdr)) a.unhidden(d).hdr else .{};
    }

    fn unhidden(a: *const App, d: *const Document) Edit {
        if (a.page != .edit) return d.edit.drawn();
        if (a.bypassed) return settings.before(&d.edit, d.origin());
        var e = bypass.without(d.edit, d.origin(), a.hidden);
        bypass.withoutMasks(&e.masks, a.hidden_masks);
        bypass.withoutTools(&e.masks, &a.hidden_mask_tools);
        for (smart.Look.all) |l| if (a.hidden_looks.contains(l)) e.smart.remove(l);
        return e.drawn();
    }

    fn showAll(a: *App) void {
        a.bypassed = false;
        a.hidden = .empty;
        a.hidden_masks = .empty;
        a.hidden_looks = .empty;
        a.hidden_mask_tools = .initFill(.empty);
        a.held_eye = null;
        a.seen_edit = null;
    }

    fn hide(a: *App, s: Section, on: bool) void {
        if (a.hidden.contains(s) == on) return;
        const d = a.doc orelse return;
        // Cropping can't go on while the crop is out of sight.
        if (s == .frame and on and a.tool == .crop) a.setTool(.view);
        const at = a.shown(d).geometry.toSource(a.center);
        a.hidden.setPresent(s, on);
        // Straightening turns the frame, so find the same spot again.
        if (s == .frame or s == .perspective) a.center = a.shown(d).geometry.toFrame(at);
    }

    fn hiddenInMasks(a: *const App) usize {
        var n: usize = 0;
        for (a.hidden_mask_tools.values) |set| n += set.count();
        return n;
    }

    fn isHidden(a: *const App, eye: Eye) bool {
        return switch (eye) {
            .section => |s| a.hidden.contains(s),
            .mask => |i| a.hidden_masks.isSet(i),
            .mask_tool => |k| a.hidden_mask_tools.get(k.tool).isSet(k.mask),
            .look => |l| a.hidden_looks.contains(l),
        };
    }

    fn setHidden(a: *App, eye: Eye, on: bool) void {
        switch (eye) {
            .section => |s| a.hide(s, on),
            .mask => |i| a.hidden_masks.setValue(i, on),
            .mask_tool => |k| a.hidden_mask_tools.getPtr(k.tool).setValue(k.mask, on),
            .look => |l| a.hidden_looks.setPresent(l, on),
        }
    }

    fn milliseconds(a: *const App) i64 {
        return std.Io.Timestamp.now(a.io, .awake).toMilliseconds();
    }

    /// A click on an eye stays. After a longer press all is as it was.
    fn releaseEye(a: *App) void {
        const e = a.held_eye orelse return;
        if (a.ui.down and !a.ui.in.released) return;
        a.held_eye = null;
        if (!a.ui.in.released or a.event_at - e.since > long_press) a.setHidden(e.of, e.was_hidden);
    }

    fn layout(a: *App, in: ui_mod.Input) void {
        const u = &a.ui;
        if (a.bare) return a.bareLayout(in);
        a.renaming_shown = false;
        // Scrolled or switched away: keep what was typed so far.
        defer if (!a.renaming_shown) c.fc_end_text();
        // The dialog has the mouse to itself.
        const mouse = u.mouse;
        const choosing: ?*clipboard.Form = if (a.form) |*f| f else null;
        if (a.scope_menu and !a.hasScopeMenu()) a.scope_menu = false;
        const over_menu = a.scope_menu and choosing == null and !a.show_keys and a.scopeMenuAt().contains(mouse);
        const covered = choosing != null or a.show_keys or over_menu;
        if (covered) u.mouse = .{ .x = -1, .y = -1 };
        defer u.mouse = mouse;
        u.begin(if (covered) .{} else in);
        a.releaseEye();
        const opening = a.openingNow();
        a.browser.tick();
        // A second way to spend every core would only slow opening down.
        a.browser.refine = a.page != .edit and a.loader == null and a.batch == null and a.exporting == null and a.pasting == null and !a.print.busy();
        var action: ?browser.Action = null;
        if (a.page == .print) {
            a.printPane();
        } else if (a.inGrid()) {
            const v = a.viewer();
            const bar = rect(v.x0, v.y0, v.width(), search_h);
            action = a.browser.gridPane(u, .{ .x0 = v.x0, .y0 = bar.y1, .x1 = v.x1, .y1 = v.y1 });
            a.searchBar(bar);
        } else {
            a.updateFit();
            if (a.doc != null) a.viewerPane() else a.emptyState(opening);
        }
        if (a.solo) {
            a.soloStatus(opening);
            a.keysPane(in);
            return u.end();
        }
        a.drawAxis();
        a.show_axis = false; // unless the inspector says so again
        a.toolbar();
        a.statusBar(opening);
        if (a.page == .edit) a.inspector();
        if (a.page == .print) a.printPanel();
        if (a.browser.shown) if (a.browser.pane(u, .{ .x0 = 0, .y0 = toolbar_h, .x1 = browser.width, .y1 = a.size.y }, switch (a.page) {
            .grid => .none,
            .print => .pick,
            .loupe, .edit => .open,
        }, opening)) |from_pane| {
            action = from_pane;
        };
        if (a.scope_menu) {
            if (over_menu) {
                u.mouse = mouse;
                u.in = in;
                u.cursor = c.FC_CURSOR_ARROW;
            }
            a.scopeMenu();
        }
        if (choosing) |form| {
            u.mouse = mouse;
            u.in = in;
            u.cursor = c.FC_CURSOR_ARROW;
            const answer = clipboard.dialog(u, a.size, form);
            a.renaming_shown = form.typing;
            if (answer) |yes| {
                a.renaming_shown = false;
                a.answerForm(yes);
            }
        }
        a.showTip();
        a.keysPane(in);
        u.end();
        if (action) |what| switch (what) {
            .open => |path| a.open(path),
            .look => |path| {
                a.browser.select(path);
                a.setPage(.loupe);
            },
            .rate => |r| a.rate(r.item, r.rating),
            .choose_folder => a.chooseFolder(),
            .folder_menu => |at| a.showFolderMenu(at),
            .menu => |i| a.showItemMenu(i, mouse),
        };
    }

    /// The window on the other screen. The controls and messages are beside it.
    fn bareLayout(a: *App, in: ui_mod.Input) void {
        const u = &a.ui;
        const mouse = u.mouse;
        const covered = a.form != null or a.show_keys;
        if (covered) u.mouse = .{ .x = -1, .y = -1 };
        defer u.mouse = mouse;
        // Scripts ask for the controls of the program's window.
        const record = u.record;
        u.record = null;
        defer u.record = record;
        u.begin(if (covered) .{} else in);
        if (a.doc != null and !a.inGrid()) {
            a.updateFit();
            a.viewerPane();
        }
        u.end();
    }

    fn keysPane(a: *App, in: ui_mod.Input) void {
        if (!a.show_keys) return;
        a.ui.in = in;
        a.ui.cursor = c.FC_CURSOR_ARROW;
        a.keys.draw(&a.ui, a.size, switch (a.page) {
            .grid, .print => .grid,
            .loupe => .loupe,
            .edit => switch (a.tool) {
                .view => null,
                .area, .people => .view,
                .crop, .guide => .frame,
                .pick_base, .pick_white, .pick_wb, .chart => .film,
                .heal => .heal,
                .mask, .pick_tone, .pick_color => .masks,
                .strip => .film,
            },
        });
    }

    fn toggleKeys(a: *App) void {
        if (a.form != null or a.info != null) return;
        a.show_keys = !a.show_keys;
        a.keys.scroll = 0;
        a.keys.panel = preferences.colorPanel().on;
    }

    /// Say what is under the pointer once it has rested there, or at once if
    /// another tooltip was there just now.
    fn showTip(a: *App) void {
        const u = &a.ui;
        const t = &a.tip;
        const now = a.milliseconds();
        const delay = 700;
        defer t.shown = t.at != null and !t.gone and now - t.since >= delay;
        const tip = u.tip orelse {
            if (t.shown) t.hidden_at = now;
            t.at = null;
            return;
        };
        if (t.at == null or !std.meta.eql(t.at.?, tip.at)) {
            const at_once = t.shown or now - t.hidden_at < 300;
            t.* = .{ .at = tip.at, .since = if (at_once) now - delay else now };
            if (!at_once) c.fc_request_redraw_in((delay + 20.0) / 1000.0);
        }
        if (u.down or u.in.scroll.y != 0) t.gone = true;
        if (t.gone or now - t.since < delay) return;
        // Beside the panel, where it hides none of the controls.
        u.tooltip(tip.text, tip.keys, a.size.x - inspector_w - 8, tip.at.y0 - 4, toolbar_h + 8, a.size.y - 36);
    }

    /// What can't wait until the status bar is back.
    fn soloStatus(a: *App, opening: ?browser.Browser.Opening) void {
        const u = &a.ui;
        const text = if (opening) |o| o.text else if (a.message[0] != 0) std.mem.sliceTo(&a.message, 0) else if (a.notice[0] != 0) std.mem.sliceTo(&a.notice, 0) else return;
        const w = u.textWidth(.body, text) + 28;
        const r = rect((a.size.x - w) / 2, a.size.y - 52, w, 28);
        u.box(r, .{ 0, 0, 0, 0.7 }, 14);
        u.label(r, text, .body, theme.text, .center);
        if (opening) |o| u.progress(rect(r.x0 + 14, r.y1 - 4, r.width() - 28, 2), o.share, o.phase);
    }

    fn emptyState(a: *App, opening: ?browser.Browser.Opening) void {
        const u = &a.ui;
        const v = a.viewer();
        u.box(v, theme.viewer, 0);
        const m = v.center();
        const loading = opening != null;
        const failed = !loading and a.message[0] != 0;
        u.label(rect(v.x0, m.y - 60, v.width(), 30), if (opening) |o| o.text else if (failed) "Could not open the file" else "Open a picture", .title, theme.text, .center);
        const hint = if (failed) std.mem.sliceTo(&a.message, 0) else if (loading) "" else "Drop a RAW or TIFF file here";
        u.label(rect(v.x0, m.y - 24, v.width(), 20), hint, .body, theme.dim, .center);
        if (!loading and u.button(rect(m.x - 55, m.y + 12, 110, 28), "Open…", .{})) c.fc_show_open_dialog();
    }

    fn toolbar(a: *App) void {
        const u = &a.ui;
        const bar = rect(0, 0, a.size.x, toolbar_h);
        u.box(bar, theme.panel, 0);
        u.box(rect(0, toolbar_h - 1, a.size.x, 1), theme.line, 0);
        const toggle = rect(12, 8, 30, 24);
        u.called(toggle, "Browser");
        if (u.button(toggle, "", .{})) a.toggleBrowser();
        const icon = inset(toggle, 6);
        const ink = if (a.browser.shown) theme.text else theme.dim;
        u.border(.{ .x0 = icon.x0, .x1 = icon.x1, .y0 = icon.y0 - 0.5, .y1 = icon.y1 + 0.5 }, ink, 2, 1);
        u.box(rect(icon.x0 + 1, icon.y0, 5, icon.height()), if (a.browser.shown) ink else alpha(ink, 0.35), 0);
        if (u.button(rect(48, 8, 64, 24), "Open…", .{})) c.fc_show_open_dialog();
        a.pageButtons();
        if (a.page == .print) return a.printButtons();
        if (a.inGrid()) return a.gridButtons();
        const d = a.doc orelse return;

        var short: [256]u8 = undefined;
        const name = u.shortened(&short, .strong, std.fs.path.basename(d.path), a.size.x - inspector_w - 434 - 128);
        u.text(.strong, 128, 24, name, theme.text);
        var buf: [256]u8 = undefined;
        const i = d.source.info;
        const lens = std.mem.sliceTo(&i.lens, 0);
        // Files don't always say, least of all TIFFs.
        var out: std.Io.Writer = .fixed(&buf);
        out.print("{s}{s}{s}", .{ std.mem.sliceTo(&i.camera, 0), if (lens.len > 0) " · " else "", lens }) catch {};
        if (i.shutter > 0 and i.shutter < 0.6) out.print("   1/{d:.0} s", .{1 / i.shutter}) catch {} else if (i.shutter > 0) out.print("   {d:.1} s", .{i.shutter}) catch {};
        if (i.aperture > 0) out.print("   f/{d:.1}", .{i.aperture}) catch {};
        if (i.iso > 0) out.print("   ISO {d:.0}", .{i.iso}) catch {};
        const meta = std.mem.trimStart(u8, out.buffered(), " ");
        const meta_x = 128 + u.textWidth(.strong, name) + 18;
        const end = a.size.x - inspector_w;
        // It stays, unlike the notice on opening.
        if (i.incomplete) {
            u.text(.body, meta_x, 24, "Incomplete file", theme.accent);
        } else if (meta_x + u.textWidth(.body, meta) < end - 438) u.text(.body, meta_x, 24, meta, theme.dim);

        const zoom = std.fmt.bufPrint(buf[0..32], "{d:.0}%", .{a.zoom * 100}) catch "";
        u.label(rect(end - 296, 8, 54, 24), zoom, .body, theme.dim, .right);
        a.copyButtons(end - 422, true);
        if (u.button(rect(end - 232, 8, 40, 24), "Fit", .{})) a.command(c.FC_CMD_FIT);
        if (u.button(rect(end - 188, 8, 40, 24), "1:1", .{})) a.command(c.FC_CMD_ACTUAL);
        a.exportButton("Export…", true);
        if (u.button(rect(end - 144, 8, 70, 24), "Compare", .{ .on = a.split })) a.command(c.FC_CMD_SPLIT);
        if (u.button(rect(end - 70, 8, 58, 24), "Proof", .{ .on = a.proofing })) a.command(c.FC_CMD_PROOF);
    }

    fn copyButtons(a: *App, x: f32, can_paste: bool) void {
        if (a.ui.button(rect(x, 8, 60, 24), "Copy…", .{})) a.command(c.FC_CMD_COPY);
        if (a.ui.button(rect(x + 66, 8, 54, 24), "Paste", .{ .enabled = can_paste and a.copied != null })) a.command(c.FC_CMD_PASTE);
    }

    fn pageButtons(a: *App) void {
        const at = rect(a.size.x - inspector_w + 14, 8, 186, 24);
        if (a.ui.segmented(at, &.{ "Grid", "Loupe", "Edit", "Print" }, @backingInt(a.page))) |i| a.setPage(@fromBackingInt(@intCast(i)));
    }

    fn exportButton(a: *App, name: []const u8, enabled: bool) void {
        const r = rect(a.size.x - 98, 8, 84, 24);
        if (a.batch) |b| {
            const stopping = b.cancel.load(.acquire);
            if (a.ui.button(r, if (stopping) "Stopping…" else "Stop", .{ .enabled = !stopping })) b.stop();
            return;
        }
        if (a.pasting) |p| {
            if (a.ui.button(r, if (p.cancel) "Stopping…" else "Stop", .{ .enabled = !p.cancel })) p.cancel = true;
            return;
        }
        const busy = a.exporting != null;
        if (a.ui.button(r, if (busy) "Exporting…" else name, .{ .enabled = enabled and !busy })) a.command(c.FC_CMD_EXPORT);
    }

    /// What can be done with the pictures selected in the grid.
    fn gridButtons(a: *App) void {
        const u = &a.ui;
        const n = a.targetCount();
        var buf: [64]u8 = undefined;
        const end = a.size.x - inspector_w;
        a.copyButtons(end - 334, n > 0 and a.pasting == null);
        const presets = rect(end - 424, 8, 84, 24);
        if (u.button(presets, "Presets ▾", .{ .enabled = n > 0 and a.pasting == null })) a.showPresetMenu(presets);
        if (u.button(rect(end - 202, 8, 92, 24), "Delete Edits…", .{ .enabled = n > 0 })) a.askTrash(false);
        if (u.button(rect(end - 104, 8, 92, 24), "Delete…", .{ .enabled = n > 0 })) a.askTrash(true);
        a.exportButton(if (n > 1) std.fmt.bufPrint(&buf, "Export {d}…", .{n}) catch "Export…" else "Export…", n > 0);
        const b = &a.browser;
        var pictures: usize = 0;
        if (b.listing) |l| pictures = l.items.len - b.folders;
        const picked = b.picked();
        var text: [128]u8 = undefined;
        const all = if (b.filter.active())
            std.fmt.bufPrint(&text, "{d} of {d} pictures", .{ b.visible.items.len, pictures }) catch ""
        else
            std.fmt.bufPrint(&text, "{d} {s}", .{ pictures, if (pictures == 1) "picture" else "pictures" }) catch "";
        const all_end = 128 + u.textWidth(.strong, all);
        if (all_end > presets.x0 - 8) return;
        u.text(.strong, 128, 24, all, theme.text);
        if (picked > 0 and all_end + 100 < presets.x0) u.text(.body, 128 + u.textWidth(.strong, all) + 18, 24, std.fmt.bufPrint(&buf, "{d} selected", .{picked}) catch "", theme.dim);
    }

    /// The current picture's rating.
    fn currentRating(a: *const App) ?u8 {
        if (a.browser.current()) |i| return a.browser.listing.?.items[i].rating;
        return if (a.doc) |d| d.rating else null;
    }

    fn currentRejected(a: *const App) bool {
        if (a.browser.current()) |i| return a.browser.listing.?.items[i].rejected;
        return if (a.doc) |d| d.rejected else false;
    }

    fn statusBar(a: *App, opening: ?browser.Browser.Opening) void {
        const u = &a.ui;
        const left = a.viewer().x0;
        const bar = rect(left, a.size.y - status_h, a.right() - left, status_h);
        u.box(bar, theme.panel, 0);
        u.box(rect(left, bar.y0, bar.width(), 1), theme.line, 0);
        var progress: [1200]u8 = undefined;
        const exporting: ?[]const u8 = if (a.batch) |b| b.status(&progress) else if (a.pasting) |p| p.status(&progress) else null;
        const searched: ?f32 = if (a.finding) |f| f.progress.share() else if (a.fogging) |f| f.progress.share() else if (a.denoising) |j| j.progress.share() else null;
        if (searched != null) c.fc_request_redraw_in(0.1);
        const repaired: ?f32 = if (a.mend) |m| m.job.share() else a.remade;
        const switched: ?f32 = if (a.switching) |t| if (t.prepared orelse false) 0.6 else 0.15 else null;
        const finished: ?[2]usize = if (a.batch) |b| .{ b.at.load(.acquire), b.paths.len } else if (a.pasting) |p| .{ p.at, p.paths.len } else null;
        if (if (finished) |f| @as(f32, @floatFromInt(@min(f[0], f[1]))) / @as(f32, @floatFromInt(@max(1, f[1]))) else switched orelse repaired orelse searched) |part| {
            u.box(rect(left, bar.y0, bar.width(), 2), theme.control, 0);
            if (part > 0) u.box(rect(left, bar.y0, bar.width() * part, 2), theme.accent, 0);
        } else if (opening) |o| u.progress(rect(left, bar.y0, bar.width(), 2), o.share, o.phase);
        if (a.page == .print) return a.printStatus(bar);
        if (a.inGrid()) {
            if (exporting orelse if (a.notice[0] != 0) std.mem.sliceTo(&a.notice, 0) else null) |text| return u.label(.{ .x0 = left + 12, .y0 = bar.y0, .x1 = bar.x1, .y1 = bar.y1 }, text, .body, theme.dim, .left);
            // Names alone may be the same in every folder.
            const l = a.browser.listing;
            if (l != null and l.?.found) if (a.browser.current()) |i| {
                var short: [1100]u8 = undefined;
                var whole: [1100]u8 = undefined;
                const folder = std.fmt.bufPrint(&whole, "/{s}", .{std.fs.path.dirname(l.?.items[i].name) orelse ""}) catch "";
                return u.label(.{ .x0 = left + 12, .y0 = bar.y0, .x1 = bar.x1, .y1 = bar.y1 }, u.shortened(&short, .body, folder, bar.width() - 24), .body, theme.dim, .left);
            };
            const hint = "`0` – `5` rate · " ++ cap(.reject) ++ " reject · " ++ cap(.look) ++ " look closer · `⇧` or `⌘` click to select several · " ++ cap(.overview) ++ " all keys · pinch to resize";
            return u.rich(left + 12, (bar.y0 + bar.y1) / 2, u.richFit(hint, bar.width() - 24), theme.dim);
        }
        const refused = a.currentRejected();
        if (refused) u.label(.{ .x0 = bar.x1 - 70, .y0 = bar.y0, .x1 = bar.x1 - 12, .y1 = bar.y1 }, "Rejected", .body, theme.accent, .right);
        const stars_x = bar.x1 - 12 - Ui.stars_width(12) - @as(f32, if (refused) 66 else 0);
        if (a.currentRating()) |now| if (u.stars(stars_x, (bar.y0 + bar.y1) / 2, 12, now, ui_mod.id("rating"), true)) |n| a.rate(null, n);
        const d = a.doc orelse return;
        if (a.page == .loupe) a.versionButtons(rect(stars_x - 226, bar.y0 + 3, 210, 20));
        const room = (if (a.page == .loupe) stars_x - 226 else stars_x) - left - 24;
        var repairs: [64]u8 = undefined;
        const message: ?[]const u8 = exporting orelse if (opening) |o| o.text else if (a.switching) |t| (if (modes.of(t.to).channels == .three) "Switching to color…" else "Switching…") else if (repaired) |part| std.fmt.bufPrint(&repairs, "Repairing… {d:.0}%", .{100 * part}) catch "" else if (a.message[0] != 0) std.mem.sliceTo(&a.message, 0) else if (a.notice[0] != 0) std.mem.sliceTo(&a.notice, 0) else if (a.fogging) |f| std.fmt.bufPrint(&repairs, "Looking for fog and bands… {d:.0}%", .{100 * f.progress.share()}) catch "" else null;
        if (message) |text| {
            var short: [1200]u8 = undefined;
            u.label(.{ .x0 = left + 12, .y0 = bar.y0, .x1 = bar.x1, .y1 = bar.y1 }, u.shortened(&short, .body, text, room), .body, theme.dim, .left);
        } else {
            // Leaves the densitometer its place, so that nothing changes when
            // the pointer gets to the picture.
            const all = a.toolHint(d);
            const colors: f32 = if (!inColor(d)) 0 else if (modes.of(d.edit.medium).film) 30 else 170;
            var part = u.richFit(all, room - colors - @as(f32, if (a.printed() != null) 330 else 250));
            if (part.len == 0 and !a.viewer().contains(u.mouse)) part = u.richFit(all, room);
            u.rich(left + 12, (bar.y0 + bar.y1) / 2, part, theme.dim);
        }

        // Densitometer under the pointer.
        if (!a.viewer().contains(u.mouse)) return;
        // It measures the edited picture.
        if (a.printed() == null) if (a.splitArea()) |r| if (u.mouse.x < std.math.lerp(a.viewer().x0, a.viewer().x1, a.splitIn(r))) return;
        const t = a.sampleAt(u.mouse) orelse return;
        if (inColor(d)) {
            const p = a.sourceAt(u.mouse);
            var look = a.finishedLook(d);
            if (a.tool == .strip and !a.compare) look = a.bandLook(&look, a.strip.band(a.rectToScreen(look.geometry.crop), u.mouse));
            const rgb = d.finishedColor(&look, .srgb, p.x, p.y) orelse return;
            const exported = d.finishedColor(&look, a.export_colors, p.x, p.y) orelse return;
            const edges = (if (a.compare) Vignette{} else look.vignette).over(look.geometry.crop);
            const shade = struct {
                fn each(app: *const App, tones: [3]f32, place: Vec, around: anytype) [3]f32 {
                    var out: [3]f32 = undefined;
                    for (&out, tones) |*o, v| o.* = app.curves.finished(null, null, color.asLight(v), place, .{}, around, app.toFrame(app.ui.mouse));
                    return out;
                }
            }.each;
            var in_light: [48]u8 = undefined;
            const light = if (modes.of(d.edit.medium).film) "" else stopsFromWhite(&in_light, d.stopsOfColors(&look, p.x, p.y) orelse return);
            const tone_ = shade(a, @splat(color.greyOf(rgb)), p, &edges)[0];
            const out = shade(a, exported, p, &edges);
            var in_print: [32]u8 = undefined;
            const print = if (a.printed() != null) std.fmt.bufPrint(&in_print, "   Printed {d:.0}%", .{a.color_proof.?.lightOf(shade(a, rgb, p, &edges)) * 100}) catch "" else "";
            var line: [160]u8 = undefined;
            const s = std.fmt.bufPrint(&line, "{s}{s}Tone {d:.0}%   R{d:.0}  G{d:.0}  B{d:.0} ({s}){s}", .{ light, if (light.len > 0) "   " else "", tone_ * 100, out[0] * 100, out[1] * 100, out[2] * 100, nameOf(a.export_colors), print }) catch return;
            return u.label(.{ .x0 = 0, .y0 = bar.y0, .x1 = stars_x - 16, .y1 = bar.y1 }, s, .body, theme.text, .right);
        }
        var buf: [128]u8 = undefined;
        const density = d.edit.tone.base - @log10(@max(t, 1e-6));
        const coarse = a.layers.coarse();
        const look = a.shown(d);
        const edges = (if (a.compare) Vignette{} else look.vignette).over(look.geometry.crop);
        // In a band of the test strip, as it shows.
        var band: masks.Curves.Band = .{};
        if (a.tool == .strip and !a.compare) {
            const i = a.strip.band(a.rectToScreen(look.geometry.crop), u.mouse);
            const each = a.curves.count + 1;
            switch (a.strip.tests) {
                .exposure => band.shift = strip_mod.shift(a.strip.offset(i), look.tone.invert),
                .grade => if (a.shown_grades) |g| if (i < g.len) {
                    band.tables = a.strip_tables[i * each ..][0..each];
                },
            }
        }
        const value = a.curves.finished(&a.raster, &coarse, t, a.sourceAt(u.mouse), band, &edges, a.toFrame(u.mouse));
        var in_print: [32]u8 = undefined;
        const print = if (a.printed() != null) std.fmt.bufPrint(&in_print, "   Printed {d:.0}%", .{a.proof_table.?.lightOf(value) * 100}) catch "" else "";
        if (a.marks == .zones) a.pointer_zone = @round(curve.zone(value));
        // Film adds density to its base; a sensor is full at white.
        var in_light: [48]u8 = undefined;
        const light = if (modes.of(d.edit.medium).film)
            std.fmt.bufPrint(&in_light, "Density {d:.2} above base", .{density}) catch ""
        else
            stopsFromWhite(&in_light, -density / @log10(2.0));
        const s = std.fmt.bufPrint(&buf, "{s}   Tone {d:.0}%   Zone {s}{s}", .{ light, value * 100, curve.zoneName(value), print }) catch return;
        u.label(.{ .x0 = 0, .y0 = bar.y0, .x1 = stars_x - 16, .y1 = bar.y1 }, s, .body, theme.text, .right);
    }

    /// Light in words, from how many stops it is above white.
    fn stopsFromWhite(buf: []u8, stops: f32) []const u8 {
        return std.fmt.bufPrint(buf, "{d:.1} stops {s} white", .{ @abs(stops), if (stops > 0) "above" else "below" }) catch "";
    }

    fn nameOf(gamut: fwg.Gamut) []const u8 {
        return switch (gamut) {
            .srgb => "sRGB",
            .display_p3 => "Display P3",
        };
    }

    /// What can be done now, the most useful first, as the rest is left out when
    /// the window is narrow.
    fn toolHint(a: *const App, d: *const Document) []const u8 {
        const sizes = cap(.smaller) ++ " " ++ cap(.larger) ++ " size · ";
        const finish = cap(.done) ++ " done";
        return switch (a.tool) {
            .view => if (a.page == .loupe)
                "`0` – `5` rate · `←` `→` next picture · " ++ cap(.back) ++ " grid · " ++ cap(.edit) ++ " edit · " ++ cap(.overview) ++ " all keys"
            else if (a.bypassed)
                "The picture before editing · it comes back when you change something or press " ++ cap(.scan) ++ " · exports are not affected"
            else if (a.hidden.count() + a.hidden_masks.count() + a.hidden_looks.count() + a.hiddenInMasks() > 0 and a.page == .edit)
                "Hidden tools are only hidden here · exports still use them"
            else if (a.marked() == .clipping)
                (if (inColor(d)) "Pure black in blue, full red, green or blue in red · exports are not affected · " ++ cap(.clipping) ++ " back to normal" else "Pure black in blue, pure white in red · exports are not affected · " ++ cap(.clipping) ++ " back to normal")
            else if (a.marked() == .zones)
                "Each zone in its own grey, the one under the pointer in red · exports are not affected · " ++ cap(.zones) ++ " back to normal"
            else if (a.printed() != null)
                "As in print · exports are not affected · " ++ cap(.proof) ++ " back to normal · " ++ cap(.split) ++ " side by side"
            else
                cap(.overview) ++ " all keys · " ++ cap(.split) ++ " before and after · double-click for 1:1 · scroll to pan · pinch to zoom",
            .crop => if (a.leveling or a.level_from != null)
                "Draw along something that should be level or upright · `Esc` cancel"
            else
                "Drag a handle to resize · outside to rotate · " ++ cap(.straighten) ++ " drag a line to straighten · " ++ finish,
            .people => if (a.look == .darker_background)
                "Click the people who stay as they are · everyone else gets darker with the background · " ++ finish
            else
                "Click the people this look is for, and again to leave them out · " ++ finish,
            .pick_base => if (d.edit.tone.invert) "Click clear, unexposed film" else "Click the brightest white",
            .pick_white => if (d.edit.tone.invert) "Click the densest highlight" else "Click the darkest black",
            .area => if (a.measured == null)
                "Drag over what the scopes should measure · " ++ cap(.area) ++ " or " ++ cap(.done) ++ " done"
            else
                "Drag the box to move it, or outside it for another · click outside it or press " ++ cap(.area) ++ " for the whole picture · " ++ cap(.done) ++ " keep it and go on",
            .pick_wb => "Click something that should be neutral",
            .chart => if (a.chart_at == null) "Drag from one corner patch of the chart to the opposite one · `Esc` cancel" else "Drag the corners until each square lies inside its patch · `Enter` match · `Esc` cancel",
            .mask => a.maskHint(),
            .pick_tone => "Click the tone that the mask should keep to",
            .pick_color => "Click the color that the mask should keep to, or drag over several · `Esc` cancel",
            .strip => switch (a.strip.tests) {
                .exposure => "Click a step to use its exposure · drag across the picture from dark to light to lay the strip · " ++ finish,
                .grade => "Click a step to use its paper grade · drag across the picture from soft to hard to lay the strip · " ++ finish,
            },
            .guide => if (a.guide_count < 2) "Draw along two or more lines that should be upright or level" else if (a.guide_count < perspective.most_guides) "Draw up to four lines, or drag their ends · " ++ cap(.guide_remove) ++ " remove the last · " ++ finish else "Drag the ends of a line to adjust · " ++ cap(.guide_remove) ++ " remove the last · " ++ finish,
            .heal => if (a.finding != null)
                switch (a.healing) {
                    .drying => "Looking for drying marks · go on editing meanwhile · `Esc` stop",
                    .spill, .edge => "Looking for spills · go on editing meanwhile · `Esc` stop",
                    else => "Looking for dust · go on editing meanwhile · `Esc` stop",
                }
            else if (a.dust != null)
                cap(.repair_dust) ++ " repair what is outlined in red · click one to leave it alone · `Esc` forget them"
            else if (a.heal_side != null)
                "Move to the opposite side and click · hold `Shift` for a square · `Esc` start over"
            else if (a.selectedHeal() != null and a.selectedCopy() == null)
                cap(.heal_remove) ++ " remove · " ++ sizes ++ finish
            else if (a.healing == .patch and a.selectedHeal() == null)
                "Drag from the middle of a round patch to its edge · " ++ cap(.drying) ++ " rectangles · " ++ finish ++ " · click an outline to select it"
            else if (a.healsWithAi() and a.selectedHeal() == null)
                "Paint over all of what should go, and a little around it · " ++ sizes ++ cap(.drying) ++ " dust · " ++ finish ++ " · click a repair to select it"
            else if (a.healing == .rectangle and a.selectedHeal() == null and d.edit.medium == .color_digital)
                "Drag along one side of a rectangular patch, from corner to corner · " ++ cap(.drying) ++ " AI · " ++ finish ++ " · click an outline to select it"
            else if (a.healing == .rectangle and a.selectedHeal() == null)
                "Drag along one side of a rectangular patch, from corner to corner · " ++ cap(.drying) ++ " dust · " ++ finish ++ " · click an outline to select it"
            else if (a.healing == .drying and a.selectedHeal() == null)
                "Click a spot or paint along a line left by drying · " ++ cap(.find_dust) ++ " find them · " ++ sizes ++ cap(.drying) ++ " spills · " ++ finish ++ " · click a repair to select it"
            else if (a.healing == .spill and a.selectedHeal() == null)
                "Paint over spills and some of the film around them, one or many at once · " ++ cap(.find_dust) ++ " find them · " ++ sizes ++ cap(.drying) ++ " their edges · " ++ finish ++ " · click an outline to select it"
            else if (a.healing == .edge and a.selectedHeal() == null)
                "Paint along the edge of a spill too large to paint over · " ++ cap(.find_dust) ++ " find them · " ++ sizes ++ cap(.drying) ++ " patches · " ++ finish ++ " · click an outline to select it"
            else if (a.selectedHeal() == null and !modes.of(d.edit.medium).repairs.get(.drying))
                "Click a speck or paint along a hair · " ++ cap(.find_dust) ++ " find dust · " ++ cap(.drying) ++ " patches · " ++ sizes ++ finish ++ " · click a repair to select it"
            else if (a.selectedHeal() == null)
                "Click a speck or paint along a hair · " ++ cap(.find_dust) ++ " find dust · " ++ cap(.drying) ++ " drying marks · " ++ sizes ++ finish ++ " · click a repair to select it"
            else
                "Drag the outline to copy from elsewhere · " ++ sizes ++ cap(.other_film) ++ " another place · " ++ cap(.heal_remove) ++ " remove · " ++ finish,
        };
    }

    /// The position in the scan under a point of the window.
    fn sourceAt(a: *const App, screen: Vec) Vec {
        return a.shown(a.doc.?).view().toSource(a.toFrame(screen));
    }

    fn sampleAt(a: *const App, screen: Vec) ?f32 {
        const d = a.doc orelse return null;
        const p = a.sourceAt(screen);
        return d.proxy.sample(p.x, p.y);
    }

    // ---- viewer ------------------------------------------------------------------

    fn viewerPane(a: *App) void {
        const u = &a.ui;
        const v = a.viewer();
        const who = ui_mod.id("viewer");
        u.clip = v;
        defer u.clip = .{ .x0 = -1e6, .y0 = -1e6, .x1 = 1e6, .y1 = 1e6 };

        if (u.hovering(v)) {
            if (u.in.magnify != 0) a.zoomTo(a.zoom * (1 + u.in.magnify), u.mouse);
            if (u.in.scroll.x != 0 or u.in.scroll.y != 0) {
                if (u.in.cmd or u.in.alt) a.zoomTo(a.zoom * @exp(u.in.scroll.y * 0.005), u.mouse) else a.pan(u.in.scroll);
            }
        }
        a.splitHandle();
        defer a.drawSplit();
        const picking = a.tool == .pick_base or a.tool == .pick_white or a.tool == .pick_wb or a.tool == .pick_tone;
        if (a.space or a.tool == .view) {
            if (u.hot(v, who)) u.cursor = if (u.active == who) c.FC_CURSOR_GRAB else if (a.space or !a.fit) c.FC_CURSOR_HAND else c.FC_CURSOR_ARROW;
            if (u.grab(v, who) and u.in.clicks == 2 and !a.space) {
                if (a.fit) a.zoomTo(1, u.mouse) else a.fit = true;
            } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) a.pan(u.in.delta);
        } else if (picking) {
            if (u.hot(v, who)) u.cursor = c.FC_CURSOR_CROSSHAIR;
            if (u.grab(v, who)) a.pick(u.mouse);
        } else if (a.tool == .mask) a.maskPane(v, who) else if (a.tool == .pick_color) a.colorPane(v, who) else if (a.tool == .heal) a.healPane(v, who) else if (a.tool == .guide) a.guidePane(v, who) else if (a.tool == .chart) a.chartPane(v, who) else if (a.tool == .strip) a.stripPane(v, who) else if (a.tool == .area) a.areaPane(v, who) else if (a.tool == .people) a.peoplePane(v, who) else a.cropOverlay(who);
        a.drawArea();
        const levelling = if (a.panel_turn) |t| t.shift == .down and (t.dial == .middle_ring or t.dial == .middle_ball) else false;
        if (a.show_grid or levelling) a.drawGrid();
        if (a.pointer) |p| if (v.contains(p)) for ([_]Vec{ .{ .x = 1, .y = 0 }, .{ .x = -1, .y = 0 }, .{ .x = 0, .y = 1 }, .{ .x = 0, .y = -1 } }) |to| {
            // Open in the middle, to see what is there.
            const from = add(p, scaled(to, 5));
            const end = add(p, scaled(to, 17));
            u.line(from, end, .{ 0, 0, 0, 0.7 }, 4.5);
            u.line(from, end, if (a.selecting) theme.accent else grey(0.97), 2);
        };
    }

    fn pan(a: *App, by: Vec) void {
        const k = a.scale / a.zoom;
        // Keep the picture reachable.
        const b = a.shown(a.doc.?).geometry.bounds();
        a.center.x = std.math.clamp(a.center.x - by.x * k, b.x0, b.x1);
        a.center.y = std.math.clamp(a.center.y - by.y * k, b.y0, b.y1);
        a.fit = false;
    }

    /// Keep the mask to the colors under the pointer, or in the box dragged so far.
    fn colorPane(a: *App, v: Rect, who: ui_mod.Id) void {
        const u = &a.ui;
        if (u.hot(v, who)) u.cursor = c.FC_CURSOR_CROSSHAIR;
        if (u.grab(v, who)) {
            // Nothing happens outside the picture.
            if (a.pickColors(u.mouse, u.mouse)) a.color_from = u.mouse;
        } else if (a.color_from) |from| {
            if (u.active != who) {
                if (a.passive) return;
                a.color_from = null;
                if (a.selectedMask()) |i| a.selectMask(i);
                return;
            }
            if (u.in.delta.x != 0 or u.in.delta.y != 0) _ = a.pickColors(from, u.mouse);
            const p: Rect = .{ .x0 = @min(from.x, u.mouse.x), .y0 = @min(from.y, u.mouse.y), .x1 = @max(from.x, u.mouse.x), .y1 = @max(from.y, u.mouse.y) };
            const corners = [_]Vec{ .{ .x = p.x0, .y = p.y0 }, .{ .x = p.x1, .y = p.y0 }, .{ .x = p.x1, .y = p.y1 }, .{ .x = p.x0, .y = p.y1 } };
            for (corners, 0..) |corner, i| {
                u.line(corner, corners[(i + 1) % 4], .{ 0, 0, 0, 0.6 }, 3);
                u.line(corner, corners[(i + 1) % 4], grey(0.97), 1);
            }
        }
    }

    /// Returns whether there was anything to pick.
    fn pickColors(a: *App, from: Vec, to: Vec) bool {
        const d = a.doc.?;
        const i = a.selectedMask() orelse {
            a.setTool(.view);
            return false;
        };
        if (a.raster.reading.hues.isEmpty()) a.refresh(); // clicked before anything was drawn
        const guide = &a.raster.reading.hues;
        if (guide.isEmpty()) return false;
        const each = 24;
        var found: [each * each]hues.Tint = undefined;
        var n: usize = 0;
        const view = a.shown(d).view();
        const one = @abs(to.x - from.x) < 3 and @abs(to.y - from.y) < 3;
        const steps: usize = if (one) 1 else each;
        for (0..steps) |y| for (0..steps) |x| {
            const s: Vec = if (one) from else .{ .x = std.math.lerp(from.x, to.x, @as(f32, @floatFromInt(x)) / (each - 1)), .y = std.math.lerp(from.y, to.y, @as(f32, @floatFromInt(y)) / (each - 1)) };
            const p = view.toSource(a.toFrame(s));
            if (d.proxy.sample(p.x, p.y) == null) continue;
            found[n] = guide.at(p);
            n += 1;
        };
        if (n == 0) return false;
        const limit = &d.edit.masks.items[i].colors;
        limit.* = limit.around(found[0..n]);
        return true;
    }

    fn pick(a: *App, at: Vec) void {
        const d = a.doc.?;
        const f = a.toFrame(at);
        const p = a.shown(d).view().toSource(f);
        if (a.tool == .pick_tone) {
            const i = a.selectedMask() orelse return a.setTool(.view);
            const g = &a.raster.reading.guide;
            if (g.data.len == 0) a.refresh(); // clicked before anything was drawn
            if (g.data.len == 0 or d.proxy.sample(p.x, p.y) == null) return;
            const soft = d.edit.masks.items[i].tones.soft;
            d.edit.masks.items[i].tones = .around(tone.ungraded(d.edit.tone, g.at(p)));
            d.edit.masks.items[i].tones.soft = soft;
            return a.selectMask(i);
        }
        // Measure with everything on, whatever is hidden.
        d.renderSource();
        if (a.tool == .pick_wb) {
            const wb = d.evened(d.edit.flat.use()).pickWhiteBalance(p.x, p.y) orelse return;
            d.edit.source.wb_r = wb[0];
            d.edit.source.wb_b = wb[1];
        } else if (modes.of(d.edit.medium).levels == .each) {
            const found = d.pickEnd(if (a.tool == .pick_base) .thin else .dense, p.x, p.y) catch return a.notify("Not enough memory to measure the film", .{});
            if (!found) return;
        } else {
            const t = @max(1e-6, d.proxy.sample(p.x, p.y) orelse return);
            if (a.tool == .pick_base) {
                // Keep the white end where it was.
                const white = d.edit.tone.base - d.edit.tone.range;
                d.edit.tone.base = @log10(t);
                d.edit.tone.range = std.math.clamp(d.edit.tone.base - white, 0.1, 3.5);
            } else d.edit.tone.range = std.math.clamp(d.edit.tone.base - @log10(t), 0.1, 3.5);
        }
        a.tool = .view;
    }

    fn cropOverlay(a: *App, who: ui_mod.Id) void {
        const u = &a.ui;
        const g = &a.doc.?.edit.geometry;
        a.followAspect();
        const s = a.rectToScreen(g.crop);

        if (u.active != who and !a.passive) a.level_from = null; // let go while panning
        // A drag stays what it was when it began.
        const drawing = if (u.active == who) a.level_from != null else a.leveling or a.cmd_held;
        if (drawing) {
            if (u.hot(a.viewer(), who)) u.cursor = c.FC_CURSOR_CROSSHAIR;
            if (u.grab(a.viewer(), who)) a.level_from = a.toFrame(u.mouse) else if (u.active == who and u.in.released) a.levelLine();
        } else if (u.hot(a.viewer(), who)) {
            const h = if (u.active == who) a.drag_handle else hitHandle(s, u.mouse);
            const bits: u4 = @bitCast(h);
            u.cursor = if (h.left and h.top or h.right and h.bottom) c.FC_CURSOR_NWSE //
            else if (h.right and h.top or h.left and h.bottom) c.FC_CURSOR_NESW //
            else if (h.left or h.right) c.FC_CURSOR_EW //
            else if (bits != 0) c.FC_CURSOR_NS //
            else if (s.contains(if (u.active == who) a.drag_mouse else u.mouse)) c.FC_CURSOR_HAND else c.FC_CURSOR_ROTATE;
        }
        if (drawing) {} else if (u.grab(a.viewer(), who)) {
            a.drag_handle = hitHandle(s, u.mouse);
            a.drag_rect = g.crop;
            a.drag_mouse = u.mouse;
            a.drag_angle = g.angle;
            a.drag_cancelled = false;
        } else if (u.active == who and !a.drag_cancelled and (u.in.delta.x != 0 or u.in.delta.y != 0)) a.dragCrop();

        // Redraw from the updated rectangle.
        const r = a.rectToScreen(g.crop);
        for (1..3) |i| {
            const f = @as(f32, @floatFromInt(i)) / 3;
            const x = std.math.lerp(r.x0, r.x1, f);
            const y = std.math.lerp(r.y0, r.y1, f);
            u.line(.{ .x = x, .y = r.y0 }, .{ .x = x, .y = r.y1 }, .{ 1, 1, 1, 0.22 }, 1);
            u.line(.{ .x = r.x0, .y = y }, .{ .x = r.x1, .y = y }, .{ 1, 1, 1, 0.22 }, 1);
        }
        u.border(r, grey(0.95), 0, 1);
        const m = r.center();
        for ([_]Vec{
            .{ .x = r.x0, .y = r.y0 }, .{ .x = m.x, .y = r.y0 }, .{ .x = r.x1, .y = r.y0 }, .{ .x = r.x1, .y = m.y },
            .{ .x = r.x1, .y = r.y1 }, .{ .x = m.x, .y = r.y1 }, .{ .x = r.x0, .y = r.y1 }, .{ .x = r.x0, .y = m.y },
        }) |p| {
            u.box(rect(p.x - 4.5, p.y - 4.5, 9, 9), grey(0.05), 2);
            u.box(rect(p.x - 3.5, p.y - 3.5, 7, 7), grey(0.97), 1.5);
        }
        var buf: [48]u8 = undefined;
        const size = std.fmt.bufPrint(&buf, "{d:.0} × {d:.0}", .{ g.crop.width(), g.crop.height() }) catch return;
        const tag = rect(r.x0 + 10, r.y0 + 10, u.textWidth(.body, size) + 14, 20);
        u.box(tag, .{ 0, 0, 0, 0.65 }, 4);
        u.label(tag, size, .body, theme.text, .center);

        if (a.level_from) |from| {
            const p = a.toScreen(from);
            outline(u, p, u.mouse, 1, pale);
            for ([_]Vec{ p, u.mouse }) |e| drawPin(u, e, false);
        }
    }

    /// Straighten by the line that was drawn up to the pointer.
    fn levelLine(a: *App) void {
        const from = a.level_from orelse return;
        a.level_from = null;
        // A click draws nothing.
        if (masks.length(masks.sub(a.toScreen(from), a.ui.mouse)) < 20) return;
        a.leveling = false;
        const g = &a.doc.?.edit.geometry;
        const middle = g.toSource(a.center);
        g.straighten(g.angleAlong(from, a.toFrame(a.ui.mouse)), g.crop);
        a.center = g.toFrame(middle);
        a.aspect_of = g.crop; // turning doesn't change its shape
    }

    fn hitHandle(r: Rect, p: Vec) Handle {
        const reach = 10;
        if (p.x < r.x0 - reach or p.x > r.x1 + reach or p.y < r.y0 - reach or p.y > r.y1 + reach) return .{};
        const left = @abs(p.x - r.x0) < reach;
        const top = @abs(p.y - r.y0) < reach;
        return .{
            .left = left,
            .right = !left and @abs(p.x - r.x1) < reach,
            .top = top,
            .bottom = !top and @abs(p.y - r.y1) < reach,
        };
    }

    fn dragCrop(a: *App) void {
        const u = &a.ui;
        const g = &a.doc.?.edit.geometry;
        defer a.aspect_of = g.crop;
        const start = a.drag_rect;
        const k = a.scale / a.zoom;
        const d: Vec = .{ .x = (u.mouse.x - a.drag_mouse.x) * k, .y = (u.mouse.y - a.drag_mouse.y) * k };
        const h = a.drag_handle;
        const on_screen = a.rectToScreen(start);

        if (@as(u4, @bitCast(h)) == 0 and !on_screen.contains(a.drag_mouse)) {
            const m = on_screen.center();
            const from = std.math.atan2(a.drag_mouse.y - m.y, a.drag_mouse.x - m.x);
            const to = std.math.atan2(u.mouse.y - m.y, u.mouse.x - m.x);
            var turn = std.math.radiansToDegrees(to - from);
            if (turn > 180) turn -= 360;
            if (turn < -180) turn += 360;
            g.straighten(std.math.clamp(a.drag_angle + turn, -geo.Geometry.most_angle, geo.Geometry.most_angle), start);
            return;
        }

        g.crop = start;
        if (@as(u4, @bitCast(h)) == 0) {
            // One axis at a time, so the crop slides along the image edge.
            g.dragCrop(.{ .x0 = start.x0 + d.x, .x1 = start.x1 + d.x, .y0 = start.y0, .y1 = start.y1 });
            g.dragCrop(.{ .x0 = g.crop.x0, .x1 = g.crop.x1, .y0 = start.y0 + d.y, .y1 = start.y1 + d.y });
            return;
        }
        const min = geo.Geometry.least_crop;
        g.punch = 1; // this is the crop now
        var want = start;
        if (h.left) want.x0 = @min(start.x0 + d.x, start.x1 - min);
        if (h.right) want.x1 = @max(start.x1 + d.x, start.x0 + min);
        if (h.top) want.y0 = @min(start.y0 + d.y, start.y1 - min);
        if (h.bottom) want.y1 = @max(start.y1 + d.y, start.y0 + min);
        if (aspects[a.aspect].ratio == null) {
            g.dragCrop(.{ .x0 = want.x0, .x1 = want.x1, .y0 = start.y0, .y1 = start.y1 });
            g.dragCrop(.{ .x0 = g.crop.x0, .x1 = g.crop.x1, .y0 = want.y0, .y1 = want.y1 });
            return;
        }
        // Locked: the dragged axis leads, the other follows around its anchor.
        const ratio = start.width() / start.height();
        const sides = h.left or h.right;
        const ends = h.top or h.bottom;
        const w = if (sides and ends) @max(want.width(), want.height() * ratio) else if (sides) want.width() else want.height() * ratio;
        const height = w / ratio;
        const c0 = start.center();
        if (h.left) want.x0 = start.x1 - w else if (h.right) want.x1 = start.x0 + w else {
            want.x0 = c0.x - w / 2;
            want.x1 = c0.x + w / 2;
        }
        if (h.top) want.y0 = start.y1 - height else if (h.bottom) want.y1 = start.y0 + height else {
            want.y0 = c0.y - height / 2;
            want.y1 = c0.y + height / 2;
        }
        g.dragCrop(want);
    }

    // ---- perspective -----------------------------------------------------------

    fn setTilt(a: *App, to: geo.Perspective) void {
        const g = &a.doc.?.edit.geometry;
        a.tilt_from = a.beforeTilt();
        const at = g.toSource(a.center);
        g.* = a.tilt_from;
        g.tilt(to);
        a.tilt_made = g.*;
        a.center = g.toFrame(at);
    }

    fn beforeTilt(a: *const App) geo.Geometry {
        const g = a.doc.?.edit.geometry;
        return if (std.meta.eql(a.tilt_made, g)) a.tilt_from else g;
    }

    fn autoTilt(a: *App, mode: perspective.Mode) void {
        const d = a.doc.?;
        a.hide(.perspective, false);
        const found = d.findTilt(a.beforeTilt(), mode) catch null;
        if (found) |p| a.setTilt(p) else a.notify("Too few straight lines in this picture to go by. Try Guided", .{});
    }

    fn autoBend(a: *App) void {
        const d = a.doc.?;
        a.hide(.original, false);
        const before = d.edit.original;
        a.useOriginal(d);
        const found = d.findBend() catch null;
        if (found) |f| if (f.isClear()) {
            d.edit.original.bend = f.bend;
            return;
        };
        d.edit.original = before;
        a.notify("Too few long straight lines in this picture to go by. Select several from the same lens in the grid, and use the Image menu", .{});
    }

    fn followGuides(a: *App) void {
        const g = a.doc.?.edit.geometry;
        if (a.guide_count < 2) return;
        a.setTilt(perspective.follow(a.guides[0..a.guide_count], g, a.doc.?.filmFocal()).besides(g.angle));
    }

    /// Guides are kept where no lens has bent them.
    fn guidePane(a: *App, v: Rect, who: ui_mod.Id) void {
        const u = &a.ui;
        const g = &a.doc.?.edit.geometry;
        const reach = 9;
        var near: ?@TypeOf(a.guide_drag.?) = null;
        for (a.guides[0..a.guide_count], 0..) |l, i| for ([_]Vec{ l.a, l.b }, 0..) |p, k| {
            if (masks.length(masks.sub(a.toScreen(g.toFrame(p)), u.mouse)) < reach) near = .{ .line = i, .second = k == 1 };
        };
        if (u.hot(v, who)) u.cursor = if (near != null) c.FC_CURSOR_HAND else c.FC_CURSOR_CROSSHAIR;
        const here = g.toSource(a.toFrame(u.mouse));
        if (u.grab(v, who)) {
            a.guide_drag = near;
            if (near == null and a.guide_count < a.guides.len) {
                a.guides[a.guide_count] = .{ .a = here, .b = here, .upright = true };
                a.guide_drag = .{ .line = a.guide_count, .second = true };
                a.guide_count += 1;
            }
        } else if (u.active == who) if (a.guide_drag) |drag| {
            const l = &a.guides[drag.line];
            if (u.in.delta.x != 0 or u.in.delta.y != 0) {
                if (drag.second) l.b = here else l.a = here;
                const way = masks.sub(g.toFrame(l.b), g.toFrame(l.a));
                l.upright = @abs(way.y) > @abs(way.x);
            }
            if (u.in.released) {
                // A click draws nothing.
                if (masks.length(masks.sub(a.toScreen(g.toFrame(l.a)), a.toScreen(g.toFrame(l.b)))) < 20) {
                    a.guide_count -= 1;
                    std.mem.swap(perspective.Guide, l, &a.guides[a.guide_count]);
                }
                a.guide_drag = null;
                a.followGuides();
            }
        };
        for (a.guides[0..a.guide_count]) |l| {
            const p = a.toScreen(g.toFrame(l.a));
            const q = a.toScreen(g.toFrame(l.b));
            outline(u, p, q, 1, pale);
            for ([_]Vec{ p, q }) |e| drawPin(u, e, false);
        }
    }

    /// Drag across the chart, then its corners into place.
    fn chartPane(a: *App, v: Rect, who: ui_mod.Id) void {
        const u = &a.ui;
        const d = a.doc.?;
        if (!hasTool(d, .chart)) return a.setTool(.view);
        const view = a.shown(d).view();
        const here = view.toSource(a.toFrame(u.mouse));
        var near: ?usize = null;
        if (a.chart_at) |q| for (q.corners, 0..) |p, i| {
            if (masks.length(masks.sub(a.toScreen(view.toFrame(p)), u.mouse)) < 11) near = i;
        };
        const inside = if (a.chart_at) |q| q.contains(here) else false;
        if (u.hot(v, who)) u.cursor = if (near != null or inside) c.FC_CURSOR_HAND else c.FC_CURSOR_CROSSHAIR;
        if (u.grab(v, who)) {
            a.chart_drag = if (near) |i| .{ .corner = i } else if (inside) .{ .all = here } else .{ .new = u.mouse };
        } else if (u.active == who) if (a.chart_drag) |*drag| {
            switch (drag.*) {
                .corner => |i| a.chart_at.?.corners[i] = here,
                .all => |*from| {
                    const by = masks.sub(here, from.*);
                    for (&a.chart_at.?.corners) |*p| p.* = add(p.*, by);
                    from.* = here;
                },
                // A click draws nothing.
                .new => |from| if (@min(@abs(u.mouse.x - from.x), @abs(u.mouse.y - from.y)) > 10) {
                    const to = u.mouse;
                    var q: chart.Quad = undefined;
                    for (&q.corners, [4]Vec{ from, .{ .x = to.x, .y = from.y }, to, .{ .x = from.x, .y = to.y } }) |*o, p| o.* = view.toSource(a.toFrame(p));
                    a.chart_at = q;
                },
            }
            if (u.in.released) a.chart_drag = null;
        };
        const q = a.chart_at orelse return;
        const sound = q.isSound();
        const on: ui_mod.Color = if (sound) pale else theme.accent;
        var corners: [4]Vec = undefined;
        for (&corners, q.corners) |*o, p| o.* = a.toScreen(view.toFrame(p));
        for (corners, 0..) |p, i| outline(u, p, corners[(i + 1) % 4], 1, on);
        if (sound) for (0..chart.count) |patch| {
            var square = q.along().middle(patch);
            for (&square) |*p| p.* = a.toScreen(view.toFrame(p.*));
            for (square, 0..) |p, i| outline(u, p, square[(i + 1) % 4], 0.8, on);
        };
        for (corners) |p| drawPin(u, p, false);
    }

    /// Drag to lay the test strip, click a band to use its exposure or grade.
    fn stripPane(a: *App, v: Rect, who: ui_mod.Id) void {
        const u = &a.ui;
        const d = a.doc.?;
        const crop = a.rectToScreen(a.shown(d).geometry.crop);
        const s = &a.strip;
        if (u.hot(v, who)) u.cursor = if (a.strip_laying) c.FC_CURSOR_CROSSHAIR else c.FC_CURSOR_ARROW;
        if (u.grab(v, who)) {
            a.strip_press = u.mouse;
            a.strip_laying = false;
        } else if (u.active == who) if (a.strip_press) |from| {
            if (masks.length(masks.sub(u.mouse, from)) > 12) a.strip_laying = true;
            if (a.strip_laying) {
                s.from = Strip.share(crop, from);
                s.to = Strip.share(crop, u.mouse);
            }
            if (u.in.released) {
                if (!a.strip_laying and crop.contains(u.mouse)) {
                    const i = s.band(crop, u.mouse);
                    switch (s.tests) {
                        .exposure => if (s.offset(i) != 0) {
                            d.edit.tone.exposure += s.offset(i);
                            a.notify("Exposure {s} · the strip is around it now", .{a.stripValue((s.steps - 1) / 2)});
                        },
                        .grade => {
                            const p = &d.edit.tone.printing;
                            const g = s.grades(p.grade).list[i];
                            if (p.split or p.grade != g) {
                                a.notify("Paper grade {s}", .{a.stripValue(i)});
                                p.split = false;
                                p.grade = g;
                            }
                        },
                    }
                }
                a.strip_press = null;
                a.strip_laying = false;
            }
        };
        if (a.compare) return;
        const under: ?usize = if (crop.contains(u.mouse) and !a.strip_laying) s.band(crop, u.mouse) else null;
        if (a.strip_laying) outline(u, a.strip_press.?, u.mouse, 1, pale);
        for (0..s.count()) |i| {
            const m = s.middle(crop, i);
            const text = a.stripValue(i);
            const w = u.textWidth(.body, text) + 14;
            const tag = rect(m.x - w / 2, m.y - 10, w, 20);
            const chosen = under == i;
            u.box(tag, if (chosen) theme.accent else .{ 0, 0, 0, 0.65 }, 4);
            u.label(tag, text, .body, theme.text, .center);
        }
    }

    /// What the scopes measure in a frame, unless that is all of the crop.
    pub fn measuredArea(a: *const App, g: geo.Geometry) ?Rect {
        if (a.page != .edit) return null;
        const m = a.measured orelse return null;
        return g.carried(m.box, m.in).overlap(g.crop);
    }

    fn forgetArea(a: *App) void {
        a.measured = null;
        a.area_drag = null;
    }

    fn toggleArea(a: *App) void {
        if (a.tool != .area) return a.setTool(.area);
        a.forgetArea();
        a.setTool(.view);
    }

    /// Drag a box for the scopes to measure, or move the one there is.
    fn areaPane(a: *App, v: Rect, who: ui_mod.Id) void {
        const u = &a.ui;
        const g = a.shown(a.doc.?).geometry;
        const at = a.toFrame(u.mouse);
        const box = a.measuredArea(g);
        const over = if (box) |b| b.contains(at) else false;
        if (u.hot(v, who)) {
            const moving = if (a.area_drag) |drag| drag.box != null else false;
            u.cursor = if (moving) c.FC_CURSOR_GRAB else if (over and a.area_drag == null) c.FC_CURSOR_HAND else c.FC_CURSOR_CROSSHAIR;
        }
        if (u.grab(v, who)) {
            a.area_drag = .{ .from = at, .box = if (over) box else null };
        } else if (u.active == who) if (a.area_drag) |*drag| {
            if (masks.length(masks.sub(u.mouse, a.toScreen(drag.from))) > 4) drag.moved = true;
            if (drag.moved) {
                if (drag.box) |b| {
                    // Kept inside the crop, and its size.
                    a.measured = .{ .in = g, .box = b.at(.{
                        .x = @max(g.crop.x0 - b.x0, @min(g.crop.x1 - b.x1, at.x - drag.from.x)),
                        .y = @max(g.crop.y0 - b.y0, @min(g.crop.y1 - b.y1, at.y - drag.from.y)),
                    }) };
                } else {
                    const drawn: Rect = .{ .x0 = @min(drag.from.x, at.x), .y0 = @min(drag.from.y, at.y), .x1 = @max(drag.from.x, at.x), .y1 = @max(drag.from.y, at.y) };
                    a.measured = if (drawn.overlap(g.crop)) |b| .{ .in = g, .box = b } else null;
                }
            } else if (u.in.released and drag.box == null) a.measured = null;
            if (u.in.released) a.area_drag = null;
            c.fc_request_redraw_in(0);
        };
    }

    fn drawArea(a: *App) void {
        if (a.solo or a.tool == .crop) return;
        const r = a.rectToScreen(a.measuredArea(a.shown(a.doc.?).geometry) orelse return);
        const corners = [_]Vec{ .{ .x = r.x0, .y = r.y0 }, .{ .x = r.x1, .y = r.y0 }, .{ .x = r.x1, .y = r.y1 }, .{ .x = r.x0, .y = r.y1 } };
        for (corners, 0..) |p, i| outline(&a.ui, p, corners[(i + 1) % 4], 1, pale);
    }

    /// Off, then bands upright, then level, then off again.
    fn cycleStrip(a: *App) void {
        const d = a.doc orelse return;
        const crop = a.rectToScreen(a.shown(d).geometry.crop);
        if (a.tool != .strip) {
            a.setTool(.strip);
            if (a.tool != .strip) return;
            // A strip laid by hand with upright bands is kept.
            if (a.strip.turned(crop) != .vertical) a.strip = a.strip.laid(.vertical);
        } else if (a.strip.turned(crop) == .vertical) {
            a.strip = a.strip.laid(.horizontal);
        } else a.setTool(.view);
    }

    /// The exposure or the grade that band `i` of the test strip shows.
    fn stripValue(a: *App, i: usize) []const u8 {
        if (a.strip.tests == .grade) return tone.Printing.name(a.strip.grades(a.doc.?.edit.tone.printing.grade).list[i], &a.strip_text[i]);
        const value = a.doc.?.edit.tone.exposure + a.strip.offset(i);
        const r = @round(value * 100) / 100 + 0.0;
        const sign = if (r < 0) "−" else if (r > 0) "+" else "";
        return std.fmt.bufPrint(&a.strip_text[i], "{s}{d:.2}", .{ sign, @abs(r) }) catch "";
    }

    fn drawGrid(a: *App) void {
        const u = &a.ui;
        const r = a.rectToScreen(a.shown(a.doc.?).geometry.crop);
        const n = 12;
        for (1..n) |i| {
            const f = @as(f32, @floatFromInt(i)) / n;
            const x = std.math.lerp(r.x0, r.x1, f);
            const y = std.math.lerp(r.y0, r.y1, f);
            u.line(.{ .x = x, .y = r.y0 }, .{ .x = x, .y = r.y1 }, .{ 1, 1, 1, 0.3 }, 1);
            u.line(.{ .x = r.x0, .y = y }, .{ .x = r.x1, .y = y }, .{ 1, 1, 1, 0.3 }, 1);
        }
    }

    // ---- healing ---------------------------------------------------------------

    fn healRadius(a: *const App) f32 {
        return @exp2(switch (a.healing) {
            .drying => a.drying_size,
            .spill => a.spill_size,
            .edge => a.edge_size,
            else => if (a.healsWithAi()) a.ai_size else a.heal_size,
        });
    }

    fn healSize(a: *App) *f32 {
        return switch (a.healing) {
            .drying => &a.drying_size,
            .spill => &a.spill_size,
            .edge => &a.edge_size,
            else => if (a.healsWithAi()) &a.ai_size else &a.heal_size,
        };
    }

    /// Whether there is a search for what is being repaired.
    fn canFind(a: *const App) bool {
        return !a.healing.isPatch() and !a.healsWithAi();
    }

    fn setHealing(a: *App, kind: heal.Spot.Kind) void {
        // Both kinds of spills are looked for together.
        const same = a.healing.isSpill() and kind.isSpill();
        a.healing = kind;
        a.heal_ai = false;
        a.selectHeal(null);
        if (!same) a.forgetDust();
    }

    fn selectedHeal(a: *const App) ?usize {
        const i = a.healed orelse return null;
        const d = a.doc orelse return null;
        return if (i < d.edit.heal.len) i else null;
    }

    /// The selected repair if it copies film from elsewhere.
    fn selectedCopy(a: *const App) ?usize {
        const i = a.selectedHeal() orelse return null;
        const s = &a.doc.?.edit.heal[i];
        return if (s.kind == .film and !a.fillsWithAi(s)) i else null;
    }

    /// Whether a repair shows what AI made, and not a copy.
    fn fillsWithAi(a: *const App, s: *const heal.Spot) bool {
        return s.isAi() and inColor(a.doc.?) and inpaint.works(s.model.slice());
    }

    /// Whether the brush is the one that fills with AI.
    fn healsWithAi(a: *const App) bool {
        const d = a.doc orelse return false;
        return a.heal_ai and a.healing == .film and d.edit.medium == .color_digital;
    }

    fn setHealAi(a: *App) void {
        a.setHealing(.film);
        a.heal_ai = true;
        a.forgetDust();
    }

    /// The next thing to repair, around and around. AI is the last.
    fn nextHealing(a: *App, d: *const Document) void {
        const next = modes.of(d.edit.medium).repairAfter(a.healing);
        if (next == .film and d.edit.medium == .color_digital and !a.healsWithAi()) return a.setHealAi();
        a.setHealing(if (a.healsWithAi()) .film else next);
    }

    /// What the next repair is filled with. Empty to copy, null if the model isn't there.
    fn healModel(a: *const App) ?models.Name {
        if (!a.healsWithAi()) return .{};
        const newest = models.newest(.heal);
        return if (models.ready[newest]) models.nameOf(newest) else null;
    }

    /// Which model the repairs were made with, and what to do if it isn't there.
    fn healModels(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const list = d.edit.heal;
        const newest = models.newest(.heal);
        var missing: ?usize = null;
        var unknown = false;
        var older = false;
        var any = false;
        for (list) |*s| if (s.isAi()) {
            any = true;
            const i = models.known(.heal, s.model.slice()) orelse {
                unknown = true;
                continue;
            };
            if (!inpaint.works(s.model.slice())) missing = i;
            older = older or i != newest;
        };
        var buf: [128]u8 = undefined;
        // Before there are any, for the brush.
        const wanted = missing == null and a.healsWithAi() and !models.ready[newest];
        if (wanted) missing = newest;
        if (!any and !wanted) return;
        if (unknown) u.label(col.row(20), "Copied: the AI model is too new for this app", .body, theme.dim, .left);
        if (missing) |i| {
            const name = models.about(i).name;
            const state = c.fc_model_state(@intCast(i));
            if (state.loading) {
                u.label(col.row(20), std.fmt.bufPrint(&buf, "Downloading {s}… {d:.0}%", .{ name, 100 * state.share }) catch "", .body, theme.dim, .left);
            } else if (models.ready[i]) {
                u.label(col.row(20), std.fmt.bufPrint(&buf, "Copied, as this failed: {s}", .{name}) catch "", .body, theme.dim, .left);
            } else {
                u.label(col.row(20), std.fmt.bufPrint(&buf, "{s}{s}", .{ if (wanted) "Needs the AI model " else "Copied, without the AI model ", name }) catch "", .body, theme.dim, .left);
                if (u.button(col.row(24), std.fmt.bufPrint(&buf, "Download {s}", .{name}) catch "", .{})) c.fc_model_download(@intCast(i));
            }
        }
        if (older and models.ready[newest]) {
            if (u.button(col.row(24), std.fmt.bufPrint(&buf, "Change all to {s}", .{models.about(newest).name}) catch "", .{}))
                d.changeHealModels(models.nameOf(newest)) catch a.notify("Not enough memory", .{});
        }
    }

    fn selectHeal(a: *App, i: ?usize) void {
        a.healed = i;
        a.heal_tries = 0;
        a.heal_side = null;
    }

    fn removeHeal(a: *App) void {
        const i = a.selectedHeal() orelse return;
        a.doc.?.removeHeal(i) catch return a.notify("Not enough memory", .{});
        a.selectHeal(null);
    }

    /// Repair the selected place with other film than so far.
    fn healAgain(a: *App) void {
        const i = a.selectedCopy() orelse return;
        const d = a.doc.?;
        if (a.heal_tries == a.heal_tried.len) a.heal_tries = 0;
        a.heal_tried[a.heal_tries] = d.edit.heal[i].from;
        a.heal_tries += 1;
        const found = d.otherSource(i, a.heal_tried[0..a.heal_tries]) catch null;
        // Out of ideas: start over with the best one.
        if (found == null) a.heal_tries = 0;
        const from = found orelse (d.otherSource(i, &.{}) catch null) orelse return;
        d.setHealSource(i, from) catch a.notify("Not enough memory", .{});
    }

    /// What was found, unless the scan has changed since.
    fn foundDust(a: *App) ?*Dust {
        const f = if (a.dust) |*f| f else return null;
        const d = a.doc orelse return null;
        return if (sameScan(d.edit.rendered(), f.scan)) f else null;
    }

    fn healSense(a: *App) *f32 {
        return switch (a.healing) {
            .drying => &a.drying_sense,
            .spill, .edge => &a.spill_sense,
            else => &a.dust_sense,
        };
    }

    fn toggleDust(a: *App) void {
        if (a.finding != null or a.foundDust() != null) a.forgetDust() else a.findDust();
    }

    fn forgetDust(a: *App) void {
        if (a.finding) |f| {
            f.progress.stop();
            a.dropFinding(f);
        }
        if (a.dust) |*f| f.arena.deinit();
        a.dust = null;
    }

    /// Waits for the search to end, which it soon does once stopped.
    fn dropFinding(a: *App, f: *Finding) void {
        if (f.thread) |t| t.join();
        f.arena.deinit();
        a.gpa.free(f.pixels);
        a.gpa.destroy(f);
        a.finding = null;
    }

    fn finishFinding(a: *App, f: *Finding) void {
        defer a.dropFinding(f);
        const specks = a.stillThere(f.specks orelse return a.notify("Not enough memory", .{}), f.scan.heal);
        const left = f.arena.allocator().alloc(bool, specks.len) catch return a.notify("Not enough memory", .{});
        @memset(left, false);
        a.dust = .{ .arena = f.arena, .specks = specks, .left = left, .scan = f.scan };
        f.arena = .init(a.gpa); // the other one is still needed
    }

    /// Drops those that are gone since there were only the repairs `then`. A stroke over
    /// many may well leave some.
    fn stillThere(a: *const App, specks: []dust.Speck, then: heal.List) []dust.Speck {
        const d = a.doc orelse return specks;
        d.renderSource();
        var kept: usize = 0;
        next: for (specks) |s| {
            const q = s.spots[0];
            made: for (d.edit.heal) |r| {
                if (r.kind != q.kind) continue;
                for (then) |o| if (o.points.xy.ptr == r.points.xy.ptr) continue :made;
                var under: usize = 0;
                for (q.points.xy) |p| under += @intFromBool(r.distance(masks.vec(p), false) <= r.radius);
                if (2 * under > q.points.xy.len and (!q.kind.isSpill() or !stains.shows(a.gpa, d.pixels, d.source.info.width, q))) continue :next;
            }
            specks[kept] = s;
            kept += 1;
        }
        return specks[0..kept];
    }

    fn findBehind(a: *App, d: *const Document) !void {
        const f = try a.gpa.create(Finding);
        errdefer a.gpa.destroy(f);
        const pixels = try a.gpa.dupe(f16, d.pixels);
        errdefer a.gpa.free(pixels);
        const w = d.source.info.width;
        f.* = .{ .kind = a.healing, .along = filmAlong(w, pixels.len / w), .pixels = pixels, .w = w, .arena = .init(a.gpa), .scan = d.edit.rendered() };
        // Scripts only have to wait for spills, which take many seconds.
        if (!a.gradual and !a.healing.isSpill()) {
            f.run(a.gpa);
            a.finding = f;
            return a.finishFinding(f);
        }
        f.thread = try std.Thread.spawn(.{}, Finding.run, .{ f, a.gpa });
        a.finding = f;
    }

    /// Whether two are of the same scan. Repairs made meanwhile don't matter.
    fn sameScan(p: document.Rendered, q: document.Rendered) bool {
        var other = p;
        other.heal = q.heal;
        return std.meta.eql(other, q);
    }

    fn findDust(a: *App) void {
        const d = a.doc orelse return;
        if (a.tool != .heal) a.setTool(.heal);
        a.forgetDust();
        a.selectHeal(null);
        d.renderSource();
        a.findBehind(d) catch a.notify("The search could not start", .{});
    }

    /// Which way the film runs in the scan, as set in the Settings window.
    fn filmAlong(w: usize, h: usize) dust.Along {
        return switch (preferences.filmRuns()) {
            .either => .either,
            .long => if (w >= h) .rows else .columns,
            .short => if (w >= h) .columns else .rows,
        };
    }

    /// Whether a mark is clear enough and in the part of the scan that is used.
    fn showsDust(a: *App, s: dust.Speck) bool {
        const least = 8 * std.math.pow(f32, dust.least_score / 8.0, a.healSense().* / 100);
        if (s.score < least) return false;
        const g = &a.doc.?.edit.geometry;
        if (a.healing != .film) {
            // Beyond the frame are the edges of the film, which look much the same.
            var inside: usize = 0;
            const xy = s.spots[0].points.xy;
            for (xy) |p| inside += @intFromBool(g.crop.contains(g.toFrame(masks.vec(p))));
            return 2 * inside > xy.len;
        }
        // A scratch may well go on beyond the frame.
        for (s.spots) |q| for (q.points.xy) |p| if (g.crop.contains(g.toFrame(masks.vec(p)))) return true;
        return false;
    }

    /// How many would be repaired.
    fn countDust(a: *App) usize {
        const f = a.foundDust() orelse return 0;
        var n: usize = 0;
        for (f.specks, f.left) |s, left| n += @intFromBool(!left and a.showsDust(s));
        return n;
    }

    fn repairDust(a: *App) void {
        const f = a.foundDust() orelse return;
        const d = a.doc.?;
        var spots: std.ArrayList(heal.Spot) = .empty;
        for (f.specks, f.left) |s, left| if (!left and a.showsDust(s)) spots.appendSlice(a.gpa, s.spots) catch {
            spots.deinit(a.gpa);
            return a.notify("Not enough memory", .{});
        };
        const job = d.startMending(spots.items) catch {
            spots.deinit(a.gpa);
            return a.notify("Not enough memory", .{});
        };
        a.mend = .{ .job = job, .spots = spots, .found = a.dust.?, .film = a.healing == .film };
        a.dust = null;
        a.selectHeal(null);
        if (!a.gradual) a.finishMend();
    }

    fn finishMend(a: *App) void {
        a.stepMend(null);
    }

    fn stepMend(a: *App, until: ?document.Until) void {
        const m = if (a.mend) |*m| m else return;
        const d = a.doc.?;
        const done = d.mendSome(&m.job, until) catch null;
        if (done == false) return;
        defer {
            d.dropMending(&m.job);
            m.spots.deinit(a.gpa);
            m.found.arena.deinit();
            a.mend = null;
        }
        if (done == null) return a.notify("Not enough memory", .{});
        d.finishMending(&m.job) catch return a.notify("Not enough memory", .{});
        // What was taken away with another mark is no loss.
        if (m.job.made < m.spots.items.len and m.film) a.notify("No film nearby to repair {d} of them with", .{m.spots.items.len - m.job.made});
        a.commit();
    }

    /// The mark at a position in the scan. Of several, the smallest, as the others can be
    /// reached beside it.
    fn dustAt(a: *App, p: Vec) ?usize {
        const f = a.foundDust() orelse return null;
        var best: ?usize = null;
        var least = std.math.inf(f32);
        for (f.specks, 0..) |s, i| {
            if (!a.showsDust(s)) continue;
            for (s.spots) |q| if (q.radius < least and q.distance(p, false) <= a.healReach(q)) {
                best = i;
                least = q.radius;
            };
        }
        return best;
    }

    /// The repair at a position in the scan. The last one made is on top.
    fn healAt(a: *const App, p: Vec) ?usize {
        const list = a.doc.?.edit.heal;
        var i = list.len;
        while (i > 0) {
            i -= 1;
            const off = list[i].distance(p, false) - a.healReach(list[i]);
            // Those of spills may cover much of the picture, with more to repair in it.
            if (if (list[i].kind.isSpill()) @abs(off) <= 6 * a.scale / a.zoom else off <= 0) return i;
        }
        return null;
    }

    /// Small repairs are drawn larger, so that they can be found and clicked.
    fn healReach(a: *const App, s: heal.Spot) f32 {
        return @max(s.radius, 4 * a.scale / a.zoom);
    }

    fn tellPatch(a: *App, found: std.meta.Tag(patching.Found)) void {
        switch (found) {
            .patch => {},
            .none => a.notify("No edge of a patch stands out there; draw the outline closer to it", .{}),
            .too_strong => a.notify("Too strong to even out, there is hardly a picture left under it; cover it with Dust", .{}),
        }
    }

    /// From a side that was drawn to where the mouse is, or as wide as it is long.
    fn drawnBox(a: *App, side: [2]Vec, at: Vec) patching.Box {
        var box: patching.Box = .through(side[0], side[1], at);
        if (a.ui.in.shift) {
            const d = masks.sub(side[1], side[0]);
            const left = masks.dot(masks.sub(at, side[0]), .{ .x = -d.y, .y = d.x }) >= 0;
            box = .through(side[0], side[1], add(side[0], if (left) Vec{ .x = -d.y, .y = d.x } else Vec{ .x = d.y, .y = -d.x }));
        }
        return box;
    }

    fn healPane(a: *App, v: Rect, who: ui_mod.Id) void {
        const u = &a.ui;
        const d = a.doc.?;
        const over = u.hot(v, who);
        const at = a.sourceAt(u.mouse);
        const on_source = if (a.selectedCopy()) |i| d.edit.heal[i].distance(at, true) <= a.healReach(d.edit.heal[i]) else false;
        const mark = a.dustAt(at);
        const on_spot = mark != null or (a.heal_outlines and a.healAt(at) != null);
        if (over) u.cursor = if (a.heal_drag == .source) c.FC_CURSOR_GRAB else if (a.heal_drag == .none and (on_source or on_spot)) c.FC_CURSOR_HAND else c.FC_CURSOR_CROSSHAIR;

        if (u.grab(v, who)) {
            a.drag_mouse = u.mouse;
            if (on_source) {
                a.heal_drag = .source;
                a.heal_start = d.edit.heal[a.healed.?].from;
            } else if (a.healing.isPatch()) {
                a.heal_drag = if (a.healing == .patch) .disc else .side;
            } else {
                a.heal_drag = .paint;
                a.stroke.clearRetainingCapacity();
                a.stroke_levels.clearRetainingCapacity();
                a.strokeTo(u.mouse, a.healRadius() * 0.25);
            }
        } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) switch (a.heal_drag) {
            .none, .disc, .side => {},
            .paint => a.strokeTo(u.mouse, a.healRadius() * 0.25),
            .source => if (a.selectedHeal()) |i| {
                const by = masks.sub(at, a.sourceAt(a.drag_mouse));
                var from = a.heal_start;
                // Even, as in heal.findSource.
                inline for (.{ by.x, by.y }, 0..) |b, k| from[k] = 2 * @divFloor(from[k] + @as(i32, @intFromFloat(@round(std.math.clamp(b, -1e5, 1e5)))), 2);
                d.setHealSource(i, from) catch {};
            },
        };
        if (u.active == who and u.in.released) {
            if (a.heal_drag == .disc) {
                const middle = a.sourceAt(a.drag_mouse);
                if (masks.length(masks.sub(u.mouse, a.drag_mouse)) < 3) {
                    const hit = if (a.heal_outlines) a.healAt(at) else null;
                    if (hit) |i| a.selectHeal(if (a.healed == i) null else i) else a.notify("Drag from the middle of the patch to its edge", .{});
                } else {
                    a.selectHeal(null);
                    a.tellPatch(d.addPatch(middle, masks.length(masks.sub(at, middle))) catch .none);
                }
            } else if (a.heal_drag == .side) {
                if (a.heal_side) |side| {
                    const box = a.drawnBox(side, at);
                    if (2 * box.half[1] * a.zoom / a.scale < 4) {
                        a.notify("Move to the opposite side of the patch first", .{});
                    } else {
                        a.selectHeal(null);
                        // Drawn to within a few points on the screen, so it helps to zoom in.
                        a.tellPatch(d.addBox(box, 10 * a.scale / a.zoom) catch .none);
                    }
                } else if (masks.length(masks.sub(u.mouse, a.drag_mouse)) < 3) {
                    const hit = if (a.heal_outlines) a.healAt(at) else null;
                    if (hit) |i| a.selectHeal(if (a.healed == i) null else i) else a.notify("Drag along one side of the patch", .{});
                } else {
                    a.selectHeal(null);
                    a.heal_side = .{ a.sourceAt(a.drag_mouse), at };
                }
            } else if (a.heal_drag == .paint) {
                const still = masks.length(masks.sub(u.mouse, a.drag_mouse)) < 3;
                if (still and a.stroke.items.len > 1) a.stroke.shrinkRetainingCapacity(1);
                const hit = if (still and a.heal_outlines) a.healAt(at) else null;
                if (still and mark != null) {
                    const left = &a.dust.?.left[mark.?];
                    left.* = !left.*;
                } else if (hit) |i| a.selectHeal(if (a.healed == i) null else i) else if (a.stroke.items.len > 0) {
                    const p = masks.vec(a.stroke.items[0]);
                    const g = &d.edit.geometry;
                    a.selectHeal(null);
                    if (p.x >= 0 and p.y >= 0 and p.x < g.src_w and p.y < g.src_h) {
                        if (a.healing == .drying) {
                            const found = d.addDrying(a.healRadius(), a.stroke.items) catch false;
                            if (!found) a.notify("Nothing stands out there; keep the mark well inside the brush, and paint along more of a line", .{});
                        } else if (a.healing == .spill) {
                            const found = d.addSpill(a.healRadius(), a.stroke.items) catch false;
                            if (!found) a.notify("No spill stands out there; keep all of it inside the brush, with some film around it", .{});
                        } else if (a.healing == .edge) {
                            const found = d.addEdge(a.healRadius(), a.stroke.items) catch false;
                            if (!found) a.notify("No edge stands out there; paint along more of it, and keep it well inside the brush", .{});
                        } else if (a.healModel()) |model| {
                            const found = d.addHeal(a.healRadius(), a.stroke.items, model) catch false;
                            if (!found) a.notify("No film nearby to repair this with; try a smaller brush", .{});
                        } else a.notify("Download the AI model first, under Heal", .{});
                    }
                }
            }
            a.heal_drag = .none;
        }

        if (a.heal_drag == .disc) {
            const r = masks.length(masks.sub(u.mouse, a.drag_mouse));
            if (r >= 3) circle(u, a.drag_mouse, r, 0.9);
        }
        if (a.heal_side) |side| {
            const q = a.drawnBox(side, at).corners();
            for (q, 0..) |p, i| outline(u, a.sourceToScreen(p), a.sourceToScreen(q[(i + 1) % 4]), 0.9, pale);
        } else if (a.heal_drag == .side) outline(u, a.drag_mouse, u.mouse, 0.9, pale);
        if (a.heal_drag == .paint) {
            const width = @max(2, 2 * a.healRadius() * a.zoom / a.scale);
            for (a.stroke.items, 0..) |q, i| u.line(a.sourceToScreen(masks.vec(a.stroke.items[i -| 1])), a.sourceToScreen(masks.vec(q)), .{ 1, 1, 1, 0.35 }, width);
        }
        if (a.heal_outlines) for (d.edit.heal, 0..) |s, i| {
            if (a.healed != i) a.drawHeal(s, false, 0.55, pale);
        };
        if (a.foundDust()) |f| for (f.specks, f.left) |s, left| if (a.showsDust(s)) {
            for (s.spots) |q| a.drawHeal(q, left, if (left) 0.4 else 1, if (left) pale else theme.accent);
        };
        if (a.selectedHeal()) |i| {
            const s = d.edit.heal[i];
            a.drawHeal(s, false, 1, pale);
            const copied = a.selectedCopy() != null;
            if (copied) a.drawHeal(s, true, 0.8, pale);
            if (copied and s.points.xy.len > 0) {
                const p = masks.vec(s.points.xy[0]);
                const from = a.sourceToScreen(add(p, masks.vec(s.from)));
                const to = a.sourceToScreen(p);
                const gap = masks.sub(to, from);
                const r = a.healReach(s) * a.zoom / a.scale;
                const len = masks.length(gap);
                if (len > 2 * r) outline(u, add(from, scaled(gap, r / len)), masks.sub(to, scaled(gap, r / len)), 0.5, pale);
            }
        }
        if (over and !a.healing.isPatch() and a.heal_drag != .source and !(a.heal_drag == .none and (on_source or on_spot))) circle(u, u.mouse, @max(2, a.healRadius() * a.zoom / a.scale), 0.9);
    }

    /// The outline of a repair or, dashed, of what it is made with.
    fn drawHeal(a: *App, s: heal.Spot, source: bool, strength: f32, ink: ui_mod.Color) void {
        const u = &a.ui;
        const xy = s.points.xy;
        if (xy.len == 0) return;
        const by: Vec = if (source) masks.vec(s.from) else .{ .x = 0, .y = 0 };
        const r = a.healReach(s) * a.zoom / a.scale;
        var last = a.sourceToScreen(add(masks.vec(xy[0]), by));
        const end = a.sourceToScreen(add(masks.vec(xy[xy.len - 1]), by));
        // Nothing to draw for those far out of sight.
        const v = inset(u.clip, -r - 2);
        if (s.kind.isPatch()) {
            last = end;
            for (patching.outline(s)) |q| {
                const p = a.sourceToScreen(masks.vec(q));
                outline(u, last, p, strength, ink);
                last = p;
            }
            return;
        }
        if (xy.len == 1 and !v.contains(last)) return;
        if (xy.len == 1) return arc(u, last, r, 0, std.math.tau, source, strength, ink);
        for (xy[1..], 0..) |q, i| {
            const p = a.sourceToScreen(add(masks.vec(q), by));
            const along = masks.sub(p, last);
            const len = masks.length(along);
            if (len < 1) continue;
            const side = scaled(.{ .x = -along.y, .y = along.x }, r / len);
            if (!source or i % 2 == 0) for ([_]f32{ -1, 1 }) |k| outline(u, add(last, scaled(side, k)), add(p, scaled(side, k)), strength, ink);
            last = p;
        }
        const first = a.sourceToScreen(add(masks.vec(xy[0]), by));
        const second = a.sourceToScreen(add(masks.vec(xy[1]), by));
        const before = a.sourceToScreen(add(masks.vec(xy[xy.len - 2]), by));
        const a0 = std.math.atan2(first.y - second.y, first.x - second.x);
        const a1 = std.math.atan2(end.y - before.y, end.x - before.x);
        arc(u, first, r, a0 - std.math.pi / 2.0, a0 + std.math.pi / 2.0, source, strength, ink);
        arc(u, end, r, a1 - std.math.pi / 2.0, a1 + std.math.pi / 2.0, source, strength, ink);
    }

    fn noiseSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const s = &d.edit.noise;
        const b = Column.cells(col.row(24), 2);
        if (u.button(b[0], "Enable", .{ .on = s.enabled })) a.toggleNoise(d);
        if (u.button(b[1], "Auto", .{ .enabled = s.enabled })) a.autoNoise(d);
        if (!s.enabled) return;
        col.y += 4;
        if (u.segmented(col.row(26), &.{ "Standard", "AI" }, if (s.ai) 1 else 0)) |i| a.setNoiseAi(d, i == 1);
        col.y += 4;
        const usual: noise.Settings = .{};
        const part: Ui.Slider = .{ .min = 0, .max = 1, .default = usual.luminance, .scale = 100, .decimals = 0 };
        _ = u.slider(col.row(24), "Luminance", &s.luminance, part);
        var of_color = part;
        of_color.default = usual.color;
        _ = u.slider(col.row(24), "Color", &s.color, of_color);
        if (!s.ai) {
            var of_detail = part;
            of_detail.default = usual.detail;
            _ = u.slider(col.row(24), "Detail", &s.detail, of_detail);
        }
        if (a.denoising) |j| {
            var buf: [64]u8 = undefined;
            u.label(col.row(20), std.fmt.bufPrint(&buf, "Finding the noise… {d:.0}%", .{100 * j.progress.share()}) catch "", .body, theme.dim, .left);
        } else if (d.noiseless) u.label(col.row(20), "The noise can’t be measured", .body, theme.dim, .left);
        if (s.ai) a.noiseModel(col, d);
    }

    /// Which model the picture was edited with, and what to do if it isn't there.
    fn noiseModel(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const s = &d.edit.noise;
        var buf: [128]u8 = undefined;
        const i = denoiser.known(s.model.slice()) orelse {
            u.label(col.row(20), "Standard: the AI model is too new for this app", .body, theme.dim, .left);
            return;
        };
        const name = models.about(i).name;
        if (!denoiser.suits(&d.source)) return u.label(col.row(20), "Standard, as this isn’t a RAW file", .body, theme.dim, .left);
        const state = c.fc_model_state(@intCast(i));
        if (state.loading) {
            u.label(col.row(20), std.fmt.bufPrint(&buf, "Downloading {s}… {d:.0}%", .{ name, 100 * state.share }) catch "", .body, theme.dim, .left);
        } else if (!models.ready[i]) {
            u.label(col.row(20), std.fmt.bufPrint(&buf, "Standard: {s} is missing", .{name}) catch "", .body, theme.dim, .left);
            if (u.button(col.row(24), std.fmt.bufPrint(&buf, "Download {s}", .{name}) catch "", .{})) c.fc_model_download(@intCast(i));
        } else {
            const failed = if (d.noise) |*f| f.stand_in != null and a.denoising == null else false;
            u.label(col.row(20), std.fmt.bufPrint(&buf, "{s}{s}", .{ if (failed) "Standard, as this failed: " else "Model: ", name }) catch "", .body, theme.dim, .left);
        }
        if (i == models.newest(.noise)) return;
        if (u.button(col.row(24), std.fmt.bufPrint(&buf, "Change to {s}", .{models.about(models.newest(.noise)).name}) catch "", .{})) a.useNewestModel(d);
    }

    fn defectsSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        _ = u.slider(col.row(24), "Mottle", &d.edit.mottle.amount, .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0 });
    }

    fn healSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const on = a.tool == .heal;
        const count = d.edit.heal.len;
        const b = Column.cells(col.row(24), 2);
        if (u.button(b[0], if (on) "Done" else "Heal", .{ .on = on })) a.command(c.FC_CMD_HEAL);
        if (u.button(b[1], "Show repairs", .{ .on = on and a.heal_outlines, .enabled = on })) a.heal_outlines = !a.heal_outlines;
        col.y += 4;
        const mode = modes.of(d.edit.medium);
        var names: [5][]const u8 = undefined;
        var kinds: [4]heal.Spot.Kind = undefined;
        var many: usize = 0;
        var chosen: usize = 0;
        for ([_][]const u8{ "Dust", "Drying marks", "Spills", "Patches" }, [_]heal.Spot.Kind{ .film, .drying, .spill, .patch }) |name, kind| {
            if (!mode.repairs.get(kind)) continue;
            if (a.healing == kind or a.healing.isSpill() and kind.isSpill() or a.healing.isPatch() and kind.isPatch()) chosen = many;
            names[many] = name;
            kinds[many] = kind;
            many += 1;
        }
        const tools = if (d.edit.medium == .color_digital) many + 1 else many;
        if (tools > many) names[many] = "AI";
        const ai = a.healsWithAi();
        if (u.segmented(col.row(26), names[0..tools], if (ai) many else chosen)) |i| {
            if (i == many) a.setHealAi() else a.setHealing(kinds[i]);
            if (!on) a.command(c.FC_CMD_HEAL);
        }
        if (a.healing.isSpill()) {
            col.y += 4;
            if (u.segmented(col.row(26), &.{ "Whole", "Edge" }, if (a.healing == .spill) 0 else 1)) |i| {
                a.setHealing(if (i == 0) .spill else .edge);
                if (!on) a.command(c.FC_CMD_HEAL);
            }
        }
        if (a.healing.isPatch()) {
            col.y += 4;
            if (u.segmented(col.row(26), &.{ "Round", "Rectangle" }, if (a.healing == .patch) 0 else 1)) |i| {
                a.setHealing(if (i == 0) .patch else .rectangle);
                if (!on) a.command(c.FC_CMD_HEAL);
            }
        }
        var buf: [64]u8 = undefined;
        // The outline of a patch is drawn, not painted.
        if (!a.healing.isPatch()) _ = u.slider(col.row(24), "Size", a.healSize(), .{ .min = heal_min, .max = heal_max, .default = switch (a.healing) {
            .drying => drying_usual,
            .spill => spill_usual,
            .edge => edge_usual,
            else => if (ai) ai_usual else heal_usual,
        }, .text = std.fmt.bufPrint(&buf, "{d:.0} px", .{2 * a.healRadius()}) catch "" });
        const picked = on and a.selectedHeal() != null;
        const e = Column.cells(col.row(24), 3);
        if (u.button(e[0], if (mode.film) "Other film" else "Other place", .{ .enabled = on and a.selectedCopy() != null })) a.healAgain();
        if (u.button(e[1], "Remove", .{ .enabled = picked })) a.removeHeal();
        if (u.button(e[2], "Remove all", .{ .enabled = count > 0 })) {
            d.edit.heal = heal.none;
            a.selectHeal(null);
        }
        col.y += 4;
        const found = a.countDust();
        const searching = on and a.finding != null;
        const finding = on and a.foundDust() != null;
        if (a.canFind()) a.findingRows(col, finding, found);
        const text = if (searching) std.fmt.bufPrint(&buf, "Looking for {s}… {d:.0}%", .{ switch (a.healing) {
            .drying => "drying marks",
            .spill, .edge => "spills",
            else => "dust",
        }, 100 * a.finding.?.progress.share() }) catch "" else if (finding) (if (found == 0) "Nothing found" else "Click a red outline to leave it alone") else if (count == 0) switch (a.healing) {
            .film => if (ai) "Paint over all of what should go" else "Click specks, paint along hairs and scratches",
            .drying => "Click spots, paint along lines",
            .spill => "Paint over spills, with some film around them",
            .edge => "Paint along the edge",
            .patch => "Drag from the middle to the edge",
            .rectangle => "Drag along one side, then click the opposite one",
        } else std.fmt.bufPrint(&buf, "{d} {s}", .{ count, if (count == 1) "repair" else "repairs" }) catch "";
        u.label(col.row(20), text, .body, theme.dim, .left);
        if (inColor(d)) a.healModels(col, d);
    }

    fn findingRows(a: *App, col: *Column, finding: bool, found: usize) void {
        const u = &a.ui;
        const f = Column.cells(col.row(24), 2);
        if (u.button(f[0], if (a.finding != null) "Stop" else if (finding) "Forget" else "Find", .{ .on = finding or a.finding != null })) a.toggleDust();
        u.explain(f[1], "Repair");
        var buf: [32]u8 = undefined;
        var sense_buf: [16]u8 = undefined;
        const repair_text = if (finding) std.fmt.bufPrint(&buf, "Repair {d}", .{found}) catch "" else "Repair";
        if (u.button(f[1], repair_text, .{ .enabled = finding and found > 0 })) a.repairDust();
        _ = u.slider(col.row(24), "Sensitivity", a.healSense(), .{ .min = 0, .max = 100, .default = dust_usual, .text = std.fmt.bufPrint(&sense_buf, "{d:.0}", .{a.healSense().*}) catch "" });
        col.y += 4;
    }

    // ---- masks -----------------------------------------------------------------

    /// The selected mask's place in the list.
    fn selectedMask(a: *const App) ?usize {
        const i = a.mask orelse return null;
        const d = a.doc orelse return null;
        return if (i < d.edit.masks.len) i else null;
    }

    /// Keep the same mask selected if undoing moved it.
    fn followMask(a: *App, old: *const masks.List, new: *const masks.List) void {
        const i = a.mask orelse return;
        for (bypass.origins(old, new), 0..) |from, k| if (from == i) {
            a.mask = k;
            return;
        };
    }

    /// Move a mask in the list, see `masks.List.move`.
    fn moveMask(a: *App, from: usize, gap: usize) void {
        const list = &a.doc.?.edit.masks;
        // Those without a name are numbered by their place. Moved, they keep
        // the number they had, or it would seem as if nothing happened.
        var buf: [80]u8 = undefined;
        var names: [masks.max]masks.Name = undefined;
        for (0..list.len) |i| names[i] = .of(maskName(list, i, &buf));
        const origin = list.move(from, gap);
        for (0..list.len) |i| {
            const was = &names[origin[i]];
            if (!std.mem.eql(u8, was.slice(), maskName(list, i, &buf))) list.items[i].name = was.*;
        }
        if (a.mask) |m| a.mask = std.mem.findScalar(usize, &origin, m);
    }

    /// Show where the held mask would go, and put it there on release. The list
    /// takes up `area`.
    fn dragMaskRow(a: *App, area: Rect) void {
        const u = &a.ui;
        const held = if (a.held_mask) |*h| h else return;
        const len = a.doc.?.edit.masks.len;
        if (held.i >= len or !u.down and !u.in.released) {
            a.held_mask = null;
            return;
        }
        if (@abs(u.mouse.y - held.from) > 4 and len > 1) held.moving = true;
        const row = area.height() / @as(f32, @floatFromInt(len));
        const gap: usize = @intFromFloat(std.math.clamp(@round((u.mouse.y - area.y0) / row), 0, @as(f32, @floatFromInt(len))));
        if (u.in.released) {
            const was = held.*;
            a.held_mask = null;
            if (was.moving) a.moveMask(was.i, gap) else if (was.open) a.setTool(.view);
            return;
        }
        if (!held.moving) return;
        u.cursor = c.FC_CURSOR_GRAB;
        const tag = rect(area.x0, std.math.clamp(u.mouse.y - row / 2, area.y0, area.y1 - row), area.width(), row);
        u.box(tag, theme.control_hot, 4);
        var buf: [80]u8 = undefined;
        var short: [96]u8 = undefined;
        u.label(.{ .x0 = tag.x0 + 8, .y0 = tag.y0, .x1 = tag.x1, .y1 = tag.y1 }, u.shortened(&short, .body, maskName(&a.doc.?.edit.masks, held.i, &buf), tag.width() - 16), .body, theme.text, .left);
        u.box(rect(area.x0, area.y0 + row * @as(f32, @floatFromInt(gap)) - 1.5, area.width(), 3), theme.accent, 1.5);
    }

    /// Whether one of the tools for a single mask is in use.
    fn onMask(a: *const App) bool {
        return a.tool == .mask or a.tool == .pick_tone or a.tool == .pick_color;
    }

    /// The mask to show in red. That is also how one that does nothing yet can
    /// be seen at all.
    fn redMask(a: *const App, look: *const Edit) ?usize {
        if (a.page != .edit or a.compare) return null;
        if (a.look_red or a.tool == .people or a.milliseconds() < a.look_red_until) if (a.doc) |d| if (!a.panels.collapsed.contains(.smart)) {
            // They come after the user's own, without those that do nothing or are hidden.
            var at = d.edit.masks.len;
            if (!a.bypassed and !a.hidden.contains(.smart)) for (d.edit.smart.slice()) |*s| {
                if (a.hidden_looks.contains(s.look()) or s.mask(inColor(d)) == null) continue;
                if (a.look == s.look()) return at;
                at += 1;
            };
        };
        const i = a.mask orelse return null;
        // What finishes the picture in color isn't in `look`.
        const d = a.doc orelse return null;
        const list = if (inColor(d)) &d.edit.masks else &look.masks;
        if (i >= list.len) return null;
        if (a.hidden_masks.isSet(i)) return null;
        const idle = (a.onMask()) and list.items[i].grade.isNeutral();
        return if (a.mask_red or idle) i else null;
    }

    /// Its strokes are about to be freed.
    fn forgetMasks(a: *App) void {
        a.painting = false;
        a.mask = null;
        a.renaming = null;
        a.selectHeal(null);
        a.forgetDust();
        a.stopFog();
        a.heal_drag = .none;
        a.placing = null;
        a.mask_handle = .none;
        a.raster.deinit();
        a.hues_of = null;
        a.color_from = null;
        a.layers.deinit();
        a.color_layers.deinit();
        a.color_layers_of = null;
        a.forgetCalm();
    }

    fn newMask(a: *App, kind: MaskKind) void {
        const d = a.doc orelse return;
        if (d.edit.masks.len == masks.most) return a.notify("{d} masks is the most a picture can have", .{masks.most});
        const again = a.tool == .mask and a.placing == kind;
        a.setTool(if (again) .view else .mask);
        if (again or a.tool != .mask) return;
        a.mask = null;
        a.placing = kind;
        a.reveal(.masks);
    }

    /// A mask for the whole picture, but only for some of its tones.
    fn newTones(a: *App) void {
        const d = a.doc orelse return;
        const i = d.edit.masks.append(.{ .invert = true, .tones = .{ .on = true, .from = 0.7 } }) orelse return;
        a.setTool(.pick_tone);
        a.mask = i;
        a.reveal(.masks);
    }

    /// The same for some of its colors.
    fn newColors(a: *App) void {
        const d = a.doc orelse return;
        const i = d.edit.masks.append(.{ .invert = true, .colors = .{ .on = true, .hue = 250, .width = 60, .from = 0.25 } }) orelse return;
        a.setTool(.pick_color);
        a.mask = i;
        a.reveal(.masks);
    }

    fn reveal(a: *App, s: Section) void {
        a.panels.collapsed.remove(s);
        a.reveal_section = s;
    }

    /// Look for fog and bands at the edges of the film, and make masks that
    /// correct them. They replace those made before.
    fn findFog(a: *App) void {
        const d = a.doc orelse return;
        const t = d.edit.tone;
        if (!t.invert) return a.notify("Fog and bands can only be found in negatives", .{});
        d.renderSource();
        a.stopFog();
        a.fogBehind(d) catch a.notify("The search could not start", .{});
    }

    fn fogOf(d: *const Document) FogSearch.Of {
        return .{ .scan = d.edit.rendered(), .view = d.edit.view(), .base = d.edit.tone.base, .range = d.edit.tone.range };
    }

    fn sameFog(p: FogSearch.Of, q: FogSearch.Of) bool {
        var other = p;
        other.scan.heal = q.scan.heal;
        return std.meta.eql(other, q);
    }

    fn fogBehind(a: *App, d: *const Document) !void {
        const f = try a.gpa.create(FogSearch);
        errdefer a.gpa.destroy(f);
        var proxy = d.proxy;
        proxy.data = try a.gpa.dupe(f32, d.proxy.data);
        errdefer a.gpa.free(proxy.data);
        f.* = .{ .proxy = proxy, .of = fogOf(d) };
        if (a.gradual) f.thread = try std.Thread.spawn(.{}, FogSearch.run, .{ f, a.gpa }) else f.run(a.gpa);
        a.fogging = f;
        a.pollFog();
    }

    /// Has the noise found if the edit needs it, and stops if it no longer does.
    fn seekNoise(a: *App, d: *Document, dragging: bool) void {
        const needed = d.lacksNoise(&d.edit);
        const wanted = d.edit.grain();
        if (a.denoising) |j| if (!needed or !j.want.isAlike(wanted) and !dragging) a.stopNoise();
        if (!dragging) a.askForModel(d);
        if (!needed or dragging or a.denoising != null) return;
        const j = a.gpa.create(Denoising) catch return;
        j.* = .{ .source = &d.source, .want = wanted };
        if (a.gradual) j.thread = std.Thread.spawn(.{}, Denoising.run, .{ j, a.gpa }) catch null;
        if (j.thread == null) j.run(a.gpa);
        a.denoising = j;
        if (j.thread == null) a.pollNoise();
    }

    /// Waits for it to end, which it soon does once stopped.
    fn stopNoise(a: *App) void {
        const j = a.denoising orelse return;
        j.progress.stop();
        if (j.thread) |t| t.join();
        if (j.found) |found| {
            if (found) |f| f.deinit();
        } else |_| {}
        a.gpa.destroy(j);
        a.denoising = null;
    }

    fn pollNoise(a: *App) void {
        const j = a.denoising orelse return;
        if (!j.done.load(.acquire)) return;
        defer a.stopNoise();
        const d = a.doc orelse return;
        const found = j.found catch {
            d.setNoise(null); // or it would try again at once
            return a.notify("Not enough memory to reduce noise", .{});
        };
        j.found = null; // the document has it now
        d.setNoise(found);
        if (found == null) a.notify("The noise of this picture can’t be measured", .{});
    }

    /// Uses AI or not. A picture that had it before keeps its model.
    fn setNoiseAi(a: *App, d: *Document, on: bool) void {
        const s = &d.edit.noise;
        if (on and !denoiser.suits(&d.source)) return a.notify("AI noise reduction needs a RAW file", .{});
        if (on and s.model.len == 0) return a.useNewestModel(d);
        s.ai = on;
    }

    fn useNewestModel(a: *App, d: *Document) void {
        if (!models.ready[models.newest(.noise)]) {
            a.notify("AI noise reduction needs its model, from AI Models in Settings", .{});
            return c.fc_show_settings_page("AI Models");
        }
        d.edit.noise.ai = true;
        d.edit.noise.model = models.nameOf(models.newest(.noise));
    }

    /// Offers to download the models a picture was edited with, once for each.
    fn askForModel(a: *App, d: *const Document) void {
        const want = d.edit.grain();
        if (want.ai and denoiser.suits(&d.source)) {
            if (denoiser.known(want.model.slice())) |i| a.offerModel(i, "standard noise reduction");
        }
        if (inColor(d)) for (d.edit.rendered().heal) |*s| if (s.isAi()) {
            if (models.known(.heal, s.model.slice())) |i| a.offerModel(i, "copies from nearby in place of its repairs");
        };
    }

    fn offerModel(a: *App, i: usize, instead: []const u8) void {
        if (models.ready[i] or a.asked_models.isSet(i) or !c.fc_can_ask() or c.fc_model_state(@intCast(i)).loading) return;
        a.asked_models.set(i);
        const about = models.about(i);
        var title: [128]u8 = undefined;
        var text: [512]u8 = undefined;
        c.fc_choose(
            (std.fmt.bufPrintSentinel(&title, "Download the AI model {s}?", .{about.name}, 0) catch return).ptr,
            (std.fmt.bufPrintSentinel(&text, "This picture was edited with it, and it isn’t on this Mac. It is {d:.0} MB, from {s}. Until it is here, the picture is shown and exported with {s}. The edit itself stays as it is.", .{ @as(f64, @floatFromInt(about.size)) / 1e6, about.host, instead }, 0) catch return).ptr,
            c.FC_CMD_MODEL,
            "Download",
            about.id,
            "Use Standard for Now",
            "",
        );
    }

    /// A model was downloaded or removed.
    pub fn modelChanged(a: *App) void {
        const was = models.ready;
        models.look(a.io);
        inpaint.rest();
        for (smart.Target.all) |target| if (a.seen_parts.get(target)) |now| switch (now) {
            .failed => a.seen_parts.set(target, null),
            .found => |f| if (finder.isOutdated(target, f.place.where.model.slice())) a.seen_parts.set(target, null),
            else => {},
        };
        const d = a.doc orelse return;
        for (models.ready, was, 0..) |now, before, i| if (now != before) switch (models.about(i).use) {
            c.FC_MODEL_HEAL => d.retryHeal(),
            c.FC_MODEL_NOISE => if (now) d.retryNoise(),
            else => {},
        };
    }

    /// Turns it on or off. The first time it chooses how much by itself.
    fn toggleNoise(a: *App, d: *Document) void {
        const s = &d.edit.noise;
        if (s.enabled) {
            s.enabled = false;
        } else if (std.meta.eql(s.*, noise.Settings{})) {
            a.autoNoise(d);
        } else s.enabled = true;
    }

    fn autoNoise(a: *App, d: *Document) void {
        const s = &d.edit.noise;
        s.enabled = true;
        s.* = (d.measureNoise(&d.edit) catch return a.notify("Not enough memory to measure noise", .{})) orelse return a.notify("The noise of this picture can’t be measured", .{});
    }

    /// Finds what the looks lack, one after the other, unless that was done. What is needed of
    /// the picture is copied, so it can be worked on meanwhile.
    fn seekParts(a: *App, d: *Document) void {
        for (smart.Target.all) |target| {
            if (!d.edit.smart.lacks(target)) continue;
            if (a.seen_parts.get(target)) |now| switch (now) {
                .found => |f| {
                    d.setFound(target, f.place);
                    // How much light a face has room for changes with the picture.
                    if (target == .faces) a.seen_parts.set(target, null);
                    a.flashLook();
                    c.fc_request_redraw();
                },
                else => {},
            } else a.seekPart(d, target);
        }
    }

    fn seekPart(a: *App, d: *Document, target: smart.Target) void {
        if (a.look_search != null) return;
        if (finder.model(target)) |m| if (!models.ready[m]) return;
        // It has to be drawn, and will be soon.
        if (a.mend != null or a.remade != null or !d.drawn or a.gradual and a.ui.down) return;
        if (inColor(d) and d.finished() == null) return;
        const ask = finder.askOf(a.gpa, d, target.isFeature()) catch {
            a.seen_parts.set(target, .failed);
            return a.notify("Not enough memory to look for it", .{});
        };
        const s = a.gpa.create(LookSearch) catch return ask.deinit(a.gpa);
        s.* = .{ .target = target, .ask = ask };
        if (a.gradual) s.thread = std.Thread.spawn(.{}, LookSearch.run, .{ s, a.gpa }) catch null;
        if (s.thread == null) s.run(a.gpa);
        a.look_search = s;
        if (s.thread == null) a.pollParts();
    }

    fn stopSearch(a: *App) void {
        const s = a.look_search orelse return;
        if (s.thread) |t| t.join();
        s.ask.deinit(a.gpa);
        a.gpa.destroy(s);
        a.look_search = null;
    }

    fn forgetParts(a: *App) void {
        a.stopSearch();
        a.seen_parts = .initFill(null);
    }

    /// Looks again for what wasn't there.
    fn forgetMisses(a: *App) void {
        a.stopSearch();
        for (&a.seen_parts.values) |*v| if (v.*) |now| if (now != .found) {
            v.* = null;
        };
    }

    fn pollParts(a: *App) void {
        const s = a.look_search orelse return;
        if (!s.done.load(.acquire)) return;
        a.seen_parts.set(s.target, s.answer);
        a.stopSearch();
        // Somebody waits for it, and maybe for something else.
        a.seekParts(a.doc orelse return);
        c.fc_request_redraw();
    }

    /// Adds a look to the list, or selects it if it is there.
    fn addLook(a: *App, d: *Document, look: smart.Look) void {
        if (!suits(d, .smart)) return;
        const s = &d.edit.smart;
        const target = look.target();
        const known = s.place(target);
        // The first one for it.
        a.flash_look = a.gradual and known == null;
        s.add(look.fresh());
        if (known) |where| s.tell(target, where);
        a.look = look;
        a.hidden_looks.remove(look);
        a.reveal(.smart);
        a.seekParts(d);
    }

    fn removeLook(a: *App, d: *Document, look: smart.Look) void {
        const s = &d.edit.smart;
        const i = s.find(look) orelse return;
        const target = look.target();
        // The next look doesn't have to search for it, unless it would be found better now.
        if (target != .faces and a.seen_parts.get(target) == null) if (s.place(target)) |where| if (!finder.isOutdated(target, where.where.model.slice())) {
            a.seen_parts.set(target, .{ .found = .{ .place = where, .share = shareOf(where.where) } });
        };
        s.remove(look);
        a.hidden_looks.remove(look);
        a.look = if (s.len == 0) null else s.items[@min(i, s.len - 1)].look();
    }

    /// The look to choose people for, if there are several.
    fn crowdedLook(a: *const App) ?*smart.Item {
        const d = a.doc orelse return null;
        const s = &d.edit.smart;
        const i = s.find(a.look orelse return null) orelse return null;
        return if (s.items[i].who() == null) null else &s.items[i];
    }

    fn chooseAll(a: *App, item: *smart.Item, on: bool) void {
        var those = item.who().?.*;
        for (those.people[0..those.len]) |*p| p.off = !on;
        item.choose(a.gpa, those) catch a.notify("Not enough memory to choose them", .{});
    }

    /// Turns the selected look on or off for whom is clicked.
    fn peoplePane(a: *App, v: Rect, who: ui_mod.Id) void {
        const u = &a.ui;
        const item = a.crowdedLook() orelse return a.setTool(.view);
        const those = item.who().?;
        const on = a.personAt(item, u.mouse);
        if (u.hot(v, who)) u.cursor = if (on != null) c.FC_CURSOR_HAND else c.FC_CURSOR_ARROW;
        if (u.grab(v, who)) if (on) |i| {
            var new = those.*;
            new.people[i].off = !new.people[i].off;
            item.choose(a.gpa, new) catch a.notify("Not enough memory to choose them", .{});
        };
        for (item.who().?.slice(), 0..) |p, i| {
            const at = a.sourceToScreen(.{ .x = p.x, .y = p.y });
            const r: f32 = if (on == i) 9 else 7;
            u.box(rect(at.x - r - 1.5, at.y - r - 1.5, 2 * r + 3, 2 * r + 3), .{ 0, 0, 0, 0.6 }, r + 1.5);
            u.box(rect(at.x - r, at.y - r, 2 * r, 2 * r), grey(0.97), r);
            u.box(rect(at.x - r + 2, at.y - r + 2, 2 * r - 4, 2 * r - 4), if (p.off) grey(0.15) else theme.accent, r - 2);
        }
    }

    /// By their dot first, as somebody may be nearly hidden.
    fn personAt(a: *const App, item: *const smart.Item, mouse: Vec) ?usize {
        const those = item.who().?;
        var best: ?usize = null;
        var nearest: f32 = 14;
        for (those.slice(), 0..) |p, i| {
            const away = masks.length(masks.sub(a.sourceToScreen(.{ .x = p.x, .y = p.y }), mouse));
            if (away < nearest) {
                nearest = away;
                best = i;
            }
        }
        return best orelse those.at(item.found(), a.sourceAt(mouse));
    }

    /// Shows in red for a moment what was found, so that it is clear at once whether it is in
    /// the right place.
    fn flashLook(a: *App) void {
        if (!a.flash_look) return;
        a.flash_look = false;
        a.look_red_until = a.milliseconds() + 900;
        c.fc_request_redraw_in(0.95);
    }

    fn lookToMask(a: *App, d: *Document, i: usize) void {
        const m = d.edit.smart.items[i].mask(inColor(d)) orelse return;
        const at = d.edit.masks.append(m) orelse return a.notify("{d} masks is the most a picture can have", .{masks.most});
        a.removeLook(d, d.edit.smart.items[i].look());
        a.selectMask(at);
        a.reveal(.masks);
    }

    fn showLookMenu(d: *const Document, at: Rect) void {
        var items: [smart.Look.all.len]c.FcMenuItem = undefined;
        var n: usize = 0;
        for (smart.Look.all) |look| {
            if (!look.suits(inColor(d))) continue;
            items[n] = .{ .title = look.name().ptr, .group = look.part().title().ptr, .value = @tagName(look).ptr, .command = c.FC_CMD_SMART_LOOK, .checked = d.edit.smart.find(look) != null };
            n += 1;
        }
        c.fc_popup_menu(&items, n, at.x0, at.y1 + 4);
    }

    fn smartSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const s = &d.edit.smart;
        const top = col.row(24);
        if (u.button(top, "+ Add look ▾", .{})) showLookMenu(d, top);
        if (s.len == 0) return u.label(col.row(20), "Ready-made looks for the sky and for people", .body, theme.dim, .left);
        col.y += 6;
        if (a.look == null or s.find(a.look.?) == null) a.look = s.items[0].look();
        var remove = false;
        for (s.slice()) |*item| {
            const look = item.look();
            const row = col.row(24);
            const chosen = a.look == look;
            const who = ui_mod.id("look") +% @backingInt(look);
            u.explain(row, "Look");
            if (chosen) {
                const close = rect(row.x1 - 48, row.y0, 24, 24);
                u.explain(close, "Remove look");
                u.note(.{ .kind = .button, .name = "Remove look", .at = close });
                if (u.grab(close, ui_mod.id("remove look"))) remove = true;
            }
            const eye = rect(row.x1 - 24, row.y0, 24, 24);
            if (!u.hovering(eye) and u.grab(row, who)) a.look = look;
            const over = u.hot(row, who);
            const behind = if (chosen) theme.control_hot else if (over) theme.control else theme.panel;
            if (chosen or over) u.box(row, behind, 4);
            a.eyeButton(eye, .{ .look = look }, behind);
            const name = look.title();
            u.note(.{ .kind = .row, .name = name, .at = rect(row.x0, row.y0, row.width() - 48, row.height()), .on = chosen });
            const does = look.suits(inColor(d)) and !a.hidden_looks.contains(look);
            u.label(.{ .x0 = row.x0 + 8, .y0 = row.y0, .x1 = row.x1, .y1 = row.y1 }, name, .body, if (!does) theme.faint else if (chosen) theme.text else theme.dim, .left);
            if (chosen) u.label(rect(row.x1 - 48, row.y0, 24, 24), "×", .strong, theme.dim, .center);
        }
        if (remove) return a.removeLook(d, a.look.?);
        col.y += 6;
        const i = s.find(a.look.?) orelse return;
        const item = &s.items[i];
        const target = item.look().target();
        if (!item.isFound()) return a.partState(col, target);
        if (!item.look().suits(inColor(d))) u.label(col.row(20), "Only for color, so without effect here", .body, theme.dim, .left);
        _ = u.slider(col.row(24), "Amount", item.amount(), .{ .min = 0, .max = 1, .default = smart.usual_amount, .scale = 100, .decimals = 0, .unit = "%" });
        switch (item.*) {
            .darker_background => |*b| if (inColor(d)) {
                _ = u.slider(col.row(24), "Fade color", &b.fade, .{ .min = 0, .max = 1, .default = @TypeOf(b.*).usual_fade, .scale = 100, .decimals = 0, .unit = "%" });
            },
            else => {},
        }
        col.y += 2;
        if (item.who() != null) {
            const choosing = a.tool == .people;
            const row = col.row(24);
            const choices = Column.cells(row, 3);
            if (u.button(if (choosing) choices[0] else row, if (choosing) "Done" else if (target == .people) "Choose people" else "Choose faces", .{ .on = choosing })) a.setTool(if (choosing) .view else .people);
            if (choosing) {
                if (u.button(choices[1], "Everyone", .{})) a.chooseAll(item, true);
                if (u.button(choices[2], "No one", .{})) a.chooseAll(item, false);
            }
            col.y += 6;
        }
        const more = Column.cells(col.row(24), 2);
        if (u.button(more[0], "Show mask", .{ .on = a.look_red })) a.look_red = !a.look_red;
        if (u.button(more[1], "Turn into mask", .{ .enabled = item.mask(inColor(d)) != null })) return a.lookToMask(d, i);
        var buf: [128]u8 = undefined;
        const where = item.found();
        const id = where.model.slice();
        const last = col.row(20);
        const what = switch (target) {
            .sky => "Sky",
            .people => "People",
            // Those of them in which it was found.
            else => "Faces",
        };
        u.label(last, (if (item.who()) |w|
            std.fmt.bufPrint(&buf, "{s}: {d} of {d}", .{ what, w.chosen(), w.len })
        else
            std.fmt.bufPrint(&buf, "{s}: {d:.0}% of the picture", .{ what, 100 * shareOf(where) })) catch "", .body, theme.dim, .left);
        var by: [64]u8 = undefined;
        if (id.len > 0) u.label(last, finder.nameOf(&by, id) orelse id, .body, theme.dim, .right);
    }

    /// Why the looks do nothing yet, and what to do about it.
    fn partState(a: *App, col: *Column, target: smart.Target) void {
        const u = &a.ui;
        var buf: [128]u8 = undefined;
        if (finder.model(target)) |model| if (!models.ready[model]) {
            const state = c.fc_model_state(@intCast(model));
            if (state.loading) {
                u.label(col.row(20), std.fmt.bufPrint(&buf, "Downloading the model: {d:.0}%", .{100 * state.share}) catch "", .body, theme.dim, .left);
                if (u.button(col.row(24), "Stop", .{})) c.fc_model_stop(@intCast(model));
                return;
            }
            u.label(col.row(20), if (state.problem[0] != 0) "The download failed" else std.fmt.bufPrint(&buf, "Finding {s} needs an AI model", .{target.name()}) catch "", .body, theme.dim, .left);
            const size = @as(f64, @floatFromInt(models.about(model).size)) / 1e6;
            if (u.button(col.row(24), std.fmt.bufPrint(&buf, "Download {s}, {d:.0} MB", .{ models.about(model).name, size }) catch "", .{})) c.fc_model_download(@intCast(model));
            return;
        };
        const what = target.name();
        const now = a.seen_parts.get(target) orelse return u.label(col.row(20), std.fmt.bufPrint(&buf, "Looking for {s}…", .{what}) catch "", .body, theme.dim, .left);
        u.label(col.row(20), switch (now) {
            .found => "",
            .none => std.fmt.bufPrint(&buf, "No {s} found, so without effect", .{if (target == .sky) "sky" else what}) catch "",
            .dark => "Too dark to find the sky",
            .failed => std.fmt.bufPrint(&buf, "The search for {s} failed", .{what}) catch "",
        }, .body, theme.dim, .left);
        if (u.button(col.row(24), "Look again", .{})) a.forgetMisses();
    }

    /// How much of its map a place covers. It is asked for the same one over and over.
    fn shareOf(where: Found) f32 {
        const known = struct {
            var text: []const u8 = "";
            var share: f32 = 0;
        };
        if (known.text.ptr != where.map.text.ptr) {
            var sum: f64 = 0;
            const data = where.map.values().data;
            for (data) |v| sum += @floatFromInt(v);
            known.share = @floatCast(sum / 65535 / @as(f64, @floatFromInt(@max(1, data.len))));
            known.text = where.map.text;
        }
        return known.share;
    }

    fn stopFog(a: *App) void {
        const f = a.fogging orelse return;
        f.progress.stop();
        if (f.thread) |t| t.join();
        if (f.faults) |list| a.gpa.free(list);
        f.proxy.deinit(a.gpa);
        a.gpa.destroy(f);
        a.fogging = null;
    }

    /// Takes what was found, once the mouse is let go: a stroke may be going on in one
    /// of the masks.
    fn pollFog(a: *App) void {
        const search = a.fogging orelse return;
        if (!search.done.load(.acquire) or a.gradual and a.ui.down) return;
        defer a.stopFog();
        const d = a.doc orelse return;
        if (!sameFog(fogOf(d), search.of)) return;
        const faults = search.faults orelse return a.notify("Not enough memory", .{});
        if (faults.len == 0) return a.notify("No fog or bands stand out at the edges", .{});
        var list = d.edit.masks;
        var i = list.len;
        while (i > 0) {
            i -= 1;
            // What a look was for isn’t fog.
            if (list.items[i].shape == .found and !list.items[i].shape.found.map.isPacked()) list.remove(i);
        }
        if (list.len + faults.len > masks.most) return a.notify("{d} masks is the most a picture can have", .{masks.most});
        for (faults) |f| _ = list.append(.{
            .name = .of(switch (f.kind) {
                .leak => "Light leak",
                .dense => "Dense edges",
                .thin => "Thin edges",
            }),
            .shape = .{ .found = f.where },
            .grade = if (f.kind == .leak) .{ .fog = f.amount } else .{ .exposure = -f.amount / tone.stop },
        });
        // Their places in the list may have changed.
        if (a.tool == .mask or !a.gradual) a.setTool(.view);
        a.mask = null;
        d.edit.masks = list;
        a.reveal(.masks);
        a.commit();
    }

    fn selectMask(a: *App, i: usize) void {
        a.setTool(.mask);
        a.mask = i;
        const m = &a.doc.?.edit.masks.items[i];
        // There is nothing to add to one that is everywhere.
        a.mask_mode = if (hasHandles(m.shape)) .shape else if (m.onlyLimits()) .erase else .paint;
    }

    /// What a mask is called: by the user, or by its kind and number.
    fn maskName(list: *const masks.List, i: usize, buf: *[80]u8) []const u8 {
        const m = &list.items[i];
        if (m.name.slice().len > 0) return m.name.slice();
        const kind = maskKind(m);
        var number: usize = 0;
        for (list.items[0 .. i + 1]) |*other| number += @intFromBool(std.mem.eql(u8, maskKind(other), kind));
        return std.fmt.bufPrint(buf, "{s} {d}", .{ kind, number }) catch "";
    }
    fn maskKind(m: *const masks.Mask) []const u8 {
        return switch (m.shape) {
            .linear => "Gradient",
            .radial => "Radial",
            .brush => if (m.colors.on and m.invert) "Colors" else if (m.tones.on and m.invert) "Tones" else "Brush",
            .found => "Found",
        };
    }

    /// The text field is done. Without a name, or with the usual one, a mask
    /// goes by its kind and number.
    pub fn finishText(a: *App, text: ?[]const u8, entered: bool) void {
        if (a.form) |*f| {
            f.typing = false;
            f.name = .of(text orelse return);
            const taken = a.presets.find(f.name.slice()) != null;
            f.unseen = taken and !f.taken;
            f.taken = taken;
            if (entered) a.answerForm(.yes);
            return;
        }
        if (a.typing_search) {
            a.typing_search = false;
            if (entered) a.browser.search(text orelse return);
            return;
        }
        const i = a.renaming orelse return;
        a.renaming = null;
        const d = a.doc orelse return;
        const list = &d.edit.masks;
        if (i >= list.len) return;
        const before = list.items[i].name;
        list.items[i].name = .{};
        var buf: [80]u8 = undefined;
        const name: masks.Name = .of(text orelse before.slice());
        if (!std.mem.eql(u8, name.slice(), maskName(list, i, &buf))) list.items[i].name = name;
        if (!a.ui.down) a.commit();
    }

    fn removeMask(a: *App) void {
        const i = a.selectedMask() orelse return;
        a.setTool(.view);
        a.doc.?.edit.masks.remove(i);
        a.mask = null;
    }

    fn resizeBrush(a: *App, by: f32) void {
        if (a.tool == .heal) {
            if (a.healing.isPatch()) return;
            const size = a.healSize();
            size.* = std.math.clamp(size.* + by, heal_min, heal_max);
            return;
        }
        a.brush.size = std.math.clamp(a.brush.size + by, 3, 11.5);
    }

    fn maskHint(a: *const App) []const u8 {
        const sizes = cap(.mask_smaller) ++ " " ++ cap(.mask_larger) ++ " size";
        const finish = cap(.mask_done) ++ " done";
        if (a.placing) |kind| return switch (kind) {
            .linear => "Drag from where the effect is full to where it ends · " ++ cap(.level) ++ " level",
            .radial => "Drag from the middle outwards · " ++ cap(.level) ++ " circle",
            .brush, .found => "Paint where the grade should apply · " ++ sizes,
        };
        if (a.selectedMask() == null) return if (a.doc.?.edit.masks.len == 0) "Add a mask in the panel on the right" else "Click a pin to select its mask";
        return switch (a.mask_mode) {
            .shape => "Drag the handles · " ++ cap(.red) ++ " show in red · " ++ finish,
            .paint => "Paint to add · " ++ sizes ++ " · " ++ cap(.erase) ++ " hold to erase · " ++ finish,
            .erase => "Paint to erase · " ++ sizes ++ " · " ++ cap(.erase) ++ " hold to add · " ++ finish,
        };
    }

    fn liveStroke(a: *const App) masks.Stroke {
        return .{ .erase = a.stroke_erases, .radius = a.brush.radius(), .feather = a.brush.feather, .opacity = a.brush.opacity, .points = .{ .xy = a.stroke.items }, .pressure = .{ .levels = a.stroke_levels.items } };
    }

    /// Give up the stroke being painted.
    fn stopPainting(a: *App) void {
        if (!a.painting) return;
        a.painting = false;
        const i = a.selectedMask() orelse return;
        const list = &a.doc.?.edit.masks;
        if (list.items[i].shape == .brush and list.items[i].strokes.len == 0) list.remove(i);
    }

    fn maskPane(a: *App, v: Rect, who: ui_mod.Id) void {
        const u = &a.ui;
        const d = a.doc.?;
        const list = &d.edit.masks;
        const brushing = a.placing == .brush or a.placing == null and a.mask_mode != .shape and a.selectedMask() != null;
        const over = u.hot(v, who);
        if (over) u.cursor = if (a.placing != null or brushing) c.FC_CURSOR_CROSSHAIR else if (a.handleAt(u.mouse) != .none or a.pinAt(u.mouse) != null) c.FC_CURSOR_HAND else c.FC_CURSOR_ARROW;

        if (u.grab(v, who)) {
            a.drag_mouse = u.mouse;
            a.mask_created = false;
            if (a.placing) |kind| {
                const at = a.sourceAt(u.mouse);
                a.mask = list.append(.{ .shape = switch (kind) {
                    .linear => .{ .linear = .{ .from = at, .to = at } },
                    .radial => .{ .radial = .{ .center = at, .axis = .{ .x = 1, .y = 0 } } },
                    .brush, .found => .{ .brush = .{} },
                } });
                a.placing = null;
                a.mask_mode = if (kind == .brush) .paint else .shape;
                a.mask_created = kind != .brush and a.mask != null;
            } else if (!brushing) {
                a.mask_handle = a.handleAt(u.mouse);
                if (a.mask_handle == .none) if (a.pinAt(u.mouse)) |i| {
                    a.selectMask(i);
                    a.reveal(.masks);
                };
            }
            if (a.selectedMask()) |i| a.mask_start = list.items[i];
            if (brushing) if (a.selectedMask()) |i| {
                a.painting = true;
                a.hidden_masks.unset(i); // or the stroke could not be seen
                // On an inverted mask, adding is done by erasing what it leaves out.
                const eraser = if (a.pen) |p| p.eraser else false;
                a.stroke_erases = (eraser or (a.mask_mode == .erase) != u.in.alt) != list.items[i].invert;
                a.stroke.clearRetainingCapacity();
                a.stroke_levels.clearRetainingCapacity();
                if (a.pen) |p| a.stroke_levels.append(a.gpa, p.level) catch {};
                a.paintTo(u.mouse);
            };
        } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0 or a.painting and a.pen != null and !u.in.released)) {
            if (a.painting) a.paintTo(u.mouse) //
            else if (a.mask_created or a.mask_handle != .none) a.dragMask() //
            else a.pan(u.in.delta);
        }
        if (u.active == who and u.in.released) {
            if (a.painting) {
                a.painting = false;
                if (a.selectedMask()) |i| d.addStroke(i, a.liveStroke()) catch a.notify("Not enough memory for the stroke", .{});
            }
            // A click rather than a drag makes nothing.
            if (a.mask_created and masks.length(masks.sub(u.mouse, a.drag_mouse)) < 6) if (a.selectedMask()) |i| {
                a.placing = std.meta.activeTag(list.items[i].shape);
                list.remove(i);
                a.mask = null;
            };
            a.mask_created = false;
            a.mask_handle = .none;
        }

        for (list.slice(), 0..) |*m, i| {
            const chosen = a.mask == i;
            if (chosen and hasHandles(m.shape)) a.drawShape(m) //
            else if (m.anchor()) |p| if (!a.painting) drawPin(u, a.sourceToScreen(p), chosen);
        }
        if (brushing and over) {
            const r = a.brush.radius() * a.zoom / a.scale;
            const core = r * (1 - a.brush.feather);
            circle(u, u.mouse, r, 0.9);
            if (core > 3) circle(u, u.mouse, core, 0.45);
        }
    }

    fn paintTo(a: *App, at: Vec) void {
        a.strokeTo(at, a.brush.radius() * 0.04);
    }

    /// Add a point to the stroke unless it is hardly any further on.
    fn strokeTo(a: *App, at: Vec, spacing: f32) void {
        const p = a.sourceAt(at);
        const limit = 1e6; // far outside, but safe to convert
        const q: [2]i32 = .{ @intFromFloat(@round(std.math.clamp(p.x, -limit, limit))), @intFromFloat(@round(std.math.clamp(p.y, -limit, limit))) };
        // With a pen there is a level for each point; the first is there already.
        const levels = &a.stroke_levels;
        const pressed = levels.getLastOrNull();
        const level = if (a.pen) |pen| pen.level else pressed orelse 0;
        if (a.stroke.getLastOrNull()) |last| {
            const harder = if (pressed) |before| level >= before +| 8 else false;
            if (!harder and masks.length(masks.sub(masks.vec(q), masks.vec(last))) < @max(2, spacing)) return;
            if (pressed != null) levels.append(a.gpa, level) catch return;
        }
        a.stroke.append(a.gpa, q) catch {
            if (levels.items.len > a.stroke.items.len) levels.shrinkRetainingCapacity(a.stroke.items.len);
        };
    }

    /// Follow the mouse with the part of the shape that is held.
    fn dragMask(a: *App) void {
        const u = &a.ui;
        const m = &a.doc.?.edit.masks.items[a.selectedMask() orelse return];
        var mouse = u.mouse;
        const moved = masks.sub(mouse, a.drag_mouse);
        if (a.mask_created and u.in.shift and m.shape == .linear) {
            if (@abs(moved.x) > @abs(moved.y)) mouse.y = a.drag_mouse.y else mouse.x = a.drag_mouse.x;
        }
        const at = a.sourceAt(mouse);
        const from = a.sourceAt(a.drag_mouse);
        const by = masks.sub(at, from);
        m.shape = switch (a.mask_start.shape) {
            .linear => |s| .{ .linear = if (a.mask_created) .{ .from = from, .to = at } else switch (a.mask_handle) {
                .from => .{ .from = add(s.from, by), .to = s.to },
                .to => .{ .from = s.from, .to = add(s.to, by) },
                else => .{ .from = add(s.from, by), .to = add(s.to, by) },
            } },
            .radial => |s| blk: {
                var r = s;
                if (a.mask_created) {
                    const k = a.scale / a.zoom;
                    const round = masks.length(moved);
                    const w = @max(4, if (u.in.shift) round else @abs(moved.x));
                    const h = @max(4, if (u.in.shift) round else @abs(moved.y));
                    // Lined up with the picture on the screen, however the scan lies.
                    const end = a.sourceAt(.{ .x = a.drag_mouse.x + w, .y = a.drag_mouse.y });
                    r.axis = masks.sub(end, from);
                    r.other = h * k;
                    break :blk .{ .radial = r };
                }
                const size = masks.length(s.axis);
                const out = masks.sub(at, s.center);
                switch (a.mask_handle) {
                    .axis => {
                        const n = @max(8, @abs(masks.dot(out, s.axis)) / size);
                        r.axis = scaled(s.axis, n / size);
                        if (u.in.shift) r.other = s.other * n / size;
                    },
                    .second => {
                        const n = @max(8, @abs(masks.dot(out, s.second())) / s.other);
                        r.other = n;
                        if (u.in.shift) r.axis = scaled(s.axis, n / s.other);
                    },
                    .turn => r.axis = scaled(out, size / @max(1, masks.length(out))),
                    else => r.center = add(s.center, by),
                }
                break :blk .{ .radial = r };
            },
            .brush, .found => return,
        };
    }

    fn sourceToScreen(a: *const App, p: Vec) Vec {
        return a.toScreen(a.shown(a.doc.?).view().toFrame(p));
    }

    const Grip = struct { handle: MaskHandle, at: Vec };

    /// Where the selected shape can be held, in the order they are tried.
    fn grips(a: *const App, buf: *[6]Grip) []const Grip {
        const i = a.selectedMask() orelse return buf[0..0];
        switch (a.doc.?.edit.masks.items[i].shape) {
            .linear => |s| {
                const from = a.sourceToScreen(s.from);
                const to = a.sourceToScreen(s.to);
                buf[0] = .{ .handle = .from, .at = from };
                buf[1] = .{ .handle = .to, .at = to };
                buf[2] = .{ .handle = .whole, .at = .lerp(from, to, 0.5) };
                return buf[0..3];
            },
            .radial => |s| {
                const b = s.second();
                const end = a.sourceToScreen(add(s.center, s.axis));
                const middle = a.sourceToScreen(s.center);
                const out = masks.sub(end, middle);
                buf[0] = .{ .handle = .axis, .at = end };
                buf[1] = .{ .handle = .axis, .at = a.sourceToScreen(masks.sub(s.center, s.axis)) };
                buf[2] = .{ .handle = .second, .at = a.sourceToScreen(add(s.center, b)) };
                buf[3] = .{ .handle = .second, .at = a.sourceToScreen(masks.sub(s.center, b)) };
                buf[4] = .{ .handle = .turn, .at = add(end, scaled(out, 24 / @max(1, masks.length(out)))) };
                buf[5] = .{ .handle = .whole, .at = middle };
                return buf[0..6];
            },
            .brush, .found => return buf[0..0],
        }
    }

    fn handleAt(a: *const App, p: Vec) MaskHandle {
        if (a.mask_mode != .shape or a.placing != null) return .none;
        var buf: [6]Grip = undefined;
        for (a.grips(&buf)) |g| if (masks.length(masks.sub(p, g.at)) < 11) return g.handle;
        return .none;
    }

    fn pinAt(a: *const App, p: Vec) ?usize {
        for (a.doc.?.edit.masks.slice(), 0..) |*m, i| {
            if (a.mask == i) continue;
            if (masks.length(masks.sub(p, a.sourceToScreen(m.anchor() orelse continue))) < 11) return i;
        }
        return null;
    }

    fn drawShape(a: *App, m: *const masks.Mask) void {
        const u = &a.ui;
        switch (m.shape) {
            .linear => |s| {
                const from = a.sourceToScreen(s.from);
                const to = a.sourceToScreen(s.to);
                const along = masks.sub(to, from);
                const far = a.size.x + a.size.y;
                const side = scaled(.{ .x = -along.y, .y = along.x }, far / @max(1, masks.length(along)));
                for ([_]Vec{ from, .lerp(from, to, 0.5), to }, [_]f32{ 0.9, 0.35, 0.6 }) |p, strength| outline(u, masks.sub(p, side), add(p, side), strength, pale);
            },
            .radial => |s| {
                const b = s.second();
                for ([_]f32{ 1, 1 - s.feather }, [_]f32{ 0.9, 0.35 }) |size, strength| {
                    if (size < 0.02) continue;
                    const steps = 72;
                    var last: Vec = undefined;
                    for (0..steps + 1) |i| {
                        const t = @as(f32, @floatFromInt(i)) / steps * std.math.tau;
                        const p = a.sourceToScreen(add(s.center, add(scaled(s.axis, size * @cos(t)), scaled(b, size * @sin(t)))));
                        if (i > 0) outline(u, last, p, strength, pale);
                        last = p;
                    }
                }
            },
            .brush, .found => {},
        }
        if (a.mask_mode != .shape) return;
        var buf: [6]Grip = undefined;
        for (a.grips(&buf)) |g| if (g.handle == .whole) drawPin(u, g.at, true) else {
            const r: f32 = if (g.handle == .turn) 4 else 5;
            u.box(rect(g.at.x - r - 1, g.at.y - r - 1, 2 * r + 2, 2 * r + 2), grey(0.05), r + 1);
            u.box(rect(g.at.x - r, g.at.y - r, 2 * r, 2 * r), if (g.handle == .turn) theme.accent else grey(0.97), r);
        };
    }

    fn brushSliders(a: *App, col: *Column) void {
        const u = &a.ui;
        const usual: Brush = .{};
        var buf: [32]u8 = undefined;
        _ = u.slider(col.row(24), "Brush size", &a.brush.size, .{ .min = 3, .max = 11.5, .default = usual.size, .text = std.fmt.bufPrint(&buf, "{d:.0} px", .{2 * a.brush.radius()}) catch "" });
        _ = u.slider(col.row(24), "Soft edge", &a.brush.feather, .{ .min = 0, .max = 1, .default = usual.feather, .scale = 100, .decimals = 0, .unit = "%" });
        _ = u.slider(col.row(24), "Opacity", &a.brush.opacity, .{ .min = 0.05, .max = 1, .default = usual.opacity, .scale = 100, .decimals = 0, .unit = "%" });
    }

    fn masksSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const list = &d.edit.masks;
        const room = list.len < masks.most;
        const new = Column.cells(col.row(24), 3);
        for (new, [_][]const u8{ "+ Gradient", "+ Radial", "+ Brush" }, [_]MaskKind{ .linear, .radial, .brush }) |r, name, kind| {
            if (u.button(r, name, .{ .on = a.tool == .mask and a.placing == kind, .enabled = room })) a.newMask(kind);
        }
        col.y += 6;
        const in_color = inColor(d);
        // Fog is found and taken away in the light through a monochrome negative.
        const film = modes.of(d.edit.medium).film and !in_color;
        const row_two = col.row(24);
        const more = Column.split(row_two, 0.33);
        if (u.button(if (film) more[0] else Column.cells(row_two, 3)[0], "+ Tones", .{ .on = a.tool == .pick_tone, .enabled = room })) a.newTones();
        if (in_color and u.button(Column.cells(row_two, 3)[1], "+ Colors", .{ .on = a.tool == .pick_color, .enabled = room })) a.newColors();
        if (film and u.button(more[1], if (a.fogging != null) "Stop search" else "Find fog and bands", .{ .enabled = d.edit.tone.invert, .on = a.fogging != null })) {
            if (a.fogging != null) a.stopFog() else a.findFog();
        }
        col.y += 6;
        var remove = false;
        const top = col.y;
        for (0..list.len) |i| {
            const row = col.row(24);
            const chosen = a.mask == i;
            const who = ui_mod.id("mask") +% i;
            u.explain(row, "Mask");
            if (chosen) {
                const close = rect(row.x1 - 48, row.y0, 24, 24);
                u.explain(close, "Remove mask");
                u.note(.{ .kind = .button, .name = "Remove mask", .at = close });
                if (u.grab(close, ui_mod.id("remove mask"))) remove = true;
            }
            const eye = rect(row.x1 - 24, row.y0, 24, 24);
            const on_eye = u.hovering(eye);
            if (!on_eye and u.grab(row, who)) if (u.in.clicks == 2) {
                a.selectMask(i);
                a.renaming = i;
            } else {
                const was_open = chosen and a.tool == .mask;
                a.held_mask = .{ .i = i, .from = u.mouse.y, .open = was_open };
                if (!was_open) a.selectMask(i);
            };
            const over = u.hot(row, who);
            const behind = if (chosen) theme.control_hot else if (over) theme.control else theme.panel;
            if (chosen or over) u.box(row, behind, 4);
            a.eyeButton(eye, .{ .mask = i }, behind);
            var name_buf: [80]u8 = undefined;
            const name = maskName(list, i, &name_buf);
            u.note(.{ .kind = .row, .name = name, .at = rect(row.x0, row.y0, row.width() - 48, row.height()), .on = chosen });
            var short_buf: [96]u8 = undefined;
            const room_for_name = row.width() - 8 - 52;
            if (a.renaming == i and row.y0 >= u.clip.y0 and row.y1 <= u.clip.y1) {
                a.renaming_shown = true;
                const field = rect(row.x0 + 4, row.y0 + 3, room_for_name, row.height() - 6);
                u.box(field, theme.well, 3);
                var text_buf: [81]u8 = undefined;
                const text = std.fmt.bufPrintSentinel(&text_buf, "{s}", .{name}, 0) catch "";
                c.fc_edit_text(text.ptr, field.x0 + 2, field.y0 + 1, field.width() - 4, field.height() - 2);
            } else u.label(.{ .x0 = row.x0 + 8, .y0 = row.y0, .x1 = row.x1, .y1 = row.y1 }, u.shortened(&short_buf, .body, name, room_for_name), .body, if (a.hidden_masks.isSet(i)) theme.faint else if (chosen) theme.text else theme.dim, .left);
            if (chosen) u.label(rect(row.x1 - 48, row.y0, 24, 24), "×", .strong, theme.dim, .center);
        }
        if (remove) return a.removeMask();
        a.dragMaskRow(.{ .x0 = col.x, .y0 = top, .x1 = col.x + col.w, .y1 = col.y });
        const i = a.selectedMask() orelse {
            // The first stroke makes the mask, so the brush is set up before it.
            if (a.tool == .mask and a.placing == .brush) {
                col.y += 6;
                a.brushSliders(col);
            } else if (list.len == 0) u.label(col.row(20), "Grade a part of the picture on its own", .body, theme.dim, .left);
            return;
        };
        const m = &list.items[i];
        col.y += 6;
        const shaped = hasHandles(m.shape);
        const mode: usize = if (a.tool != .mask) 9 else @backingInt(a.mask_mode) - @intFromBool(!shaped);
        const names: []const []const u8 = &.{ "Shape", "Paint", "Erase" };
        if (u.segmented(col.row(26), if (shaped) names else names[1..], mode)) |k| {
            a.setTool(.mask);
            a.mask_mode = @fromBackingInt(@intCast(k + @intFromBool(!shaped)));
        }
        col.y += 4;
        const pct: Ui.Slider = .{ .min = 0, .max = 1, .default = 0.5, .scale = 100, .decimals = 0, .unit = "%" };
        switch (m.shape) {
            .radial => |*s| if (a.mask_mode == .shape) {
                _ = u.slider(col.row(24), "Feather", &s.feather, pct);
            },
            else => {},
        }
        if (a.mask_mode != .shape) {
            a.brushSliders(col);
        }
        const b = Column.cells(col.row(24), 3);
        if (u.button(b[0], "Invert", .{ .on = m.invert and !m.onlyLimits(), .enabled = !m.onlyLimits() })) m.invert = !m.invert;
        if (u.button(b[1], "Show in red", .{ .on = a.mask_red })) a.mask_red = !a.mask_red;
        if (u.button(b[2], "Reset grade", .{ .enabled = !m.grade.isNeutral() })) m.grade = .{};
        col.y += 6;
        a.toneSliders(col, d, m);
        if (in_color) {
            a.hueSliders(col, m);
        } else if (m.colors.on) {
            // Or it would do nothing without a reason to be seen.
            if (u.button(col.row(24), "Limit to colors", .{ .on = true })) m.colors.on = false;
            u.label(col.row(20), "Limited to colors, so without effect here", .body, theme.dim, .left);
        }
        col.y += 10;
        // A frame around what the mask does, apart from where it is. It reaches
        // into the margins, so that the sliders line up with those above.
        const first = col.y;
        a.maskGrade(col, d, i, m);
        u.border(.{ .x0 = col.x - 8, .y0 = first, .x1 = col.x + col.w + 8, .y1 = col.y }, theme.control_hot, 6, 1);
    }

    /// What a mask does, in tools with headings as those of the picture.
    fn maskGrade(a: *App, col: *Column, d: *const Document, i: usize, m: *masks.Mask) void {
        const u = &a.ui;
        var any = false;
        // In the order that the user has the same tools in for the picture.
        for (a.panels.order) |s| {
            const t = std.meta.stringToEnum(masks.Tool, @tagName(s)) orelse continue;
            if (!s.suits(d.edit.medium)) continue;
            if (any) {
                u.box(rect(col.x, col.y, col.w, 1), theme.line, 0);
                col.y += 1;
            }
            any = true;
            const is_open = !a.panels.mask_collapsed.contains(t);
            a.maskHeading(col, d, i, m, s, t);
            if (!is_open) continue;
            switch (t) {
                .grade => a.maskTones(col, d, m),
                .slices => a.sliceSliders(col, &m.grade.slices, &a.mask_slice, dials.mask_slice_salt, .{ "Slice hue", "Slice saturation", "Slice density", "Slice center" }),
                .presence => {
                    _ = u.slider(col.row(24), "Texture", &m.grade.texture, mask_part);
                    _ = u.slider(col.row(24), "Clarity", &m.grade.clarity, mask_part);
                    _ = u.slider(col.row(24), "Dehaze", &m.grade.dehaze, mask_part);
                },
                .detail => {
                    _ = u.slider(col.row(24), "Sharpness", &m.grade.sharpen, mask_part);
                    _ = u.slider(col.row(24), "Blur", &m.grade.blur, mask_part);
                },
            }
            col.y += 8;
        }
    }

    /// As `heading`, for a tool inside a mask. It can't be dragged.
    fn maskHeading(a: *App, col: *Column, d: *const Document, i: usize, m: *masks.Mask, s: Section, t: masks.Tool) void {
        const u = &a.ui;
        const r = col.row(heading_h);
        const title = s.titleFor(d.edit.medium);
        const is_open = !a.panels.mask_collapsed.contains(t);
        const changed = t.differs(&m.grade, &.{});
        const spots = headingSpots(r);
        // Scripts would mix them up with those of the picture otherwise.
        const name, const eye_name, const reset_name = switch (t) {
            inline else => |k| comptime names: {
                const word = if (k == .slices) "color slices" else @tagName(k);
                break :names .{ "Mask " ++ word, "Eye of mask " ++ word, "Reset mask " ++ word };
            },
        };
        const eye: Eye = .{ .mask_tool = .{ .mask = i, .tool = t } };
        u.called(spots.eye, eye_name);
        a.eyeButton(spots.eye, eye, theme.panel);
        const salt = @as(u64, @backingInt(t));
        if (a.resetMark(spots.reset, ui_mod.id("mask tool reset") +% salt, .{ .name = reset_name, .text = "Sets this tool back in this mask." }, changed)) t.reset(&m.grade);
        u.tell(spots.handle, tips.inMask(t), "");
        u.note(.{ .kind = .section, .name = name, .at = spots.handle, .on = is_open });
        const who = ui_mod.id("mask section") +% salt;
        _ = u.grab(spots.handle, who);
        const hot = u.hot(spots.handle, who);
        if (hot and u.active == who and u.in.released) {
            a.panels.mask_collapsed.toggle(t);
            a.savePanels();
        }
        a.headingLook(r, title, .{ .open = is_open, .hot = hot, .ink = if (a.isHidden(eye) or a.hidden_masks.isSet(i)) theme.faint else theme.text, .dot = changed });
    }

    // The salt keeps these apart from the same sliders under Grade.
    const mask_part = dials.salted(dials.part, dials.mask_salt);

    fn maskTones(a: *App, col: *Column, d: *const Document, m: *masks.Mask) void {
        const u = &a.ui;
        const g = &m.grade;
        _ = u.slider(col.row(24), "Exposure", &g.exposure, dials.salted(dials.exposure, dials.mask_salt));
        if (inColor(d)) {
            _ = u.slider(col.row(24), "Contrast", &g.contrast, mask_part);
            col.y += 6;
            a.colorSliders(col, g, &g.wheels, &g.chroma, dials.mask_salt);
            col.y += 6;
            _ = u.slider(col.row(24), "Shadows", &g.shadows, mask_part);
            _ = u.slider(col.row(24), "Highlights", &g.highlights, mask_part);
            return;
        }
        const kind: usize = if (g.printing) |p| (if (p.split) 2 else 1) else 0;
        if (u.segmented(col.row(24), &.{ "As picture", "One grade", "Split grade" }, kind)) |choice| {
            const main = d.edit.tone.printing;
            const grade = if (g.printing) |p| p.grade else main.grade;
            g.printing = switch (choice) {
                0 => null,
                1 => .{ .grade = grade },
                else => if (kind == 2) g.printing else .splitLike(grade),
            };
        }
        if (g.printing) |*p| a.printingSliders(col, p, 1);
        if (d.edit.tone.invert) _ = u.slider(col.row(24), "Fog", &g.fog, .{ .min = 0, .max = 1, .default = 0, .unit = " D", .salt = 1 });
        _ = u.slider(col.row(24), "Contrast", &g.contrast, mask_part);
        _ = u.slider(col.row(24), "Lift", &g.lift, mask_part);
        _ = u.slider(col.row(24), "Gamma", &g.gamma, mask_part);
        _ = u.slider(col.row(24), "Gain", &g.gain, mask_part);
        _ = u.slider(col.row(24), "Shadows", &g.shadows, mask_part);
        _ = u.slider(col.row(24), "Highlights", &g.highlights, mask_part);
    }

    /// Select the ratio of a crop that was not made just now, such as when
    /// another picture was opened, so that adjusting it keeps its shape.
    fn followAspect(a: *App) void {
        const g = &a.doc.?.edit.geometry;
        if (a.aspect_of) |r| if (std.meta.eql(r, g.crop)) return;
        a.aspect_of = g.crop;
        a.aspect = if (std.meta.eql(g.crop, g.full())) 0 else geo.exactAspect(g.crop);
    }

    /// Which tones a mask keeps to.
    fn toneSliders(a: *App, col: *Column, d: *const Document, m: *masks.Mask) void {
        const u = &a.ui;
        const t = &m.tones;
        const b = Column.split(col.row(24), 0.5);
        if (u.button(b[0], "Limit to tones", .{ .on = t.on })) {
            t.on = !t.on;
            if (!t.on and a.tool == .pick_tone) a.setTool(.view);
        }
        if (u.button(b[1], "Pick tone", .{ .on = a.tool == .pick_tone })) {
            t.on = true;
            a.setTool(if (a.tool == .pick_tone) .view else .pick_tone);
        }
        if (!t.on) return;
        // Every tone as it is in the picture now, and how much of it is in the
        // mask below that.
        const strip = col.row(18);
        u.explain(strip, "Tones");
        const n = 64;
        for (0..n) |i| {
            const x = (@as(f32, @floatFromInt(i)) + 0.5) / n;
            // Whole points, so that no seams show.
            const x0 = strip.x0 + @round(strip.width() / n * @as(f32, @floatFromInt(i)));
            const w = strip.x0 + @round(strip.width() / n * @as(f32, @floatFromInt(i + 1))) - x0;
            u.box(rect(x0, strip.y0 + 3, w, 9), grey(if (inColor(d)) x else a.curves.tables[0].at(tone.Lut.positionOf(tone.lightOf(d.edit.tone, x)))), 0);
            var red = theme.accent;
            red[3] *= t.cover(x);
            u.box(rect(x0, strip.y0 + 13, w, 3), red, 0);
        }
        const part: Ui.Slider = .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0, .unit = "%" };
        var to = part;
        to.default = 1;
        var soft = part;
        soft.max = 0.5;
        soft.default = 0.1;
        if (u.slider(col.row(24), "Darkest", &t.from, part)) t.to = @max(t.to, t.from);
        if (u.slider(col.row(24), "Lightest", &t.to, to)) t.from = @min(t.from, t.to);
        _ = u.slider(col.row(24), "Fade", &t.soft, soft);
    }

    /// Which colors a mask keeps to.
    fn hueSliders(a: *App, col: *Column, m: *masks.Mask) void {
        const u = &a.ui;
        const l = &m.colors;
        const b = Column.split(col.row(24), 0.5);
        if (u.button(b[0], "Limit to colors", .{ .on = l.on })) {
            l.on = !l.on;
            if (!l.on and a.tool == .pick_color) a.setTool(.view);
        }
        if (u.button(b[1], "Pick color", .{ .on = a.tool == .pick_color })) {
            l.on = true;
            a.setTool(if (a.tool == .pick_color) .view else .pick_color);
        }
        if (!l.on) return;
        const strips = [_][]const u8{ "Hues", "Saturations" };
        const part: Ui.Slider = .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0, .unit = "%" };
        const turned: Ui.Slider = .{ .min = 0, .max = 360, .default = 0, .decimals = 0, .unit = "°" };
        for (strips, 0..) |name, which| {
            const strip = col.row(18);
            u.explain(strip, name);
            const n = 72;
            for (0..n) |i| {
                const x = (@as(f32, @floatFromInt(i)) + 0.5) / n;
                const x0 = strip.x0 + @round(strip.width() / n * @as(f32, @floatFromInt(i)));
                const w = strip.x0 + @round(strip.width() / n * @as(f32, @floatFromInt(i + 1))) - x0;
                const rgb = if (which == 0) hues.sample(360 * x, 0.6) else hues.sample(l.hue, x);
                u.box(rect(x0, strip.y0 + 3, w, 9), .{ rgb[0], rgb[1], rgb[2], 1 }, 0);
                var red = theme.accent;
                red[3] *= if (which == 0) l.coverHue(360 * x) else l.coverSaturation(x);
                u.box(rect(x0, strip.y0 + 13, w, 3), red, 0);
            }
            if (which == 0) {
                _ = u.slider(col.row(24), "Hue", &l.hue, turned);
                var width = turned;
                width.default = 360;
                _ = u.slider(col.row(24), "Hue range", &l.width, width);
                var soft = turned;
                soft.max = 90;
                soft.default = 15;
                _ = u.slider(col.row(24), "Hue fade", &l.hue_soft, soft);
            } else {
                var to = part;
                to.default = 1;
                var soft = part;
                soft.max = 0.5;
                soft.default = 0.1;
                if (u.slider(col.row(24), "Weakest", &l.from, part)) l.to = @max(l.to, l.from);
                if (u.slider(col.row(24), "Strongest", &l.to, to)) l.from = @min(l.from, l.to);
                _ = u.slider(col.row(24), "Color fade", &l.soft, soft);
            }
        }
    }

    fn chooseAspect(a: *App, index: usize) void {
        const g = &a.doc.?.edit.geometry;
        defer a.aspect_of = g.crop;
        const again = a.aspect == index;
        a.aspect = index;
        const ratio = aspects[index].ratio orelse return;
        const wide = g.crop.width() >= g.crop.height();
        // Choosing the same ratio again turns it the other way round.
        g.setAspect(if (wide != again) ratio else 1 / ratio);
    }

    // ---- inspector -----------------------------------------------------------------

    // ---- Print page --------------------------------------------------------

    fn pollPrint(a: *App) void {
        const p = &a.print;
        if (a.page == .print) a.gatherSheet();
        p.poll(&a.start, a.page == .print);
        if (p.waiting == null or !p.ready()) return;
        const what = p.waiting.?;
        p.waiting = null;
        defer if (what == .pdf) a.gpa.free(what.pdf);
        a.writeSheet(what);
    }

    /// What is printed: the pictures selected in the grid, or if none are, all
    /// that it shows on a sheet, and the current one on its own.
    fn gatherSheet(a: *App) void {
        const b = &a.browser;
        const l = b.listing orelse return a.print.set(&.{});
        const any = b.picked() > 0;
        const only: ?usize = if (!any and a.print.layout.kind == .single) b.current() orelse return a.print.set(&.{}) else null;
        const wanted = struct {
            fn of(br: *const browser.Browser, i: usize, anyp: bool, one: ?usize) bool {
                if (one) |o| return i == o;
                return !anyp or br.tiles[i].picked;
            }
        }.of;
        var h: std.hash.Wyhash = .init(0);
        for (b.visible.items) |i| {
            if (!wanted(b, i, any, only)) continue;
            const item = l.items[i];
            h.update(item.name);
            h.update(std.mem.asBytes(&item.rating));
            h.update(std.mem.asBytes(&item.stamp));
            h.update(std.mem.asBytes(&item.edits));
            if (b.tiles[i].thumb != null) h.update("thumb");
        }
        h.update(std.mem.asBytes(&a.print.layout.look));
        h.update(std.mem.asBytes(&a.print.layout.kind));
        const signature = h.final() | 1;
        if (signature == a.sheet_key) return;
        a.sheet_key = signature;
        var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var entries: std.ArrayList(printing.Entry) = .empty;
        for (b.visible.items) |i| {
            if (!wanted(b, i, any, only)) continue;
            const item = l.items[i];
            var buf: [4096]u8 = undefined;
            const path = arena.dupe(u8, b.pathOf(i, &buf) orelse continue) catch return;
            const ratio: f32 = if (b.tiles[i].thumb) |t| @as(f32, @floatFromInt(t.h)) / @as(f32, @floatFromInt(@max(1, t.w))) else 0;
            // From the file, as the listing may not have noticed edits saved since.
            const edits = sidecar.summary(arena, a.io, path).edits;
            entries.append(arena, .{ .path = path, .label = item.label, .rating = item.rating, .edits = edits, .ratio = ratio }) catch return;
        }
        a.print.set(entries.items);
    }

    fn turnPage(a: *App, by: isize) void {
        const n: isize = @intCast(a.print.pages().count);
        a.print.page = @intCast(std.math.clamp(@as(isize, @intCast(a.print.page)) + by, 0, n - 1));
    }

    fn askPdf(a: *App) void {
        if (a.page != .print) a.setPage(.print);
        a.gatherSheet();
        if (a.print.count() == 0) return a.notify("There is nothing to print here", .{});
        var name_buf: [1024]u8 = undefined;
        const name = a.print.fileName(&name_buf);
        const z = a.gpa.dupeSentinel(u8, a.browser.folder, 0) catch return;
        defer a.gpa.free(z);
        c.fc_choose_save(c.FC_CMD_SAVE_PDF, if (a.print.layout.kind == .single) "Save the print as a PDF." else "Save the contact sheet as a PDF.", name.ptr, z.ptr);
    }

    /// Print or save the sheet, as soon as every picture on it is rendered.
    /// Takes the path of a PDF over.
    fn output(a: *App, what: printing.Waiting) void {
        if (a.page != .print) a.setPage(.print);
        a.gatherSheet();
        const p = &a.print;
        p.forgetWaiting();
        p.waiting = what;
        if (p.count() == 0) {
            p.forgetWaiting();
            return a.notify("There is nothing to print here", .{});
        }
        a.notice[0] = 0;
        a.pollPrint();
    }

    fn writeSheet(a: *App, what: printing.Waiting) void {
        var buf: [4096]u8 = undefined;
        const path: [:0]const u8 = switch (what) {
            .pdf => |path| path,
            // Only for the print dialog to read; the system clears it away.
            .print => blk: {
                const folder = std.mem.trimEnd(u8, if (std.c.getenv("TMPDIR")) |t| std.mem.span(t) else "/tmp", "/");
                break :blk std.fmt.bufPrintSentinel(&buf, "{s}/Fotochema print.pdf", .{folder}, 0) catch return;
            },
        };
        a.print.writePdf(path) catch return a.notify("The PDF could not be written", .{});
        const failed = a.print.failed();
        var title_buf: [1024]u8 = undefined;
        const title = std.fmt.bufPrintSentinel(&title_buf, "{s}", .{a.print.header(&title_buf)}, 0) catch "";
        switch (what) {
            .print => {
                const size = a.print.pages().size;
                c.fc_print_pdf(path.ptr, title.ptr, size.x, size.y);
            },
            .pdf => a.notify("Saved {s}{s}", .{ std.fs.path.basename(path), if (failed > 0) ", without the pictures that could not be opened" else "" }),
        }
    }

    fn printPane(a: *App) void {
        const u = &a.ui;
        const v = a.viewer();
        u.box(v, theme.viewer, 0);
        a.gatherSheet();
        const p = &a.print;
        if (p.count() == 0) {
            const text = if (a.browser.listing == null) "Pick a folder to print from" else if (p.layout.kind == .single) "Pick a picture in the grid to print" else "No pictures here to put on a contact sheet";
            return u.label(rect(v.x0, v.center().y - 15, v.width(), 30), text, .title, theme.dim, .center);
        }
        const pages = p.pages();
        const room = inset(v, 28);
        const k = @min(room.width() / pages.size.x, room.height() / pages.size.y);
        const m = room.center();
        const sheet_at = rect(m.x - pages.size.x * k / 2, m.y - pages.size.y * k / 2, pages.size.x * k, pages.size.y * k);
        u.box(.{ .x0 = sheet_at.x0 + 2, .y0 = sheet_at.y0 + 3, .x1 = sheet_at.x1 + 2, .y1 = sheet_at.y1 + 3 }, .{ 0, 0, 0, 0.35 }, 0);
        u.box(sheet_at, .{ 1, 1, 1, 1 }, 0);
        const ink: ui_mod.Color = .{ 0.1, 0.1, 0.1, 1 };
        const onScreen = struct {
            fn of(r: Rect, at: Rect, scale: f32) Rect {
                return .{ .x0 = at.x0 + r.x0 * scale, .y0 = at.y0 + r.y0 * scale, .x1 = at.x0 + r.x1 * scale, .y1 = at.y0 + r.y1 * scale };
            }
        }.of;
        var short: [1100]u8 = undefined;
        if (pages.header) |h| {
            var buf: [1024]u8 = undefined;
            const r = onScreen(h, sheet_at, k);
            const line = u.shortened(&short, .body, p.header(&buf), r.width() * 0.8);
            u.label(r, line, .body, ink, .left);
            if (pages.count > 1) u.label(r, std.fmt.bufPrint(&buf, "{d} / {d}", .{ p.page + 1, pages.count }) catch "", .body, theme.faint, .right);
        }
        const per = pages.perPage();
        for (p.page * per..@min(p.count(), (p.page + 1) * per)) |i| {
            const f = p.frame(i);
            if (f.rendered) |*r| {
                const at = onScreen(pages.picture(i, @floatFromInt(r.image.w), @floatFromInt(r.image.h)), sheet_at, k);
                if (a.browser.uploadOther(r.key, r.thumb)) |slot| browser.drawSlot(u, at, slot, r.thumb) else u.box(at, .{ 0.85, 0.85, 0.85, 1 }, 0);
                if (pages.single != null and p.layout.keyline) {
                    // Never thinner than a point, to be seen at all.
                    const w = @max(1, sheet.Layout.keyline_width * k);
                    u.box(.{ .x0 = at.x0 - w, .y0 = at.y0 - w, .x1 = at.x1 + w, .y1 = at.y0 }, ink, 0);
                    u.box(.{ .x0 = at.x0 - w, .y0 = at.y1, .x1 = at.x1 + w, .y1 = at.y1 + w }, ink, 0);
                    u.box(.{ .x0 = at.x0 - w, .y0 = at.y0, .x1 = at.x0, .y1 = at.y1 }, ink, 0);
                    u.box(.{ .x0 = at.x1, .y0 = at.y0, .x1 = at.x1 + w, .y1 = at.y1 }, ink, 0);
                }
            } else if (!f.failed and f.look == .edited and a.browser.thumbOf(f.path) != null) {
                // The grid's thumbnail until it is rendered, as it shows the
                // same edits; never on a straight sheet, which shows others.
                const t = a.browser.thumbOf(f.path).?;
                const at = onScreen(pages.picture(i, @floatFromInt(t.thumb.w), @floatFromInt(t.thumb.h)), sheet_at, k);
                browser.drawSlot(u, at, t.slot, t.thumb);
            } else {
                const ratio = f.ratio();
                const at = onScreen(pages.picture(i, 1, if (ratio > 0) ratio else 2.0 / 3.0), sheet_at, k);
                u.box(at, .{ 0.9, 0.9, 0.9, 1 }, 0);
                if (f.failed) u.label(at, "Can’t be opened", .body, .{ 0.5, 0.5, 0.5, 1 }, .center);
            }
            if (p.layout.labels == .none or pages.single != null) continue;
            const lab = onScreen(pages.label(i), sheet_at, k);
            // Type smaller than the interface's would not fit; leave it to the PDF.
            if (lab.height() < 11) continue;
            const name = rect(lab.x0, lab.y0, lab.width(), @min(lab.height(), 14));
            var label_buf: [512]u8 = undefined;
            u.label(name, u.shortened(&short, .body, p.labelOf(i, &label_buf), name.width()), .body, ink, .center);
            if (p.layout.labels == .stars and f.rating > 0 and lab.height() >= 18) {
                const size = @min(9, lab.height() - name.height() - 1);
                const y = @min(name.y1 + 5, lab.y1 - size / 2);
                const each = Ui.stars_width(size) / 5;
                u.starRow(lab.center().x - each * @as(f32, @floatFromInt(f.rating)) / 2, y, size, f.rating, .{ 0.3, 0.3, 0.3, 1 });
            }
        }
        if (u.hovering(v) and u.in.scroll.y != 0) {
            a.print_scroll += u.in.scroll.y;
            if (@abs(a.print_scroll) > 40) {
                a.turnPage(if (a.print_scroll < 0) 1 else -1);
                a.print_scroll = 0;
            }
        }
    }

    fn printButtons(a: *App) void {
        const u = &a.ui;
        const p = &a.print;
        const pages = p.pages();
        var buf: [128]u8 = undefined;
        const end = a.size.x - inspector_w;
        const n = p.count();
        const what = if (p.layout.kind == .single)
            std.fmt.bufPrint(&buf, "{s} · {d} {s}, one to a page", .{ if (n == 1) "Print" else "Prints", n, if (n == 1) "picture" else "pictures" }) catch ""
        else
            std.fmt.bufPrint(&buf, "Contact sheet · {d} {s} on {d} {s}", .{ n, if (n == 1) "picture" else "pictures", pages.count, if (pages.count == 1) "page" else "pages" }) catch "";
        if (128 + u.textWidth(.strong, what) < end - 250) u.text(.strong, 128, 24, what, theme.text);
        if (u.button(rect(end - 236, 8, 28, 24), "←", .{ .enabled = p.page > 0 })) a.turnPage(-1);
        u.label(rect(end - 206, 8, 110, 24), std.fmt.bufPrint(&buf, "Page {d} of {d}", .{ p.page + 1, pages.count }) catch "", .body, theme.dim, .center);
        if (u.button(rect(end - 94, 8, 28, 24), "→", .{ .enabled = p.page + 1 < pages.count })) a.turnPage(1);
    }

    fn printStatus(a: *App, bar: Rect) void {
        const u = &a.ui;
        const p = &a.print;
        const done = p.progress();
        var buf: [256]u8 = undefined;
        if (done[0] < done[1]) {
            const part = @as(f32, @floatFromInt(done[0])) / @as(f32, @floatFromInt(@max(1, done[1])));
            u.box(rect(bar.x0, bar.y0, bar.width(), 2), theme.control, 0);
            if (part > 0) u.box(rect(bar.x0, bar.y0, bar.width() * part, 2), theme.accent, 0);
        }
        const text = if (a.notice[0] != 0)
            std.mem.sliceTo(&a.notice, 0)
        else if (done[0] < done[1])
            std.fmt.bufPrint(&buf, "{s} {d} of {d}…", .{ if (p.waiting != null) "Preparing to print: rendering" else "Rendering", done[0] + 1, done[1] }) catch ""
        else if (p.failed() > 0)
            std.fmt.bufPrint(&buf, "{d} could not be opened, and will be left out", .{p.failed()}) catch ""
        else if (a.browser.picked() > 0)
            "The pictures chosen on the left · `⌘` or `⇧` click for more · click beside them for all · `←` `→` turn pages"
        else if (p.layout.kind == .single)
            "The current picture · click pictures on the left to choose, `⌘` or `⇧` click for more, one to a page"
        else
            "Every picture on the left · click some there for a sheet of only those, `⌘` or `⇧` click for more · `←` `→` turn pages";
        u.rich(bar.x0 + 12, (bar.y0 + bar.y1) / 2, u.richFit(text, bar.width() - 24), theme.dim);
    }

    fn printPanel(a: *App) void {
        const u = &a.ui;
        const x = a.size.x - inspector_w;
        u.box(.{ .x0 = x, .y0 = toolbar_h, .x1 = a.size.x, .y1 = a.size.y }, theme.panel, 0);
        u.box(rect(x, 0, 1, a.size.y), theme.line, 0);
        var col: Column = .{ .x = x + 14, .w = inspector_w - 28, .y = toolbar_h + 14 };
        u.tips = &tips.sheet;
        defer u.tips = &.{};
        const p = &a.print;
        var l = p.layout;
        if (u.segmented(col.row(28), &.{ "Contact sheet", "Single" }, @backingInt(l.kind))) |i| l.kind = @fromBackingInt(@intCast(i));
        col.y += 14;

        if (l.kind == .sheet) {
            u.label(col.row(18), "Pictures", .body, theme.dim, .left);
            if (u.segmented(col.row(26), &.{ "As edited", "Straight" }, @backingInt(l.look))) |i| l.look = @fromBackingInt(@intCast(i));
            col.y += 4;
            u.label(col.row(18), if (l.look == .edited) "Each as you edited it" else "All at one exposure and contrast", .body, theme.faint, .left);
            col.y += 12;
        }

        const paper_row = col.row(24);
        u.label(paper_row, "Paper", .body, theme.dim, .left);
        const at = rect(paper_row.x0 + 84, paper_row.y0, paper_row.width() - 84, 24);
        var buf: [64]u8 = undefined;
        u.explain(at, "Paper");
        if (u.button(at, std.fmt.bufPrint(&buf, "{s} ▾", .{l.paper.title()}) catch "Paper ▾", .{})) a.showSheetPaperMenu(at);
        col.y += 8;
        if (u.segmented(col.row(26), &.{ "Portrait", "Landscape" }, @intFromBool(l.landscape))) |i| l.landscape = i == 1;
        col.y += 12;

        if (l.kind == .sheet) {
            if (u.active != ui_mod.id("Columns")) a.sheet_columns = @floatFromInt(l.columns);
            if (u.slider(col.row(26), "Columns", &a.sheet_columns, .{ .min = sheet.Layout.min_columns, .max = sheet.Layout.max_columns, .default = (sheet.Layout{}).columns, .decimals = 0 })) {
                l.columns = @intFromFloat(@round(a.sheet_columns));
            }
            _ = u.slider(col.row(26), "Margins", &l.margin, .{ .min = 0, .max = 30, .default = (sheet.Layout{}).margin, .decimals = 0, .unit = " mm" });
            _ = u.slider(col.row(26), "Between", &l.gap, .{ .min = 0, .max = 15, .default = (sheet.Layout{}).gap, .decimals = 0, .unit = " mm" });
            col.y += 12;

            u.label(col.row(18), "Under each picture", .body, theme.dim, .left);
            if (u.segmented(col.row(26), &.{ "Nothing", "Name", "Name, stars" }, @backingInt(l.labels))) |i| l.labels = @fromBackingInt(@intCast(i));
            col.y += 8;
            if (l.labels != .none and u.checkbox(col.row(22), "Frame before the name", l.frames)) l.frames = !l.frames;
            if (u.checkbox(col.row(22), "Folder, film, camera and date at the top", l.header)) l.header = !l.header;
            col.y += 12;
        } else {
            u.label(col.row(18), "Size", .body, theme.dim, .left);
            if (u.segmented(col.row(26), &.{ "Fill the page", "Long edge" }, @backingInt(l.size))) |i| l.size = @fromBackingInt(@intCast(i));
            col.y += 4;
            if (l.size == .long_edge) {
                _ = u.slider(col.row(26), "Long edge", &l.long_edge, .{ .min = sheet.Layout.min_long_edge, .max = sheet.Layout.max_long_edge, .default = (sheet.Layout{}).long_edge, .decimals = 0, .unit = " mm" });
            }
            _ = u.slider(col.row(26), "Margins", &l.margin, .{ .min = 0, .max = 60, .default = (sheet.Layout{}).margin, .decimals = 0, .unit = " mm" });
            col.y += 4;
            const on_page: ?*const printing.Frame = if (p.count() > 0) p.frame(@min(p.page, p.count() - 1)) else null;
            const size_row = col.row(18);
            if (on_page) |f| if (f.rendered) |r| {
                // What it comes to on paper, from the rendering's own shape.
                const on = p.pages().picture(p.page, @floatFromInt(r.image.w), @floatFromInt(r.image.h));
                u.label(size_row, std.fmt.bufPrint(&buf, "{d:.0} × {d:.0} mm on the paper", .{ on.width() / sheet.points_per_mm, on.height() / sheet.points_per_mm }) catch "", .body, theme.faint, .left);
            };
            col.y += 12;

            u.label(col.row(18), "Position", .body, theme.dim, .left);
            if (u.segmented(col.row(26), &.{ "Middle", "A little higher" }, @backingInt(l.place))) |i| l.place = @fromBackingInt(@intCast(i));
            col.y += 8;
            if (u.checkbox(col.row(22), "Thin black line around the picture", l.keyline)) l.keyline = !l.keyline;
            col.y += 12;
        }

        u.label(col.row(18), "Sharpen for", .body, theme.dim, .left);
        const Medium = @FieldType(sheet.Layout, "sharpen");
        const media = [_]Medium{ .off, .matte, .glossy };
        const now = std.mem.findScalar(Medium, &media, l.sharpen) orelse 0;
        if (u.segmented(col.row(26), &.{ "Nothing", "Matte paper", "Glossy paper" }, now)) |i| l.sharpen = media[i];
        col.y += 20;

        const buttons = Column.cells(col.row(28), 2);
        if (u.button(buttons[0], "Save as PDF…", .{ .enabled = p.count() > 0 })) a.command(c.FC_CMD_SAVE_PDF);
        u.explain(buttons[1], "Print…");
        if (u.button(buttons[1], if (p.waiting != null) "Preparing…" else "Print…", .{ .enabled = p.count() > 0 and p.waiting == null })) a.command(c.FC_CMD_PRINT);
        if (!std.meta.eql(l, p.layout)) p.setLayout(l);
    }

    fn showSheetPaperMenu(a: *App, at: Rect) void {
        var items: [std.enums.values(sheet.Paper).len]c.FcMenuItem = undefined;
        for (std.enums.values(sheet.Paper), &items) |kind, *item| {
            item.* = .{ .title = kind.title().ptr, .value = @tagName(kind), .command = c.FC_CMD_SHEET_PAPER, .checked = kind == a.print.layout.paper };
        }
        c.fc_popup_menu(&items, items.len, at.x0, at.y1);
    }

    const Column = struct {
        x: f32,
        w: f32,
        y: f32,
        fn row(col: *Column, h: f32) Rect {
            const r = rect(col.x, col.y, col.w, h);
            col.y += h;
            return r;
        }
        /// Two next to each other, the first with this share of the width.
        fn split(r: Rect, share: f32) [2]Rect {
            const gap = 6;
            const w = (r.width() - gap) * share;
            return .{ rect(r.x0, r.y0, w, r.height()), rect(r.x0 + w + gap, r.y0, r.width() - w - gap, r.height()) };
        }
        fn cells(r: Rect, comptime n: usize) [n]Rect {
            const gap = 6;
            const w = (r.width() - gap * (n - 1)) / @as(f32, n);
            var out: [n]Rect = undefined;
            for (&out, 0..) |*o, i| o.* = rect(r.x0 + (w + gap) * @as(f32, @floatFromInt(i)), r.y0, w, r.height());
            return out;
        }
    };

    fn inspector(a: *App) void {
        const u = &a.ui;
        const x = a.size.x - inspector_w;
        const panel: Rect = .{ .x0 = x, .y0 = toolbar_h, .x1 = a.size.x, .y1 = a.size.y };
        u.box(panel, theme.panel, 0);
        u.box(rect(x, 0, 1, a.size.y), theme.line, 0);

        var top: Column = .{ .x = x + 14, .w = inspector_w - 28, .y = toolbar_h + 12 };
        u.tips = &tips.top;
        defer u.tips = &.{};
        // Those of color are for pictures in color only.
        const scopes: color_scopes.Shown = if (a.doc != null and inColor(a.doc.?)) a.scopes_shown else .{ .wave = .grey, .vectors = false };
        if (scopes.vectors) {
            const r = top.row(184);
            u.explain(r, "Vectorscope");
            a.drawVectorscope(r);
        } else {
            if (a.doc != null and inColor(a.doc.?)) {
                // A line above it for the name.
                const line = top.row(18);
                u.box(.{ .x0 = line.x0, .y0 = line.y0, .x1 = line.x1, .y1 = line.y1 + 10 }, theme.well, 4);
                a.measuredIn(.{ .x = line.x0 + 8, .y = line.y0 + 11 });
            }
            const histogram = top.row(84);
            u.explain(histogram, "Histogram");
            a.drawHistogram(histogram);
            // In color it is next to the other buttons.
            if (a.doc != null and !inColor(a.doc.?)) a.areaButton(rect(histogram.x1 - 42, histogram.y0 + 5, 24, 20));
        }
        top.y += 8;
        const waveform = top.row(124);
        u.explain(waveform, switch (scopes.wave) {
            .parade => "Parade",
            .rgb => "RGB",
            .grey => "Waveform",
        });
        if (scopes.wave == .grey) a.drawWaveform(waveform) else a.drawColorWave(waveform, scopes.wave == .parade);
        if (a.doc != null and inColor(a.doc.?)) {
            top.y += 8;
            a.scopeButtons(top.row(24));
        }
        top.y += 12;
        u.box(rect(x, top.y, inspector_w, 1), theme.line, 0);

        const d = a.doc orelse return;
        top.y += 9;
        if (a.proofing) {
            a.paperControls(&top, d);
            top.y += 9;
            u.box(rect(x, top.y, inspector_w, 1), theme.line, 0);
            top.y += 9;
        }
        a.versionButtons(top.row(24));
        top.y += 8;
        a.modeButtons(&top, d);
        u.box(rect(x, top.y, inspector_w, 1), theme.line, 0);
        // The scopes stay put; the controls scroll if the window is short.
        const body: Rect = .{ .x0 = x, .y0 = top.y + 1, .x1 = a.size.x, .y1 = a.size.y };
        u.clip = body;
        defer u.clip = .{ .x0 = -1e6, .y0 = -1e6, .x1 = 1e6, .y1 = 1e6 };
        if (u.hovering(body)) a.inspector_scroll -= u.in.scroll.y;
        var col: Column = .{ .x = top.x, .w = top.w, .y = body.y0 - a.inspector_scroll };
        // Where a section can be dropped: above each one, and at the end.
        var gaps: [panels.count + 1]f32 = undefined;
        for (a.panels.order, gaps[0..panels.count]) |s, *gap| {
            gap.* = col.y;
            // A scanner evens out its own light, and its lens has no profile.
            if (d.source.sensor() == .scan and (s == .flat or s == .lens)) continue;
            // Nor does an ordinary TIFF have photosites to even out.
            if (d.source.sensor() == .finished and s == .flat) continue;
            if (!s.suits(d.edit.medium)) continue;
            u.tips = tips.of(s, d.edit.medium);
            u.inGroup(s.titleFor(d.edit.medium));
            const open_before = !a.panels.collapsed.contains(s);
            a.heading(&col, s, d);
            if (open_before) {
                switch (s) {
                    .source => a.sourceSection(&col, d),
                    .flat => a.flatSection(&col, d),
                    .film => a.filmSection(&col, d),
                    .lens => a.lensSection(&col, d),
                    .original => a.originalSection(&col, d),
                    .frame => a.frameSection(&col, d),
                    .perspective => a.perspectiveSection(&col, d),
                    .grade => a.gradeSection(&col, d),
                    .curve => a.curveSection(&col, d),
                    .slices => a.slicesSection(&col, d),
                    .toning => a.toningSection(&col, d),
                    .presence => a.presenceSection(&col, d),
                    .detail => a.detailSection(&col, d),
                    .vignette => a.vignetteSection(&col, d),
                    .hdr => a.hdrSection(&col, d),
                    .noise => a.noiseSection(&col, d),
                    .defects => a.defectsSection(&col, d),
                    .heal => a.healSection(&col, d),
                    .smart => a.smartSection(&col, d),
                    .masks => a.masksSection(&col, d),
                    .info => {},
                }
                col.y += 8;
            }
            u.box(rect(col.x, col.y, col.w, 1), theme.line, 0);
            col.y += 1;
        }
        u.inGroup("");
        gaps[panels.count] = col.y;
        // Where the controls end, measured before anything below moves the
        // scroll: `col.y` is where they were drawn this frame.
        const end = col.y + a.inspector_scroll;
        a.moveSection(body, &gaps);
        if (a.reveal_section) |s| {
            a.reveal_section = null;
            const y = gaps[std.mem.findScalar(Section, &a.panels.order, s).?];
            if (y < body.y0 or y > body.y1 - 300) {
                a.inspector_scroll += y - body.y0;
                c.fc_request_redraw_in(0); // it is drawn there only then
            }
        }
        const overflow = @max(0, end + 12 - body.y0 - body.height());
        a.inspector_scroll = std.math.clamp(a.inspector_scroll, 0, overflow);
    }

    /// What the picture is printed on. Only there while proofing.
    fn paperControls(a: *App, col: *Column, d: *const Document) void {
        const u = &a.ui;
        const now = a.paper();
        const failed = if (inColor(d)) a.shown_color_proof != null and a.color_proof == null else a.shown_proof != null and a.proof_table == null;
        const row = col.row(24);
        u.label(row, "Paper", .body, theme.dim, .left);
        const at = rect(row.x0 + 46, row.y0, row.width() - 46, 24);
        var short: [256]u8 = undefined;
        var buf: [300]u8 = undefined;
        const name = std.fmt.bufPrint(&buf, "{s} ▾", .{u.shortened(&short, .body, now.title(), at.width() - 34)}) catch "Paper ▾";
        u.explain(at, "Paper");
        if (u.button(at, name, .{})) a.showPaperMenu(at);
        col.y += 6;
        if (failed) {
            u.label(col.row(20), "This profile is gone or can’t be used", .body, theme.accent, .left);
            return;
        }
        if (now.kind == .profile) {
            if (u.segmented(col.row(26), &.{ "Perceptual", "Relative" }, @backingInt(now.intent))) |i| {
                a.keepPaper();
                a.proof.paper.intent = @fromBackingInt(@intCast(i));
                a.savePapers();
            }
            col.y += 6;
        }
        const boxes = Column.cells(col.row(20), 2);
        if (u.checkbox(boxes[0], "Paper white", a.proof.white)) {
            a.proof.white = !a.proof.white;
            a.savePapers();
        }
        if (u.checkbox(boxes[1], "Warnings", a.proof.warnings)) {
            a.proof.warnings = !a.proof.warnings;
            a.savePapers();
        }
        col.y += 6;
        const made_for = if (d.versions.items[d.current].paper) |*p| p.same(&now) else false;
        if (u.button(col.row(24), "New version for this paper", .{ .enabled = !made_for })) a.command(c.FC_CMD_PAPER_VERSION);
    }

    /// Film or digital, and in color or not: only what the file can be.
    fn modeButtons(a: *App, top: *Column, d: *const Document) void {
        const u = &a.ui;
        const now = modes.of(if (a.switching) |t| t.to else d.edit.medium);
        const in_color = now.channels == .three;
        const origins = d.allows(.digital);
        const colors = d.allows(.color_film);
        if (!origins and !colors) return;
        const row = top.row(26);
        const both = origins and colors;
        const middle = row.x0 + @round((row.width() - 8) * 0.42);
        if (origins) {
            const at: Rect = .{ .x0 = row.x0, .y0 = row.y0, .x1 = if (both) middle else row.x1, .y1 = row.y1 };
            if (u.segmented(at, &.{ "Film", "Digital" }, @intFromBool(!now.film))) |i| a.setMedium(modes.find(i == 0, in_color));
        }
        if (colors) {
            const at: Rect = .{ .x0 = if (both) middle + 8 else row.x0, .y0 = row.y0, .x1 = row.x1, .y1 = row.y1 };
            if (u.segmented(at, &.{ "Monochrome", "Color" }, @intFromBool(in_color))) |i| a.setMedium(modes.find(now.film, i == 1));
        }
        top.y += 8;
    }

    const heading_h = 36;

    /// Click to collapse or expand, drag to reorder.
    fn setMedium(a: *App, to: document.Medium) void {
        const d = a.doc orelse return;
        if (a.switching == null and d.edit.medium == to) return;
        // Script runs have nobody to show the progress to.
        if (!a.gradual) return a.setMediumNow(to);
        a.switching = .{ .to = to };
        c.fc_request_redraw_in(0);
    }

    /// First show the progress, then prepare, then switch, each before a redraw.
    fn stepSwitch(a: *App) void {
        const t = if (a.switching) |*t| t else return;
        const d = a.doc orelse {
            a.switching = null;
            return;
        };
        c.fc_request_redraw_in(0);
        const prepared = t.prepared orelse {
            t.prepared = false;
            return;
        };
        if (!prepared) {
            d.prepare(t.to);
            t.prepared = true;
            return;
        }
        const to = t.to;
        a.switching = null;
        a.setMediumNow(to);
        a.commit();
    }

    fn setMediumNow(a: *App, to: document.Medium) void {
        const d = a.doc.?;
        if (d.edit.medium == to) return;
        // Tools that are going away, or mean something else.
        switch (a.tool) {
            .pick_base, .pick_white, .pick_wb, .chart => a.setTool(.view),
            else => {},
        }
        if (modes.of(to).channels == .three) {
            a.setTool(.view);
            a.mask = null;
        }
        const frame = d.edit.geometry;
        d.setMedium(&d.edit, to);
        a.afterReplacing(frame);
    }

    fn heading(a: *App, col: *Column, s: Section, d: *Document) void {
        const u = &a.ui;
        const r = col.row(heading_h);
        const is_open = !a.panels.collapsed.contains(s);
        const spots = headingSpots(r);
        const handle = spots.handle;
        a.eyeButton(spots.eye, .{ .section = s }, theme.panel);
        if (a.resetButton(spots.reset, s, d)) a.resetTool(s);
        u.tell(handle, tips.about(s, d.edit.medium), "");
        u.note(.{ .kind = .section, .name = s.titleFor(d.edit.medium), .at = handle, .on = is_open });
        const who = ui_mod.id("section") +% @as(u64, @backingInt(s));
        if (u.grab(handle, who)) {
            a.held_section = s;
            a.moving_section = false;
            a.drag_mouse = u.mouse;
        }
        if (a.held_section == s and u.active == who) {
            if (@abs(u.mouse.y - a.drag_mouse.y) > 5) a.moving_section = true;
            if (u.in.released and !a.moving_section) {
                a.panels.collapsed.toggle(s);
                a.held_section = null;
                a.savePanels();
            }
        }
        const moving = a.held_section == s and a.moving_section;
        const hot = u.hot(handle, who);
        a.headingLook(r, s.titleFor(d.edit.medium), .{
            .open = is_open,
            .hot = hot,
            .ink = if (moving or a.hidden.contains(s)) theme.faint else theme.text,
            .dot = settings.differs(s, &d.edit, d.origin()),
        });
    }

    /// Where the buttons of a heading are, and what is left to click.
    fn headingSpots(r: Rect) struct { handle: Rect, reset: Rect, eye: Rect } {
        const eye = rect(r.x1 - 24, r.y0 + 7, 24, 22);
        const reset = rect(eye.x0 - 24, eye.y0, 24, 22);
        return .{ .handle = .{ .x0 = r.x0, .y0 = r.y0, .x1 = reset.x0 - 4, .y1 = r.y1 }, .reset = reset, .eye = eye };
    }

    fn headingLook(a: *App, r: Rect, title: []const u8, look: struct { open: bool, hot: bool, ink: ui_mod.Color, dot: bool }) void {
        const u = &a.ui;
        const x = r.x0 + 4;
        const y = (r.y0 + r.y1) / 2;
        const arrow = if (look.hot) theme.text else theme.dim;
        if (look.open) {
            u.line(.{ .x = x - 3.5, .y = y - 2 }, .{ .x = x, .y = y + 2 }, arrow, 1.5);
            u.line(.{ .x = x, .y = y + 2 }, .{ .x = x + 3.5, .y = y - 2 }, arrow, 1.5);
        } else {
            u.line(.{ .x = x - 2, .y = y - 3.5 }, .{ .x = x + 2, .y = y }, arrow, 1.5);
            u.line(.{ .x = x + 2, .y = y }, .{ .x = x - 2, .y = y + 3.5 }, arrow, 1.5);
        }
        var label = r;
        label.x0 += 16;
        u.label(label, title, .strong, look.ink, .left);
        // A collapsed section still says that it changes the picture.
        if (!look.open and look.dot) u.box(rect(headingSpots(r).reset.x0 - 12, y - 3, 6, 6), theme.accent, 3);
    }

    /// Faint while there is nothing to set back.
    fn resetButton(a: *App, r: Rect, s: Section, d: *const Document) bool {
        const enabled = settings.differs(s, &d.edit, &d.withReset(s));
        return a.resetMark(r, ui_mod.id("reset") +% @as(u64, @backingInt(s)), tips.reset(s, d.edit.medium), enabled);
    }

    fn resetMark(a: *App, r: Rect, who: ui_mod.Id, tip: ui_mod.Tip, enabled: bool) bool {
        const u = &a.ui;
        u.tell(r, tip.text, tip.keys);
        u.note(.{ .kind = .button, .name = tip.name, .at = r, .enabled = enabled });
        const over = enabled and u.hot(r, who);
        // Taken even if there is nothing to do, so as not to press what is behind.
        _ = u.grab(r, who);
        u.label(r, "↺", .strong, if (!enabled) theme.line else if (over) theme.text else theme.dim, .center);
        return over and u.active == who and u.in.released;
    }

    /// Set a tool back to how it was before anything was done with it.
    fn resetTool(a: *App, s: Section) void {
        const d = a.doc orelse return;
        switch (s) {
            // Levels that were measured in this light are measured again.
            .flat => return a.useFlat(d.origin().flat),
            .perspective => {
                a.guide_count = 0;
                return a.setTilt(.{});
            },
            .source => if (a.tool == .pick_wb or a.tool == .chart) a.setTool(.view),
            .curve => a.curve_point = null,
            .heal => a.selectHeal(null),
            .masks => {
                if (a.onMask()) a.setTool(.view);
                a.mask = null;
                a.renaming = null;
            },
            else => {},
        }
        d.edit = d.withReset(s);
    }

    /// Click to leave a tool or mask out of the picture, or hold to do so for a moment.
    fn eyeButton(a: *App, r: Rect, eye: Eye, behind: ui_mod.Color) void {
        const u = &a.ui;
        const who = switch (eye) {
            .section => |s| ui_mod.id("eye") +% @as(u64, @backingInt(s)),
            .mask => |i| ui_mod.id("mask eye") +% i,
            .mask_tool => |k| ui_mod.id("mask tool eye") +% @backingInt(k.tool),
            .look => |l| ui_mod.id("look eye") +% @backingInt(l),
        };
        u.tell(r, tips.eye, "");
        u.note(.{ .kind = .button, .name = "Eye", .at = r, .on = !a.isHidden(eye) });
        if (u.grab(r, who)) {
            const was = a.isHidden(eye);
            a.setHidden(eye, !was);
            a.held_eye = .{ .of = eye, .was_hidden = was, .since = a.event_at };
        }
        const off = a.isHidden(eye);
        const ink = if (u.hot(r, who)) theme.text else if (off) theme.faint else theme.dim;
        const m = r.center();
        const half = 6.5;
        const steps = 8;
        var last: Vec = .{ .x = m.x - half, .y = 0 };
        for (1..steps + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / steps * 2 - 1;
            const next: Vec = .{ .x = m.x + half * t, .y = 4 * (1 - t * t) };
            for ([_]f32{ -1, 1 }) |side| u.line(.{ .x = last.x, .y = m.y + side * last.y }, .{ .x = next.x, .y = m.y + side * next.y }, ink, 1.2);
            last = next;
        }
        u.box(rect(m.x - 1.75, m.y - 1.75, 3.5, 3.5), ink, 1.75);
        if (off) {
            u.line(.{ .x = m.x - 5, .y = m.y + 5.5 }, .{ .x = m.x + 5, .y = m.y - 5.5 }, behind, 4);
            u.line(.{ .x = m.x - 5, .y = m.y + 5.5 }, .{ .x = m.x + 5, .y = m.y - 5.5 }, ink, 1.2);
        }
    }

    /// Show where the held section would go, and put it there on release.
    fn moveSection(a: *App, body: Rect, gaps: *const [panels.count + 1]f32) void {
        const u = &a.ui;
        const s = a.held_section orelse return;
        if (!u.down and !u.in.released) a.held_section = null;
        if (!a.moving_section) return;
        u.cursor = c.FC_CURSOR_GRAB;
        // Keep going when held near the top or bottom of a panel that scrolls.
        const edge = 30;
        if (u.in.delta.y != 0) {
            if (u.mouse.y < body.y0 + edge) a.inspector_scroll -= 12;
            if (u.mouse.y > body.y1 - edge) a.inspector_scroll += 12;
        }
        var gap: usize = 0;
        for (gaps, 0..) |y, i| if (@abs(y - u.mouse.y) < @abs(gaps[gap] - u.mouse.y)) {
            gap = i;
        };
        if (u.in.released) {
            a.panels.move(s, gap);
            a.held_section = null;
            a.savePanels();
            return;
        }
        const y = std.math.clamp(gaps[gap] - 1, body.y0 + 1, body.y1 - 3);
        u.box(rect(body.x0 + 8, y - 1, body.width() - 16, 3), theme.accent, 1.5);
        const tag = rect(body.x0 + 14, u.mouse.y - 14, body.width() - 28, 28);
        u.box(tag, theme.control_hot, 5);
        u.label(.{ .x0 = tag.x0 + 16, .y0 = tag.y0, .x1 = tag.x1, .y1 = tag.y1 }, s.titleFor(if (a.doc) |d| d.edit.medium else .film), .strong, theme.text, .left);
    }

    fn savePanels(a: *App) void {
        var buf: [256]u8 = undefined;
        c.fc_set_setting("panels", a.panels.format(&buf).ptr);
    }

    fn sourceSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const s = &d.edit.source;
        if (d.source.info.mono and modes.of(d.edit.medium).channels == .one) return u.label(col.row(18), if (d.source.info.finished) (if (d.source.info.rgb) "A TIFF in color. Its colors are mixed." else "A TIFF in greyscale. Nothing to convert.") else if (d.source.info.rgb) (if (d.source.info.scanner) "Scanned in color. The colors are averaged." else "Already demosaiced. The colors are averaged.") else if (d.source.info.scanner) "Scanned in greyscale. Nothing to convert." else "Monochrome sensor. Nothing to convert.", .body, theme.dim, .left);
        const mode = modes.of(d.edit.medium);
        const monochrome = mode.monochrome;
        defer a.demosaicRow(col, d);
        if (mode.light == .kelvin) a.processRow(col, d);
        if (mode.light == .filters) {
            const f = &d.edit.filtration;
            const start = d.edit.colors.filters;
            _ = u.slider(col.row(24), "Cyan", &f.cyan, dials.filter(start.cyan));
            _ = u.slider(col.row(24), "Magenta", &f.magenta, dials.filter(start.magenta));
            _ = u.slider(col.row(24), "Yellow", &f.yellow, dials.filter(start.yellow));
            _ = u.slider(col.row(24), "Density", &f.density, dials.filter(start.density));
            return;
        }
        if (monochrome) if (u.segmented(col.row(26), &.{ "Every photosite", "Channel mix" }, @backingInt(s.mode))) |i| {
            s.mode = @fromBackingInt(@intCast(i));
            if (s.mode == .neutral and a.tool == .pick_wb) a.tool = .view;
        };
        if (monochrome) col.y += 6;
        if (s.mode == .neutral) {
            var buf: [96]u8 = undefined;
            const t = std.fmt.bufPrint(&buf, "No demosaic. Measured gain: R ×{d:.2}, B ×{d:.2}", .{ d.source.gain_r, d.source.gain_b }) catch "";
            u.label(col.row(18), t, .body, theme.dim, .left);
        } else {
            const b = Column.cells(col.row(24), 3);
            if (u.button(b[0], "Pick neutral", .{ .on = a.tool == .pick_wb })) a.setTool(.pick_wb);
            // Of film, which has no colors of its own.
            if (monochrome and u.button(b[1], "Measured", .{})) {
                s.wb_r = d.source.gain_r;
                s.wb_b = d.source.gain_b;
            }
            if (mode.light == .kelvin and !kelvins.isMeasured(&d.source.info)) {
                if (u.button(b[1], "Daylight", .{})) s.wb_r, s.wb_b = kelvins.startOf(&d.source.info);
            } else if (u.button(b[if (monochrome) 2 else 1], "As shot", .{})) {
                s.wb_r = d.source.info.as_shot[0];
                s.wb_b = d.source.info.as_shot[2];
            }
            col.y += 4;
            if (mode.light == .kelvin) return a.kelvin(col, d);
            _ = u.slider(col.row(24), "WB red", &s.wb_r, .{ .min = 0.3, .max = 6, .default = d.origin().source.wb_r });
            _ = u.slider(col.row(24), "WB blue", &s.wb_b, .{ .min = 0.3, .max = 6, .default = d.origin().source.wb_b });
            const defaults: mono.Settings = .{};
            inline for (.{ "Red mix", "Green mix", "Blue mix" }, 0..) |name, i| {
                _ = u.slider(col.row(24), name, &s.mix[i], .{ .min = 0, .max = 1, .default = defaults.mix[i], .scale = 100, .decimals = 0, .unit = "%" });
            }
        }
    }

    /// Only for pictures that were edited before there was a better one.
    fn demosaicRow(a: *App, col: *Column, d: *Document) void {
        const s = &d.edit.source;
        if (d.source.info.mono or s.demosaic == mono.Demosaic.newest) return;
        if (modes.of(d.edit.medium).channels == .one and s.mode == .neutral) return;
        col.y += 6;
        const at = col.row(24);
        a.ui.explain(at, "Update demosaic");
        if (a.ui.button(at, "Update demosaic", .{})) s.demosaic = .newest;
    }

    /// Another way to show and set the strengths of red and blue.
    fn kelvin(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const s = &d.edit.source;
        const camera: kelvins.Camera = .of(&d.source.info);
        const first = d.origin().source;
        const start = kelvins.lightOf(&camera, .{ first.wb_r, first.wb_b });
        // Some strong tints look like another light. While one is dialled in, what was
        // dialled counts, or the sliders would jump.
        const gains = [2]f32{ s.wb_r, s.wb_b };
        var now = if (a.dialled) |x| (if (std.meta.eql(x.gains, gains) and std.meta.eql(x.camera, camera)) x.light else kelvins.lightOf(&camera, gains)) else kelvins.lightOf(&camera, gains);
        const warmer = u.slider(col.row(24), "Temp", &now.kelvin, .{ .min = 2000, .max = 12000, .default = start.kelvin, .decimals = 0, .unit = " K" });
        const pinker = u.slider(col.row(24), "Tint", &now.tint, .{ .min = -150, .max = 150, .default = start.tint, .decimals = 0, .signed = true });
        if (!warmer and !pinker) return;
        // Exactly, or there would still be something to reset.
        s.wb_r, s.wb_b = if (std.meta.eql(now, start)) .{ first.wb_r, first.wb_b } else kelvins.gainsOf(&camera, now);
        a.dialled = .{ .gains = .{ s.wb_r, s.wb_b }, .camera = camera, .light = now };
    }

    fn flatSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const s = d.edit.flat;
        const toggle = u.checkbox(col.row(22), "Even out the light", s.enabled);
        col.y += 6;
        const chooser = col.row(24);
        if (toggle) {
            if (s.light.text.len > 0) {
                var new = s;
                new.enabled = !s.enabled;
                a.useFlat(new);
            } else a.showFlatMenu(d, chooser);
        }
        const name = if (a.measuring != null) "Measuring the light…" //
            else if (s.path.len > 0) std.fs.path.basename(s.path.slice()) //
            else "Choose a picture of the light";
        var short: [256]u8 = undefined;
        var buf: [264]u8 = undefined;
        const title = std.fmt.bufPrint(&buf, "{s} ▾", .{u.shortened(&short, .body, name, chooser.width() - 34)}) catch "Choose ▾";
        u.explain(chooser, "Picture");
        if (u.button(chooser, title, .{ .enabled = a.measuring == null })) a.showFlatMenu(d, chooser);
        col.y += 2;
        if (!s.enabled) return;
        const info = &d.source.info;
        const same_size = s.width == info.width and s.height == info.height;
        const other_opening = s.aperture > 0 and info.aperture > 0 and @abs(@log2(s.aperture / info.aperture)) > 0.1;
        const note: []const u8 = if (!same_size) "Made with another camera" //
            else if (!std.mem.eql(u8, s.lens.slice(), std.mem.sliceTo(&info.lens, 0))) "Made with another lens" //
            else if (s.film) "Made through clear film, whose dust doesn’t count" //
            else if (other_opening) std.fmt.bufPrint(&buf, "Made at f/{d:.1}, but this scan at f/{d:.1}", .{ s.aperture, info.aperture }) catch "" //
            else "";
        if (note.len > 0) u.label(col.row(20), note, .body, theme.dim, .left);
        // Dust is elsewhere on another sensor.
        if (same_size and u.checkbox(col.row(22), "Remove shadows of dust", s.spots)) {
            var new = s;
            new.spots = !s.spots;
            a.useFlat(new);
        }
    }

    fn lensSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const s = &d.edit.lens;
        const toggle = u.checkbox(col.row(22), "Use a lens profile", s.enabled);
        col.y += 6;
        const chooser = col.row(24);
        if (toggle) {
            if (s.enabled) s.enabled = false //
            else if (s.path.len > 0) s.enabled = true //
            else if (a.lens_match) |m| a.useProfile(m.path) //
            else a.showLensMenu(.scan, chooser);
        }
        var label: [256]u8 = undefined;
        const name = if (s.path.len > 0) library.label(&label, s.name.slice()) //
            else if (a.lens_match) |m| library.label(&label, m.title()) //
            else if (a.scanner != null) "Looking for lens profiles…" //
            else "Choose a lens profile";
        var short: [256]u8 = undefined;
        var title: [264]u8 = undefined;
        const button_text = std.fmt.bufPrint(&title, "{s} ▾", .{u.shortened(&short, .body, name, chooser.width() - 34)}) catch "Choose ▾";
        u.explain(chooser, "Profile");
        if (u.button(chooser, button_text, .{ .enabled = a.library != null })) a.showLensMenu(.scan, chooser);
        col.y += 2;
        const info = &d.source.info;
        const lens = std.mem.sliceTo(&info.lens, 0);
        const missing = s.enabled and a.profileAt(.scan, s.path.slice()) == null;
        const note: []const u8 = if (missing) "Profile file not found. Using the saved values." //
            else if (lens.len == 0) "The file does not name its lens" //
            else if (a.lens_match == null and s.path.len == 0 and a.library != null and a.scanner == null) "No profile matches the lens in the file" //
            else "";
        if (note.len > 0) u.label(col.row(20), note, .body, theme.dim, .left);
        if (s.enabled) {
            const k = &s.coefficients;
            const strength: Ui.Slider = .{ .min = 0, .max = 2, .default = 1, .scale = 100, .decimals = 0, .unit = "%" };
            _ = u.slider(col.row(24), "Profile shape", &s.distortion, strength);
            if (k.has_vignette and !d.edit.isEven()) _ = u.slider(col.row(24), "Profile light", &s.vignetting, strength);
            if (a.profileAt(.scan, s.path.slice())) |p| {
                const range = p.distances();
                if (range[1] > range[0]) {
                    // Even steps in dioptres, like a focusing ring.
                    var power = if (s.distance > 0) 1 / s.distance else 0;
                    var buf: [32]u8 = undefined;
                    const text = if (power < 0.01) "∞" else std.fmt.bufPrint(&buf, "{d:.2} m", .{1 / power}) catch "";
                    if (u.slider(col.row(24), "Focused at", &power, .{ .min = 1 / range[1], .max = 1 / range[0], .default = 1 / (if (modes.of(d.edit.medium).focus == .nearest) range[0] else range[1]), .text = text })) {
                        s.distance = if (power < 0.01) 0 else 1 / power;
                        s.coefficients = lens_default.resolve(p, &d.source.info, s.distance);
                    }
                }
            }
            if (k.has_ca and !d.source.info.mono and u.checkbox(col.row(22), "Align red and blue photosites", s.ca)) s.ca = !s.ca;
        }
        a.edgeSliders(col, d);
        if (modes.of(d.edit.medium).shifts and (s.enabled or s.manual.amount != 0 or s.isShifted())) {
            const info_diagonal = d.source.info.sensor_diagonal;
            const diagonal: f32 = if (info_diagonal > 0) info_diagonal else correction.full_frame;
            if (a.centreSliders(col, &d.edit.geometry, &s.offset, @round(diagonal / 2))) s.measure(info_diagonal);
            if (info_diagonal <= 0 and s.isShifted()) u.label(col.row(20), "Sensor size unknown, taken for 36 × 24 mm", .body, theme.dim, .left);
        }
    }

    /// Vignetting of the lens next to the sensor, by hand.
    fn edgeSliders(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const s = &d.edit.lens;
        const m = &s.manual;
        if (d.edit.isEven()) {
            if (s.enabled and s.coefficients.has_vignette) u.label(col.row(20), "The flat field takes care of vignetting", .body, theme.dim, .left);
            // One that is set still works, so it has to be seen.
            if (m.amount == 0) return;
        }
        const defaults: correction.Falloff = .{};
        _ = u.slider(col.row(24), "Vignetting", &m.amount, .{ .min = -2, .max = 2, .default = 0, .signed = true });
        if (m.amount != 0) _ = u.slider(col.row(24), "Midpoint", &m.midpoint, .{ .min = 0, .max = 0.9, .default = defaults.midpoint, .scale = 100, .decimals = 0, .unit = "%", .salt = 1 });
    }

    fn originalSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const o = &d.edit.original;
        if (u.checkbox(col.row(22), "Correct the lens that exposed the film", o.enabled)) {
            if (o.enabled) o.enabled = false else a.useOriginal(d);
        }
        if (!o.enabled) return;
        col.y += 6;
        const chooser = col.row(24);
        var short: [256]u8 = undefined;
        var title: [264]u8 = undefined;
        var label: [256]u8 = undefined;
        const name = if (o.path.len > 0) library.label(&label, o.name.slice()) else "No profile";
        u.explain(chooser, "Profile");
        if (u.button(chooser, std.fmt.bufPrint(&title, "{s} ▾", .{u.shortened(&short, .body, name, chooser.width() - 34)}) catch "Choose ▾", .{ .enabled = a.library != null })) a.showLensMenu(.original, chooser);
        col.y += 6;
        const pair = Column.cells(col.row(24), 2);
        const format = std.fmt.bufPrint(&title, "Film: {s} ▾", .{o.actualFormat().title()}) catch "Film ▾";
        u.explain(pair[0], "Film");
        if (u.button(pair[0], format, .{})) a.showFormatMenu(pair[0]);
        if (u.button(pair[1], "Find Frame", .{})) d.settleOriginal(a.io, &d.edit, true);
        col.y += 2;
        u.label(col.row(20), switch (o.film.found) {
            .frame => "Centred on the exposed frame",
            .holder => "Centred on the opening of the holder",
            .nothing => "No film edges found, centred on the scan",
        }, .body, theme.dim, .left);

        if (o.path.len > 0) {
            const missing = a.profileAt(.original, o.path.slice()) == null;
            const note = if (missing) "Profile file not found. Using the saved values." //
                else if (d.edit.info.focal == 0 or d.edit.info.aperture == 0) "Uses focal length and aperture in Metadata" else "";
            if (note.len > 0) u.label(col.row(20), note, .body, theme.dim, .left);
            const strength: Ui.Slider = .{ .min = 0, .max = 2, .default = 1, .scale = 100, .decimals = 0, .unit = "%", .salt = 1 };
            _ = u.slider(col.row(24), "Profile shape", &o.distortion, strength);
            if (o.coefficients.has_vignette) _ = u.slider(col.row(24), "Profile light", &o.vignetting, strength);
            if (a.profileAt(.original, o.path.slice())) |p| {
                const range = p.distances();
                if (range[1] > range[0]) {
                    var power = if (o.distance > 0) 1 / o.distance else 0;
                    var buf: [32]u8 = undefined;
                    const text = if (power < 0.01) "∞" else std.fmt.bufPrint(&buf, "{d:.2} m", .{1 / power}) catch "";
                    if (u.slider(col.row(24), "Focused at", &power, .{ .min = 1 / range[1], .max = 1 / range[0], .default = 1 / range[1], .text = text, .salt = 1 })) {
                        o.distance = if (power < 0.01) 0 else 1 / power;
                        o.coefficients = lens_default.resolveOriginal(p, o, &d.edit.info);
                    }
                }
            }
        }
        if (u.button(col.row(24), "Find Distortion", .{})) a.autoBend();
        col.y += 2;
        _ = u.slider(col.row(24), "Distortion", &o.bend, .{ .min = -0.15, .max = 0.15, .default = 0, .scale = 100, .decimals = 1, .signed = true, .unit = "%", .salt = 1 });
        _ = u.slider(col.row(24), "Vignetting", &o.edges, .{ .min = -3, .max = 3, .default = 0, .signed = true, .salt = 1 });

        _ = a.centreSliders(col, &d.edit.geometry, &o.offset, 0.25 * o.actualFormat().size()[0]);
        if (u.hovering(pair[1])) a.show_axis = true;
    }

    /// Where the centre of a lens is, in millimetres from the middle. Returns
    /// whether it was moved.
    fn centreSliders(a: *App, col: *Column, geometry: *const geo.Geometry, offset: *[2]f32, limit: f32) bool {
        const u = &a.ui;
        // The way it looks on screen, whichever way round the picture is.
        var g = geometry.*;
        g.angle = 0;
        g.perspective = .{};
        var on_screen = g.toFrame(.{ .x = g.src_w / 2 + offset[0], .y = g.src_h / 2 + offset[1] });
        const shift: Ui.Slider = .{ .min = -limit, .max = limit, .default = 0, .decimals = 1, .signed = true, .unit = " mm" };
        const first = col.row(24);
        const second = col.row(24);
        const moved_x = u.slider(first, "Centre X", &on_screen.x, shift);
        const moved_y = u.slider(second, "Centre Y", &on_screen.y, shift);
        if (moved_x or moved_y) {
            const p = g.toSource(on_screen);
            offset.* = .{ p.x - g.src_w / 2, p.y - g.src_h / 2 };
        }
        a.show_axis = u.hovering(first) or u.hovering(second) or u.active == ui_mod.id("Centre X") or u.active == ui_mod.id("Centre Y");
        return moved_x or moved_y;
    }

    /// Turn the correction of the taking lens on, if it isn't.
    fn useOriginal(a: *App, d: *Document) void {
        const o = &d.edit.original;
        if (o.enabled) return;
        o.enabled = true;
        if (o.path.len == 0) if (a.originalMatch(d)) |m| a.useOriginalProfile(m.path);
        d.settleOriginal(a.io, &d.edit, false);
    }

    fn showFormatMenu(a: *App, at: Rect) void {
        const d = a.doc orelse return;
        var items: [std.enums.values(Format).len]c.FcMenuItem = undefined;
        for (std.enums.values(Format), &items) |f, *item| item.* = .{
            .title = f.title().ptr,
            .value = @tagName(f).ptr,
            .command = c.FC_CMD_ORIGINAL_FORMAT,
            .checked = d.edit.original.format == f,
        };
        c.fc_popup_menu(&items, items.len, at.x0, at.y1 + 4);
    }

    /// The exposed frame, and where the axis of its lens went through it.
    fn drawAxis(a: *App) void {
        const d = a.doc orelse return;
        if (!(a.show_axis or a.keep_axis)) return;
        const u = &a.ui;
        const w = d.edit.geometry.src_w;
        const h = d.edit.geometry.src_h;
        const e = a.shown(d);
        if (modes.of(e.medium).shifts) return a.drawCross(e.nearLens().axis(w, h));
        const o = &e.original;
        if (!o.enabled or !modes.of(e.medium).has(.original)) return;
        const film = if (o.isPlaced()) o.film else @TypeOf(o.film).whole(w, h);
        const corners = [4][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } };
        var at: [4]Vec = undefined;
        for (corners, &at) |k, *p| p.* = a.sourceToScreen(.{ .x = film.center[0] + k[0] * film.size[0] / 2, .y = film.center[1] + k[1] * film.size[1] / 2 });
        for (at, 0..) |p, i| u.line(p, at[(i + 1) % 4], theme.accent, 1);
        a.drawCross(o.axis(w, h));
    }

    /// Where the axis of a lens was, in source pixels.
    fn drawCross(a: *App, at: Vec) void {
        const u = &a.ui;
        const p = a.sourceToScreen(at);
        for ([_]struct { f32, ui_mod.Color }{ .{ 3, .{ 0, 0, 0, 0.6 } }, .{ 1.2, theme.accent } }) |s| {
            u.line(.{ .x = p.x - 14, .y = p.y }, .{ .x = p.x + 14, .y = p.y }, s[1], s[0]);
            u.line(.{ .x = p.x, .y = p.y - 14 }, .{ .x = p.x, .y = p.y + 14 }, s[1], s[0]);
        }
    }

    fn vignetteSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const v = &d.edit.vignette;
        const defaults: Vignette = .{};
        const part: Ui.Slider = .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0, .unit = "%", .salt = 3 };
        _ = u.slider(col.row(24), "Edges", &v.edges, .{ .min = -3, .max = 3, .default = 0, .signed = true });
        _ = u.slider(col.row(24), "Midpoint", &v.midpoint, with(part, defaults.midpoint));
        _ = u.slider(col.row(24), "Roundness", &v.roundness, with(part, defaults.roundness));
        _ = u.slider(col.row(24), "Feather", &v.feather, with(part, defaults.feather));
    }
    fn with(slider: Ui.Slider, default: f32) Ui.Slider {
        var out = slider;
        out.default = default;
        return out;
    }

    fn hdrSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const s = &d.edit.hdr;
        const usual: hdr.Settings = .starting;
        if (u.checkbox(col.row(20), "Enable HDR", s.enabled)) s.enabled = !s.enabled;
        if (!s.enabled) return;
        col.y += 4;
        const part: Ui.Slider = .{ .min = 0, .max = 1, .default = usual.smooth, .scale = 100, .decimals = 0, .unit = "%", .salt = 4 };
        _ = u.slider(col.row(24), "Above white", &s.stops, .{ .min = 0, .max = 3, .default = usual.stops, .decimals = 1, .unit = " EV" });
        // Digital color goes by the grade, which begins to make room for what is above white
        // where *Roll-off* does.
        const by_grade = d.edit.medium == .color_digital;
        if (!by_grade) _ = u.slider(col.row(24), "Start", &s.start, .{ .min = 0.5, .max = 0.98, .default = usual.start, .scale = 100, .decimals = 0, .unit = "%" });
        const negative = d.edit.tone.invert;
        if (d.edit.medium == .color_film) _ = u.slider(col.row(24), "Highlight color", if (negative) &s.color else &s.slide_color, .{ .min = 0, .max = 1, .default = if (negative) usual.color else usual.slide_color, .scale = 100, .decimals = 0, .unit = "%", .salt = 5 });
        if (!by_grade) _ = u.slider(col.row(24), "Smooth grain", &s.smooth, part);
        _ = u.slider(col.row(24), "Dim shadows", &s.dim, .{ .min = 0, .max = 2, .default = usual.dim, .decimals = 1, .unit = " EV" });
        var best: f32 = 1;
        const now = @log2(c.fc_hdr_room(&best));
        var buf: [96]u8 = undefined;
        const says: []const u8 = if (a.printed() != null)
            "Not shown while proofing"
        else if (a.marks != .none)
            "Not shown with clipping or zones"
        else if (best < 1.05)
            "This screen can’t show HDR"
        else if (inColor(d) and !a.goes_above)
            (if (by_grade) "Nothing is above white · raise Exposure or Gain" else "Nothing is as light as Start")
        else if (now < @min(s.stops, @log2(best)) - 0.05)
            std.fmt.bufPrint(&buf, "Room for {d:.1} EV · more on a dimmer screen", .{now}) catch ""
        else
            std.fmt.bufPrint(&buf, "The screen has room for {d:.1} EV", .{now}) catch "";
        u.label(col.row(20), says, .body, theme.dim, .left);
        u.label(col.row(20), "JPEG exports have it too, JPEG XL if asked", .body, theme.dim, .left);
    }

    fn filmSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const t = &d.edit.tone;
        if (modes.of(d.edit.medium).polarity) {
            if (u.segmented(col.row(26), &.{ "Negative", "Positive" }, if (t.invert) 0 else 1)) |i| a.setInvert(i == 0);
            col.y += 8;
        }
        const b = Column.cells(col.row(24), 3);
        if (u.button(b[0], "Auto", .{})) d.autoLevels() catch {};
        const each = modes.of(d.edit.medium).levels == .each;
        if (u.button(b[1], if (t.invert) "Pick base" else "Pick white", .{ .on = a.tool == .pick_base })) a.setTool(.pick_base);
        if ((t.invert or each) and u.button(b[2], if (t.invert) "Pick highlight" else "Pick black", .{ .on = a.tool == .pick_white })) a.setTool(.pick_white);
        col.y += 4;
        if (each) {
            const m = &d.edit.colors;
            if (!m.measured) return;
            const first = &d.origin().colors;
            var base = m.base();
            var range = m.range();
            const based = u.slider(col.row(24), if (t.invert) "Film base" else "White point", &base, dials.densityOfColors(first.base()));
            if (based) m.setBase(base);
            const ranged = u.slider(col.row(24), "Range", &range, dials.range(first.range()));
            if (ranged) m.setRange(range);
            // Exactly, or there would still be something to reset.
            if ((based or ranged) and d.origin().tone.invert == t.invert and m.isNear(first)) m.* = first.*;
            return;
        }
        const start = d.origin().tone;
        // Shown as density, so a larger number is darker film.
        var density = -t.base;
        if (u.slider(col.row(24), if (t.invert) "Film base" else "White point", &density, dials.density(start.base))) t.base = -density;
        if (t.invert) _ = u.slider(col.row(24), "Range", &t.range, dials.range(start.range));
    }

    fn frameSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const g = &d.edit.geometry;
        const film = modes.of(d.edit.medium).film;
        if (film) {
            if (u.checkbox(col.row(22), "Emulsion side faces the camera", g.mirror)) g.flipHorizontal();
            col.y += 6;
        }
        const b = Column.cells(col.row(24), 4);
        if (u.button(b[0], "Flip H", .{})) g.flipHorizontal();
        if (u.button(b[1], "Flip V", .{})) g.flipVertical();
        if (u.button(b[2], "↺ 90°", .{})) g.rotateCounterClockwise();
        if (u.button(b[3], "↻ 90°", .{})) g.rotateClockwise();
        col.y += 6;
        const e = Column.cells(col.row(24), 2);
        if (u.button(e[0], if (a.tool == .crop) "Done" else "Crop", .{ .on = a.tool == .crop })) a.command(c.FC_CMD_CROP);
        if (film and u.button(e[1], "Crop to film", .{})) {
            d.cropToFilm() catch {};
            a.aspect_of = null; // select its ratio, even if nothing moved
        }
        if (a.tool == .crop) {
            a.followAspect();
            col.y += 6;
            const chips = Column.cells(col.row(24), aspects.len);
            for (aspects, chips, 0..) |aspect, r, i| {
                if (u.button(r, aspect.name, .{ .on = a.aspect == i })) a.chooseAspect(i);
            }
        }
        col.y += 6;
        if (u.button(col.row(24), "Straighten by line", .{ .on = a.leveling })) {
            const on = !a.leveling;
            if (a.tool != .crop) a.setTool(.crop);
            a.leveling = on;
        }
        col.y += 4;
        const row = col.row(24);
        if (u.in.pressed and u.hovering(row)) a.drag_rect = g.crop;
        var angle = g.angle;
        if (u.slider(row, "Straighten", &angle, dials.straighten)) g.straighten(angle, a.drag_rect);
        const closer = col.row(24);
        if (u.in.pressed and u.hovering(closer)) a.punch_from = g.*;
        var punch = g.punch;
        if (u.slider(closer, "Punch in", &punch, dials.punch)) g.punchIn(punch, a.punch_from);
    }

    fn perspectiveSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const choices = [_]struct { []const u8, perspective.Mode }{ .{ "Auto", .auto }, .{ "Level", .level }, .{ "Vertical", .vertical }, .{ "Full", .full } };
        for (Column.cells(col.row(24), choices.len), choices) |r, m| if (u.button(r, m[0], .{})) a.autoTilt(m[1]);
        col.y += 6;
        if (u.button(col.row(24), if (a.tool == .guide) "Done" else "Guided", .{ .on = a.tool == .guide })) a.setTool(if (a.tool == .guide) .view else .guide);
        col.y += 4;
        const top = col.y;
        const degrees = dials.tilt;
        var p = d.edit.geometry.perspective;
        const tilt = col.row(24);
        u.explain(tilt, "Vertical tilt"); // there is a button of that name
        var moved = u.slider(tilt, "Vertical", &p.vertical, degrees);
        moved = u.slider(col.row(24), "Horizontal", &p.horizontal, degrees) or moved;
        moved = u.slider(col.row(24), "Rotate", &p.rotate, .{ .min = -15, .max = 15, .default = 0, .signed = true, .unit = "°" }) or moved;
        moved = u.slider(col.row(24), "Aspect", &p.aspect, .{ .min = -1, .max = 1, .default = 0, .scale = 100, .decimals = 0, .signed = true }) or moved;
        if (moved) a.setTilt(p);
        if (u.in.pressed and u.hovering(.{ .x0 = col.x + 80, .x1 = col.x + col.w, .y0 = top, .y1 = col.y })) a.show_grid = true;
        if (!u.down) a.show_grid = false;
    }

    fn gradeSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const t = &d.edit.tone;
        const pct = dials.part;
        const testing = a.tool == .strip;
        if (u.button(col.row(24), "Test strip", .{ .on = testing })) a.setTool(if (testing) .view else .strip);
        if (testing) {
            col.y += 6;
            const s = &a.strip;
            if (modes.of(d.edit.medium).grades) {
                if (u.segmented(col.row(24), &.{ "Exposures", "Grades" }, @backingInt(s.tests))) |i| s.tests = @fromBackingInt(@intCast(i));
                col.y += 6;
            }
            for (Column.cells(col.row(24), Strip.counts.len), Strip.counts, [_][]const u8{ "5 steps", "7 steps", "9 steps" }) |r, n, name| {
                if (u.button(r, name, .{ .on = s.steps == n })) s.steps = n;
            }
            col.y += 6;
            switch (s.tests) {
                .exposure => for (Column.cells(col.row(24), Strip.sizes.len), Strip.sizes, [_][]const u8{ "1/3 stop", "1/2 stop", "1 stop" }) |r, size, name| {
                    if (u.button(r, name, .{ .on = s.step == size })) s.step = size;
                },
                .grade => for (Column.cells(col.row(24), Strip.grade_sizes.len), Strip.grade_sizes, [_][]const u8{ "1/2 grade", "1 grade" }) |r, size, name| {
                    if (u.button(r, name, .{ .on = s.grade_step == size })) s.grade_step = size;
                },
            }
            col.y += 6;
            const turn = s.turned(a.rectToScreen(a.shown(d).geometry.crop));
            if (u.segmented(col.row(24), &.{ "Vertical", "Horizontal" }, @backingInt(turn))) |i| {
                const to: Strip.Turn = @fromBackingInt(@intCast(i));
                if (to != turn) s.* = s.laid(to);
            }
        }
        col.y += 6;
        _ = u.slider(col.row(24), "Exposure", &t.exposure, dials.exposure);
        _ = u.slider(col.row(24), "Contrast", &t.contrast, pct);
        _ = u.slider(col.row(24), "Pivot", &t.pivot, dials.pivot);
        col.y += 6;
        if (modes.of(d.edit.medium).grades) {
            if (u.segmented(col.row(24), &.{ "One grade", "Split grade" }, @intFromBool(t.printing.split))) |i| {
                if (i == 1 and !t.printing.split) t.printing = .splitLike(t.printing.grade);
                if (i == 0) t.printing.split = false;
            }
            a.printingSliders(col, &t.printing, 0);
            col.y += 6;
        }
        if (modes.of(d.edit.medium).channels == .three) {
            a.colorSliders(col, t, &d.edit.wheels, &d.edit.chroma, 0);
        } else {
            _ = u.slider(col.row(24), "Lift", &t.lift, pct);
            _ = u.slider(col.row(24), "Gamma", &t.gamma, pct);
            _ = u.slider(col.row(24), "Gain", &t.gain, pct);
        }
        col.y += 6;
        _ = u.slider(col.row(24), "Shadows", &t.shadows, pct);
        _ = u.slider(col.row(24), "Highlights", &t.highlights, pct);
        const ends = dials.softEnd(d.edit.medium);
        _ = u.slider(col.row(24), "Toe", &t.toe, ends);
        if (modes.of(d.edit.medium).channels == .three) {
            _ = u.slider(col.row(24), "Roll-off", &d.edit.roll_off, dials.roll_off);
        } else _ = u.slider(col.row(24), "Shoulder", &t.shoulder, ends);
    }

    const wheel_size = 90;

    /// The wheels and how strong the colors are: of the picture, or of a mask,
    /// with a salt. `level` has lift, gamma and gain.
    fn colorSliders(a: *App, col: *Column, level: anytype, w: *color.Wheels, chroma: *color.Chroma, salt: u64) void {
        const u = &a.ui;
        const cells = Column.cells(col.row(24 + wheel_size + 8 + 16 + 6 + 24 + 2 + 24), 3);
        a.colorWheel(cells[0], &level.lift, &w.lift, salt, .{ "Lift", "Lift color", "Lift wheel", "Lift red", "Lift green", "Lift blue", "Reset lift" });
        a.colorWheel(cells[1], &level.gamma, &w.gamma, salt, .{ "Gamma", "Gamma color", "Gamma wheel", "Gamma red", "Gamma green", "Gamma blue", "Reset gamma" });
        a.colorWheel(cells[2], &level.gain, &w.gain, salt, .{ "Gain", "Gain color", "Gain wheel", "Gain red", "Gain green", "Gain blue", "Reset gain" });
        col.y += 6;
        const part = dials.salted(dials.part, salt);
        _ = u.slider(col.row(24), "Saturation", &chroma.saturation, part);
        _ = u.slider(col.row(24), "Color boost", &chroma.boost, part);
        _ = u.slider(col.row(24), "Hue shift", &chroma.hue, dials.salted(dials.hue_shift, salt));
    }

    /// As in Resolve: the color on the wheel, the level on the ring under it,
    /// and their numbers.
    fn colorWheel(a: *App, cell: Rect, level: *f32, w: *color.Wheel, salt: u64, names: [7][]const u8) void {
        const u = &a.ui;
        const limits = dials.salted(dials.wheel, salt);
        const size = wheel_size;
        const r = rect(@round(cell.center().x - size / 2), cell.y0, size, cell.height());
        const can = level.* != 0 or !std.meta.eql(w.*, .{});
        if (a.wheelTitle(r, names[0], names[6], limits.salt, can, can)) {
            level.* = 0;
            w.* = .{};
        }
        const plate = rect(r.x0, r.y0 + 24, size, size);
        const who = ui_mod.id(names[1]) +% salt;
        u.explain(plate, names[1]);
        if (u.grab(plate, who) and u.in.clicks == 2) {
            w.* = .{};
        } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) {
            const k: f32 = if (u.in.shift) 0.001 else 0.01;
            w.push(.{ u.in.delta.x * k, -u.in.delta.y * k }, limits.max);
        }
        if (u.hot(plate, who)) u.cursor = c.FC_CURSOR_CROSSHAIR;
        const at = w.place();
        const rolled = std.mem.findScalar(ui_mod.Id, &u.lit, ui_mod.id(names[3]) +% salt) != null;
        // Numbers can put it beyond the edge.
        const far = @max(1, std.math.hypot(at[0], at[1]));
        u.wheel(plate, .{ .x = at[0] / far, .y = at[1] / far }, rolled or u.active == who);

        const turned = std.mem.findScalar(ui_mod.Id, &u.lit, ui_mod.id(names[0]) +% salt) != null;
        u.jog(rect(r.x0, plate.y1 + 8, size, 16), names[2], level, limits, turned);
        const y = plate.y1 + 30;
        const reach = 75 * (limits.max - limits.min);
        _ = u.number(rect(r.x0, y, size, 24), names[0], level, limits, reach, theme.dim);
        const colors = [_]f32{ 25, 145, 265 };
        // Close together, for -100 to fit.
        const each = (size - 4) / 3;
        for (0.., [_]*f32{ &w.red, &w.green, &w.blue }, names[3..6], colors) |i, v, name, hue| {
            const box = rect(r.x0 + @as(f32, @floatFromInt(i)) * (each + 2), y + 26, each, 24);
            _ = u.number(box, name, v, limits, reach, toning.swatch(hue));
        }
    }

    /// Whether the button to reset it was pressed.
    fn wheelTitle(a: *App, r: Rect, name: []const u8, reset_name: []const u8, salt: u64, lit: bool, can: bool) bool {
        const u = &a.ui;
        u.label(rect(r.x0 + 2, r.y0, r.width(), 20), name, .body, if (lit) theme.text else theme.dim, .left);
        const reset = rect(r.x1 - 20, r.y0, 20, 20);
        const back = ui_mod.id(reset_name) +% salt;
        u.explain(reset, reset_name);
        u.note(.{ .kind = .button, .name = reset_name, .at = reset, .enabled = can });
        const over = can and u.hot(reset, back);
        _ = u.grab(reset, back);
        u.label(reset, "↺", .strong, if (!can) theme.line else if (over) theme.text else theme.dim, .center);
        return over and u.active == back and u.in.released;
    }

    /// The grade of the paper, or the two times of a split grade.
    fn printingSliders(a: *App, col: *Column, p: *tone.Printing, which: usize) void {
        const u = &a.ui;
        if (p.split) {
            // Reset to the times closest to grade 2.
            const usual: tone.Printing = .{};
            var time: Ui.Slider = .{ .min = tone.Printing.shortest, .max = 2, .default = usual.soft, .decimals = 1, .signed = true, .salt = which };
            _ = u.slider(col.row(24), "Filter 00", &p.soft, time);
            time.default = usual.hard;
            _ = u.slider(col.row(24), "Filter 5", &p.hard, time);
            return;
        }
        // Dragging goes smoothly, and the grade follows in halves.
        const drag = &a.grade_drag[which];
        if (tone.Printing.snap(drag.*) != p.grade) drag.* = p.grade;
        var buf: [8]u8 = undefined;
        _ = u.slider(col.row(24), "Paper grade", drag, .{ .min = tone.Printing.softest, .max = tone.Printing.hardest, .default = tone.Printing.neutral, .text = tone.Printing.name(drag.*, &buf), .salt = which });
        p.grade = tone.Printing.snap(drag.*);
    }

    fn toningSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const t = &d.edit.toning;
        var i: usize = 0;
        while (i < toning.looks.len) : (i += 3) {
            for (Column.cells(col.row(24), 3), toning.looks[i..][0..3]) |r, look| {
                var like = look.toning;
                like.mode = t.mode;
                const on = t.sameLook(&like);
                if (u.button(r, look.name, .{ .on = on })) {
                    const mode = t.mode;
                    t.* = if (on) .{} else look.toning;
                    t.mode = mode;
                }
            }
            col.y += 6;
        }
        const usual: toning.Toning = .{};
        // Not just Split, which is one of the looks.
        if (u.segmented(col.row(26), &.{ "Split toning", "Tritone" }, @backingInt(t.mode))) |m| t.mode = @fromBackingInt(@intCast(m));
        col.y += 8;
        const three = t.mode == .tritone;
        const size: f32 = if (three) 90 else 116;
        const row = col.row(24 + size + 8 + 24);
        const wheels: [3]Rect = if (three) Column.cells(row, 3) else blk: {
            const two = Column.cells(row, 2);
            break :blk .{ two[0], undefined, two[1] };
        };
        a.tintWheel(wheels[0], size, &t.shadows, usual.shadows, .{ "Shadows", "Shadow color", "Shadow hue", "Shadow amount", "Reset shadow toning" });
        if (three) a.tintWheel(wheels[1], size, &t.midtones, usual.midtones, .{ "Midtones", "Midtone color", "Midtone hue", "Midtone amount", "Reset midtone toning" });
        a.tintWheel(wheels[2], size, &t.highlights, usual.highlights, .{ "Highlights", "Highlight color", "Highlight hue", "Highlight amount", "Reset highlight toning" });
        col.y += 6;
        _ = u.slider(col.row(24), "Blending", &t.blending, dials.blending);
        if (three) _ = u.slider(col.row(24), "Mid blending", &t.midtone_blending, dials.midtone_blending);
        _ = u.slider(col.row(24), "Balance", &t.balance, dials.part);
    }

    /// A tint as on the color wheels of Resolve, for what the trackballs of
    /// its panel do: a title, the wheel, and its hue and amount below.
    fn tintWheel(a: *App, cell: Rect, size: f32, t: *toning.Tint, usual: toning.Tint, names: [5][]const u8) void {
        const u = &a.ui;
        const lit = std.mem.findScalar(ui_mod.Id, &u.lit, ui_mod.id(names[2])) != null or std.mem.findScalar(ui_mod.Id, &u.lit, ui_mod.id(names[3])) != null;
        // No wider than the wheel, for the title and the button to belong to it.
        const r = rect(@round(cell.center().x - size / 2), cell.y0, size, cell.height());
        if (a.wheelTitle(r, names[0], names[4], 0, t.amount > 0, !std.meta.eql(t.*, usual))) t.* = usual;

        const w = rect(r.x0, r.y0 + 24, size, size);
        const who = ui_mod.id(names[1]);
        u.explain(w, names[1]);
        // Relative, as with the sliders, so that taking hold changes nothing.
        if (u.grab(w, who) and u.in.clicks == 2) {
            t.* = usual;
        } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) {
            // The dot lags behind the pointer a little, for finer steps than
            // the size of the wheel would give.
            const k: f32 = if (u.in.shift) 0.002 else 0.02;
            dials.pushTint(t, .{ u.in.delta.x * k, -u.in.delta.y * k });
        }
        if (u.hot(w, who)) u.cursor = c.FC_CURSOR_CROSSHAIR;
        const at = dials.place(t.*);
        u.wheel(w, .{ .x = at[0], .y = at[1] }, lit or u.active == who);

        const numbers = Column.cells(rect(r.x0 + 1, w.y1 + 8, r.width() - 2, 24), 2);
        var around = dials.hue;
        around.default = usual.hue;
        // Without an amount choosing a color would show nothing.
        if (u.number(numbers[0], names[2], &t.hue, around, 150, toning.swatch(t.hue)) and t.amount == 0 and u.in.clicks != 2) t.amount = 0.25;
        _ = u.number(numbers[1], names[3], &t.amount, dials.amount, 150, theme.faint);
    }

    fn presenceSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const p = &d.edit.presence;
        const pct = dials.part;
        _ = u.slider(col.row(24), "Texture", &p.texture, pct);
        _ = u.slider(col.row(24), "Clarity", &p.clarity, pct);
        _ = u.slider(col.row(24), "Dehaze", &p.dehaze, pct);
    }

    fn detailSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const v = &d.edit.detail;
        const usual: detail.Detail = .{};
        const pct: Ui.Slider = .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0 };
        _ = u.slider(col.row(24), "Sharpening", &v.sharpen, dials.sharpening);
        _ = u.slider(col.row(24), "Radius", &v.radius, .{ .min = 0.5, .max = 5, .default = usual.radius, .decimals = 1, .unit = " px" });
        _ = u.slider(col.row(24), "Masking", &v.masking, .{ .min = 0, .max = 1, .default = usual.masking, .scale = 100, .decimals = 0 });
        col.y += 6;
        _ = u.slider(col.row(24), "Blur", &v.blur, pct);
        const spread = col.row(24);
        u.explain(spread, "Blur radius");
        _ = u.slider(spread, "Radius", &v.blur_radius, .{ .min = 0.5, .max = 60, .default = usual.blur_radius, .decimals = 1, .unit = " px", .salt = 2 });
        _ = u.slider(col.row(24), "Keep edges", &v.keep_edges, pct);
    }

    /// Click to add a point, drag it, and double-click it or drag it away to
    /// remove it.
    fn curveSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const in_color = inColor(d);
        const own = &d.edit.channel_curves;
        const four = [_]*curve.Curve{ &d.edit.tone.curve, &own.red, &own.green, &own.blue };
        const shades = [_]ui_mod.Color{ grey(0.9), .{ 0.95, 0.3, 0.26, 1 }, .{ 0.32, 0.8, 0.36, 1 }, .{ 0.36, 0.56, 1, 1 } };
        if (in_color) a.curveChannels(col.row(24), four, &shades) else a.curve_channel = 0;
        const channel = a.curve_channel;
        const k = four[channel];
        const r = col.row(210);
        u.explain(r, "Graph");
        u.box(r, theme.well, 4);
        const p: Rect = .{ .x0 = r.x0 + 12, .y0 = r.y0 + 12, .x1 = r.x1 - 12, .y1 = r.y1 - 20 };
        const on = struct {
            fn at(b: Rect, q: [2]f32) Vec {
                return .{ .x = std.math.lerp(b.x0, b.x1, q[0]), .y = std.math.lerp(b.y1, b.y0, q[1]) };
            }
        }.at;
        const here: [2]f32 = .{ (u.mouse.x - p.x0) / p.width(), (p.y1 - u.mouse.y) / p.height() };

        const who = ui_mod.id("point curve");
        var near: ?usize = null;
        for (k.slice(), 0..) |q, i| {
            const s = on(p, q);
            const off = @abs(s.x - u.mouse.x);
            if (off < 4 or off < 9 and @abs(s.y - u.mouse.y) < 9) near = i;
        }
        if (u.grab(r, who)) {
            a.curve_point = null;
            if (near != null and u.in.clicks == 2) {
                k.remove(near.?);
                near = null;
            } else if (near) |i| {
                if (k.len > 0 or i == 0 or i == 1) a.curve_point = i;
            } else if (here[0] > 0 and here[0] < 1) {
                a.curve_point = k.insert(.{ here[0], std.math.clamp(here[1], 0, 1) });
                if (a.curve_point == null) a.notify("{d} points is the most a curve can have", .{curve.max});
            }
        } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) if (a.curve_point) |i| {
            if (k.len == 0) k.start();
            const away = 40;
            if (i > 0 and i + 1 < k.len and !inset(r, -away).contains(u.mouse)) {
                k.remove(i);
                a.curve_point = null;
            } else k.move(i, here);
        };
        if (u.active != who) a.curve_point = null;
        if (u.hot(r, who)) u.cursor = if (near != null) c.FC_CURSOR_HAND else c.FC_CURSOR_CROSSHAIR;

        // Zones, across and up.
        for (curve.zones, 0..) |name, i| {
            const s = on(p, @splat(curve.toneOfZone(@floatFromInt(i))));
            const shade = grey(if (i == 5) 0.24 else 0.14);
            u.box(rect(s.x - 0.5, p.y0, 1, p.height()), shade, 0);
            u.box(rect(p.x0, s.y - 0.5, p.width(), 1), shade, 0);
            u.label(rect(s.x - 14, p.y1 + 4, 28, 12), name, .body, theme.faint, .center);
        }
        u.line(on(p, .{ 0, 0 }), on(p, .{ 1, 1 }), grey(0.28), 1);
        // The tone under the pointer, before the curve.
        if (a.viewer().contains(u.mouse)) if (a.sampleAt(u.mouse)) |t| {
            var plain = d.edit.tone;
            if (channel == 0) plain.curve = .{};
            const x = if (in_color) found: {
                var e = d.edit;
                e.tone = plain;
                const at = a.sourceAt(u.mouse);
                if (channel > 0) {
                    @as([3]*curve.Curve, .{ &e.channel_curves.red, &e.channel_curves.green, &e.channel_curves.blue })[channel - 1].* = .{};
                    break :found d.toneOfChannel(&e, at.x, at.y, channel - 1) orelse 0;
                }
                e.channel_curves = .{};
                break :found d.toneOfColors(&e, at.x, at.y) orelse 0;
            } else tone.apply(plain, t);
            u.box(rect(on(p, .{ x, 0 }).x - 0.5, p.y0, 1, p.height()), alpha(theme.accent, 0.8), 0);
        };
        // The chosen one on top of the others, which only show if they do something.
        for (four, shades, 0..) |other, shade, i| if (in_color and i != channel and other.len > 0) drawCurve(u, p, other, alpha(shade, 0.4), 1);
        drawCurve(u, p, k, shades[channel], 1.5);
        for (k.slice(), 0..) |q, i| {
            const s = on(p, q);
            const chosen = a.curve_point == i or a.curve_point == null and near == i and u.hovering(r);
            u.box(rect(s.x - 4, s.y - 4, 8, 8), grey(0.05), 4);
            u.box(rect(s.x - 3, s.y - 3, 6, 6), if (chosen) theme.accent else grey(0.97), 3);
        }
        col.y += 6;
        const row = col.row(24);
        var buf: [64]u8 = undefined;
        const hints = [_][]const u8{ "Click to add a point", "Up for red, down for cyan", "Up for green, down for magenta", "Up for blue, down for yellow" };
        const text = if (channel > 0 and u.hovering(r) and here[0] >= 0 and here[0] <= 1)
            std.fmt.bufPrint(&buf, "{d:.0}% becomes {d:.0}%", .{ here[0] * 100, k.eval(here[0]) * 100 }) catch ""
        else if (u.hovering(r) and here[0] >= 0 and here[0] <= 1)
            std.fmt.bufPrint(&buf, "Zone {s} becomes {s}", .{ curve.zoneName(here[0]), curve.zoneName(k.eval(here[0])) }) catch ""
        else
            hints[channel];
        u.label(row, text, .body, theme.dim, .left);
    }

    /// Which curve the graph is for: a circle each for all channels, red, green and blue. Those
    /// that aren't straight have a dot in them.
    fn curveChannels(a: *App, row: Rect, four: [4]*curve.Curve, shades: *const [4]ui_mod.Color) void {
        const u = &a.ui;
        for (four, shades, [_][]const u8{ "All channels", "Red channel", "Green channel", "Blue channel" }, 0..) |k, shade, name, i| {
            const cell = rect(row.x0 + 30 * @as(f32, @floatFromInt(i)), row.y0, 28, row.height());
            const chosen = a.curve_channel == i;
            u.explain(cell, name);
            u.note(.{ .kind = .button, .name = name, .at = cell, .on = chosen });
            const who = ui_mod.id(name);
            if (u.grab(cell, who)) {
                if (u.in.clicks == 2) k.* = .{};
                a.curve_channel = i;
                a.curve_point = null;
            }
            const over = u.hot(cell, who);
            if (chosen or over) u.box(cell, if (chosen) theme.control_hot else theme.control, 4);
            const at = cell.center();
            u.border(rect(at.x - 7, at.y - 7, 14, 14), alpha(shade, if (chosen or over) 1 else 0.7), 7, if (chosen) 2.5 else 1.5);
            if (k.len > 0) u.box(rect(at.x - 2.5, at.y - 2.5, 5, 5), shade, 2.5);
        }
    }

    /// One slice at a time, with a circle for each as for the curves of the channels.
    fn slicesSection(a: *App, col: *Column, d: *Document) void {
        a.sliceSliders(col, &d.edit.slices, &a.slice, dials.slice_salt, .{ "Hue", "Saturation", "Density", "Center" });
    }

    /// Those of the picture or of a mask. The names are for scripts and tooltips.
    fn sliceSliders(a: *App, col: *Column, all: *slices.Slices, picked: *slices.Name, salt: u64, names: [4][]const u8) void {
        const u = &a.ui;
        const row = col.row(24);
        for (std.enums.values(slices.Name), 0..) |n, i| {
            const cell = rect(row.x0 + 30 * @as(f32, @floatFromInt(i)), row.y0, 28, row.height());
            const one = all.at(n);
            const chosen = picked.* == n;
            const name = switch (n) {
                inline else => |known| comptime title: {
                    const tag = @tagName(known);
                    break :title [_]u8{std.ascii.toUpper(tag[0])} ++ tag[1..] ++ " slice";
                },
            };
            u.explain(cell, name);
            u.note(.{ .kind = .button, .name = name, .at = cell, .on = chosen });
            const who = ui_mod.id(name) +% salt;
            if (u.grab(cell, who)) {
                if (u.in.clicks == 2) one.* = .{};
                picked.* = n;
            }
            const over = u.hot(cell, who);
            if (chosen or over) u.box(cell, if (chosen) theme.control_hot else theme.control, 4);
            const at = cell.center();
            const rgb = hues.sample(n.hue(), 0.6);
            const shade: ui_mod.Color = .{ rgb[0], rgb[1], rgb[2], 1 };
            u.border(rect(at.x - 7, at.y - 7, 14, 14), alpha(shade, if (chosen or over) 1 else 0.7), 7, if (chosen) 2.5 else 1.5);
            if (!one.isNeutral()) u.box(rect(at.x - 2.5, at.y - 2.5, 5, 5), shade, 2.5);
        }
        const n = picked.*;
        var title: [16]u8 = undefined;
        const word = std.fmt.bufPrint(&title, "{s}", .{@tagName(n)}) catch unreachable;
        word[0] = std.ascii.toUpper(word[0]);
        u.label(row, word, .body, theme.dim, .right);
        col.y += 4;
        const strip = col.row(18);
        u.explain(strip, "Slice hues");
        const steps = 72;
        for (0..steps) |i| {
            const x = (@as(f32, @floatFromInt(i)) + 0.5) / steps;
            const x0 = strip.x0 + @round(strip.width() / steps * @as(f32, @floatFromInt(i)));
            const w = strip.x0 + @round(strip.width() / steps * @as(f32, @floatFromInt(i + 1))) - x0;
            const rgb = hues.sample(360 * x, 0.6);
            u.box(rect(x0, strip.y0 + 3, w, 9), .{ rgb[0], rgb[1], rgb[2], 1 }, 0);
            var red = theme.accent;
            red[3] *= slices.Ring.share(all.*, n, 360 * x);
            u.box(rect(x0, strip.y0 + 13, w, 3), red, 0);
        }
        const s = all.at(n);
        const part = dials.salted(dials.part, salt + @as(u64, @backingInt(n)));
        for ([_][]const u8{ "Hue", "Saturation", "Density", "Center" }, names, [_]*f32{ &s.hue, &s.saturation, &s.density, &s.center }) |label, name, v| {
            const line = col.row(24);
            u.explain(line, name);
            _ = u.slider(line, label, v, part);
        }
        var buf: [64]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "Hue: left to {s}, right to {s}", .{ @tagName(n.previous()), @tagName(n.next()) }) catch "";
        u.label(col.row(20), text, .body, theme.dim, .left);
    }

    fn drawCurve(u: *Ui, p: Rect, k: *const curve.Curve, shade: ui_mod.Color, width: f32) void {
        const steps = 96;
        var last: Vec = undefined;
        for (0..steps + 1) |i| {
            const x = @as(f32, @floatFromInt(i)) / steps;
            const next: Vec = .{ .x = std.math.lerp(p.x0, p.x1, x), .y = std.math.lerp(p.y1, p.y0, std.math.clamp(k.eval(x), 0, 1)) };
            if (i > 0) u.line(last, next, shade, width);
            last = next;
        }
    }

    // ---- scopes ------------------------------------------------------------------------

    fn drawHistogram(a: *App, r: Rect) void {
        const u = &a.ui;
        u.box(r, theme.well, 4);
        const p = inset(r, 6);
        for (1..4) |i| {
            const x = std.math.lerp(p.x0, p.x1, @as(f32, @floatFromInt(i)) / 4);
            u.box(rect(x, p.y0, 1, p.height()), grey(0.14), 0);
        }
        if (a.doc == null) return;
        // One bar per point of width rather than per bin, so all are equally wide.
        const n: usize = @intFromFloat(@max(2, @floor(p.width())));
        for (0..n) |i| {
            const f = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n - 1));
            const pos = f * 255;
            const k: usize = @min(254, @as(usize, @intFromFloat(pos)));
            const v = std.math.lerp(a.scopes.histogram[k], a.scopes.histogram[k + 1], pos - @as(f32, @floatFromInt(k)));
            if (v <= 0) continue;
            // Drawn in the grey it counts, lifted to stay visible.
            const top = p.y1 - @max(0.5, v * p.height());
            u.box(rect(p.x0 + @as(f32, @floatFromInt(i)), top, 1, p.y1 - top), grey(0.34 + 0.5 * f), 0);
        }
        a.clippingLamps(r);
    }

    /// Lit by more than 0.1% of the picture.
    fn clippingLamps(a: *App, r: Rect) void {
        const u = &a.ui;
        if (a.scopes.clipped_black > 0.001) u.box(rect(r.x0 + 5, r.y0 + 5, 7, 7), theme.accent, 3.5);
        if (a.scopes.clipped_white > 0.001) u.box(rect(r.x1 - 12, r.y0 + 5, 7, 7), theme.accent, 3.5);
    }

    fn drawWaveform(a: *App, r: Rect) void {
        const u = &a.ui;
        u.box(r, theme.well, 4);
        const p: Rect = .{ .x0 = r.x0 + 28, .y0 = r.y0 + 8, .x1 = r.x1 - 6, .y1 = r.y1 - 8 };
        for ([_][]const u8{ "100", "75", "50", "25", "0" }, 0..) |name, i| {
            const y = std.math.lerp(p.y0, p.y1, @as(f32, @floatFromInt(i)) / 4);
            u.box(rect(p.x0, y - 0.5, p.width(), 1), grey(0.16), 0);
            u.label(.{ .x0 = r.x0, .x1 = p.x0 - 5, .y0 = y - 6, .y1 = y + 6 }, name, .body, theme.faint, .right);
        }
        if (a.doc != null) u.waveform(p, grey(0.92));
    }

    // Those of pictures in color, by color_scopes.zig.

    fn scopeButtons(a: *App, row: Rect) void {
        const u = &a.ui;
        var choice = a.scopes_shown;
        const cells = scopeCells(row);
        a.scope_row = row;
        if (u.segmented(cells.wave, &.{ "Parade", "RGB", "Waveform" }, @backingInt(choice.wave))) |i| choice.wave = @fromBackingInt(@intCast(i));
        if (u.button(cells.vectors, "Vectorscope", .{ .on = choice.vectors })) choice.vectors = !choice.vectors;
        if (!std.meta.eql(choice, a.scopes_shown)) a.chooseScopes(choice);
        a.areaButton(cells.area);
        u.explain(cells.menu, "Scope settings");
        if (u.button(cells.menu, "▾", .{ .enabled = a.hasScopeMenu() })) a.scope_menu = true;
    }

    fn scopeCells(row: Rect) struct { wave: Rect, vectors: Rect, area: Rect, menu: Rect } {
        const gap = 4;
        const h = row.height();
        const more = rect(row.x1 - 18, row.y0, 18, h);
        const area = rect(more.x0 - gap - 24, row.y0, 24, h);
        const vectors = rect(area.x0 - gap - 78, row.y0, 78, h);
        return .{ .wave = .{ .x0 = row.x0, .y0 = row.y0, .x1 = vectors.x0 - gap, .y1 = row.y1 }, .vectors = vectors, .area = area, .menu = more };
    }

    /// Like `toggleArea`, with an eyedropper on it.
    fn areaButton(a: *App, r: Rect) void {
        const u = &a.ui;
        const on = a.tool == .area;
        u.explain(r, "Measure area");
        const pressed = u.button(r, "", .{ .on = on });
        const ink = if (on) grey(0.05) else theme.text;
        const m = r.center();
        const at = struct {
            fn at(o: Vec, x: f32, y: f32) Vec {
                return .{ .x = o.x + x, .y = o.y + y };
            }
        }.at;
        // The bulb, the collar, both sides of the glass, and the tip.
        u.line(at(m, 2.5, -2.5), at(m, 4.5, -4.5), ink, 4);
        u.line(at(m, -0.5, -3.5), at(m, 3.5, 0.5), ink, 1.5);
        u.line(at(m, 0, -2), at(m, -5, 3), ink, 1);
        u.line(at(m, 2, 0), at(m, -3, 5), ink, 1);
        u.line(at(m, -5, 3), at(m, -5.5, 5.5), ink, 1);
        u.line(at(m, -3, 5), at(m, -5.5, 5.5), ink, 1);
        if (pressed) a.toggleArea();
    }

    /// The waveform and the histogram have nothing to set.
    fn hasScopeMenu(a: *const App) bool {
        const d = a.doc orelse return false;
        return a.page == .edit and !a.solo and inColor(d) and (a.scopes_shown.wave != .grey or a.scopes_shown.vectors);
    }

    fn scopeMenuAt(a: *const App) Rect {
        return rect(a.scope_row.x0, a.scope_row.y1 + 4, a.scope_row.width(), 40);
    }

    /// Over what is below the buttons.
    fn scopeMenu(a: *App) void {
        const u = &a.ui;
        const r = a.scopeMenuAt();
        u.box(rect(r.x0 - 1, r.y0 + 1, r.width() + 2, r.height() + 2), .{ 0, 0, 0, 0.35 }, 7);
        u.box(r, grey(0.17), 6);
        u.border(r, grey(0.32), 6, 1);
        u.tips = &tips.top;
        defer u.tips = &.{};
        var choice = a.scopes_shown;
        const limits = color_scopes.Shown;
        if (u.slider(.{ .x0 = r.x0 + 10, .y0 = r.y0 + 8, .x1 = r.x1 - 10, .y1 = r.y1 - 8 }, "Intensity", &choice.intensity, .{ .min = limits.min_intensity, .max = limits.max_intensity, .default = 1, .scale = 100, .decimals = 0, .unit = "%" })) a.chooseScopes(choice);
    }

    fn drawColorWave(a: *App, r: Rect, parade: bool) void {
        const u = &a.ui;
        u.box(r, theme.well, 4);
        const p: Rect = .{ .x0 = r.x0 + 34, .y0 = r.y0 + 8, .x1 = r.x1 - 6, .y1 = r.y1 - 8 };
        // In the steps of 10 bits, as is usual for video.
        for ([_][]const u8{ "1023", "768", "512", "256", "0" }, [_]f32{ 1023, 768, 512, 256, 0 }) |name, v| {
            const y = std.math.lerp(p.y1, p.y0, v / 1023);
            u.box(rect(p.x0, y - 0.5, p.width(), 1), grey(0.16), 0);
            u.label(.{ .x0 = r.x0, .x1 = p.x0 - 5, .y0 = y - 6, .y1 = y + 6 }, name, .body, theme.faint, .right);
        }
        if (a.traces == null) return;
        if (!parade) return u.scope(p, c.FC_SCOPE_WAVE, .{ 0, 0, 1, 1 });
        const gap = 4;
        const w = (p.width() - 2 * gap) / 3;
        // Not into the color next to it.
        const edge = 0.5 / @as(f32, color_scopes.Traces.wave_w);
        for (0..3) |i| {
            const k: f32 = @floatFromInt(i);
            u.scope(rect(p.x0 + (w + gap) * k, p.y0, w, p.height()), c.FC_SCOPE_WAVE, .{ k / 3 + edge, 0, (k + 1) / 3 - edge, 1 });
        }
    }

    /// The name of the color space that the scopes measure in.
    fn measuredIn(a: *App, at: Vec) void {
        a.ui.label(.{ .x0 = at.x, .x1 = at.x + 80, .y0 = at.y - 6, .y1 = at.y + 6 }, nameOf(a.measured_colors), .body, .{ 0.66, 0.62, 0.46, 1 }, .left);
    }

    fn drawVectorscope(a: *App, r: Rect) void {
        const u = &a.ui;
        u.box(r, theme.well, 4);
        const half = r.height() / 2 - 8;
        const m = r.center();
        const p = rect(m.x - half, m.y - half, 2 * half, 2 * half);
        u.box(rect(p.x0, m.y - 0.5, p.width(), 1), grey(0.16), 0);
        u.box(rect(m.x - 0.5, p.y0, 1, p.height()), grey(0.16), 0);
        if (a.traces != null) u.scope(p, c.FC_SCOPE_VECTORS, .{ 0, 0, 1, 1 });
        u.border(p, grey(0.34), half, 1);
        const skin = std.math.degreesToRadians(color_scopes.skin_angle);
        u.line(m, .{ .x = m.x + half * @cos(skin), .y = m.y - half * @sin(skin) }, .{ 1, 0.78, 0.55, 0.45 }, 1);
        // Boxes for bars of 75%, and the names where those of 100% are.
        const scale = half / color_scopes.reach(a.scopes_shown.zoomed);
        for (color_scopes.targets) |t| {
            const full = color_scopes.chromaOf(t.rgb);
            const to: Vec = .{ .x = full[0] * scale, .y = -full[1] * scale };
            const far = std.math.hypot(to.x, to.y);
            if (0.75 * far + 4 > half) continue;
            u.border(rect(m.x + 0.75 * to.x - 2.5, m.y + 0.75 * to.y - 2.5, 5, 5), .{ 1, 1, 1, 0.4 }, 0, 1);
            const at: Vec = .{ .x = m.x + to.x, .y = m.y + to.y };
            u.label(.{ .x0 = at.x - 12, .x1 = at.x + 12, .y0 = at.y - 6, .y1 = at.y + 6 }, t.name, .body, theme.dim, .center);
        }
        a.clippingLamps(r);
        a.measuredIn(.{ .x = r.x0 + 8, .y = r.y1 - 14 });
        var choice = a.scopes_shown;
        if (u.button(rect(r.x1 - 34, r.y1 - 26, 28, 20), "2×", .{ .on = choice.zoomed })) {
            choice.zoomed = !choice.zoomed;
            a.chooseScopes(choice);
        }
    }
};

fn add(p: Vec, q: Vec) Vec {
    return .{ .x = p.x + q.x, .y = p.y + q.y };
}
fn scaled(p: Vec, k: f32) Vec {
    return .{ .x = p.x * k, .y = p.y * k };
}

/// A line that shows on any tone.
const pale = grey(1);
fn outline(u: *Ui, p: Vec, q: Vec, strength: f32, ink: ui_mod.Color) void {
    u.line(p, q, .{ 0, 0, 0, 0.35 * strength }, 3);
    u.line(p, q, .{ ink[0], ink[1], ink[2], strength }, 1);
}
fn circle(u: *Ui, m: Vec, r: f32, strength: f32) void {
    u.border(rect(m.x - r - 1, m.y - r - 1, 2 * r + 2, 2 * r + 2), .{ 0, 0, 0, 0.4 * strength }, r + 1, 1);
    u.border(rect(m.x - r, m.y - r, 2 * r, 2 * r), .{ 1, 1, 1, strength }, r, 1);
}
fn drawPin(u: *Ui, m: Vec, chosen: bool) void {
    u.box(rect(m.x - 7, m.y - 7, 14, 14), grey(0.05), 7);
    u.box(rect(m.x - 6, m.y - 6, 12, 12), grey(0.97), 6);
    u.box(rect(m.x - 3.5, m.y - 3.5, 7, 7), if (chosen) theme.accent else grey(0.3), 3.5);
}

/// Part of a circle, in dashes if asked for.
fn arc(u: *Ui, m: Vec, r: f32, from: f32, to: f32, dashed: bool, strength: f32, ink: ui_mod.Color) void {
    const steps: usize = @intFromFloat(std.math.clamp(@abs(to - from) * @sqrt(r) * 1.6, 8, 64));
    var last: Vec = undefined;
    for (0..steps + 1) |i| {
        const t = std.math.lerp(from, to, @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps)));
        const p: Vec = .{ .x = m.x + r * @cos(t), .y = m.y + r * @sin(t) };
        if (i > 0 and (!dashed or i % 2 == 0)) outline(u, last, p, strength, ink);
        last = p;
    }
}
