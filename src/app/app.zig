//! The editor: window layout, tools and keyboard commands.
const std = @import("std");
const c = @import("c");
const models = @import("../platform/models.zig");
const finder = @import("../pipeline/smart_looks/finder.zig");
const smart = @import("../pipeline/smart_looks/looks.zig");
const tone = @import("../pipeline/tone/tone.zig");
const detail = @import("../pipeline/detail/detail.zig");
const calming = @import("../pipeline/color/noise/calm.zig");
const slices = @import("../pipeline/color/slices.zig");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("../ui/ui.zig");
const document = @import("../document/document.zig");
const Document = document.Document;
const Edit = @import("../document/edits/edit.zig").Edit;
const Rendered = @import("../document/edits/edit.zig").Rendered;
const ExportPresets = @import("../output/export/presets.zig").ExportPresets;
const library = @import("../resources/lens/library.zig");
const panels = @import("../ui/panels.zig");
const bypass = @import("../document/bypass.zig");
const masks = @import("../pipeline/masks/masks.zig");
const heal = @import("../pipeline/repair/heal.zig");
const dust = @import("../pipeline/repair/dust.zig");
const perspective = @import("../core/geometry/perspective.zig");
const settings = @import("../document/settings.zig");
const Format = @import("../resources/lens/original.zig").Format;
const metadata = @import("../resources/metadata/metadata.zig");
const inspect = @import("../resources/raw/inspect.zig");
const Metadata = metadata.Metadata;
const Recent = @import("../resources/metadata/recent.zig").Recent;
const strip_mod = @import("../pipeline/tone/strip.zig");
const Strip = strip_mod.Strip;
const keys = @import("../ui/keys.zig");
const FlatJob = @import("../resources/flat_field/flat_file.zig").Job;
const Section = settings.Section;
const browser = @import("../ui/browser/browser.zig");
const printing = @import("../output/print/print.zig");
const sheet = @import("../output/print/sheet.zig");
const thumbnail = @import("browser/thumbnail.zig");
const toning = @import("../pipeline/monochrome/toning.zig");
const color_panel = @import("color_panel/color_panel.zig");
const proof = @import("../output/print/proof.zig");
const fwg = @import("../core/color_science/fwg.zig");
const color_scopes = @import("../pipeline/analysis/color_scopes.zig");
const batch = @import("../output/export/batch.zig");
const naming = @import("../output/export/naming.zig");
const Batch = batch.Batch;
const merging = @import("merging.zig");
const Merging = merging.Merging;
const clipboard = @import("../ui/clipboard.zig");
const process_form = @import("../ui/process_form.zig");
const modes = @import("../document/modes.zig");
const chart = @import("../resources/camera_profile/chart.zig");
const color = @import("../pipeline/color/color.zig");
const kelvins = @import("../core/color_science/white_balance.zig");
const Paste = @import("../document/edits/paste.zig").Paste;
const Presets = @import("../document/edits/presets.zig").Presets;
const Start = @import("../document/edits/start.zig").Start;
const profiles = @import("../resources/camera_profile/library.zig");
const Camera = @import("../resources/camera_profile/camera.zig").Camera;
const Choice = @import("../output/print/paper.zig").Choice;
const Scopes = @import("../pipeline/analysis/scopes.zig").Scopes;
const editing = @import("../document/edits/edit.zig");
const lens_profiles = @import("lens_profiles.zig");
const flat_fields = @import("flat_fields.zig");
const paper_choice = @import("../ui/papers.zig");
const processes = @import("processes.zig");
const saving = @import("saving.zig");
const culling = @import("culling.zig");
const pasting = @import("pasting.zig");
const catalogs = @import("catalogs.zig");
const versions = @import("versions.zig");
const info_window = @import("../ui/info.zig");
const raw_metadata = @import("../ui/raw_metadata.zig");
const panel_input = @import("panel_input.zig");
const browsing = @import("browsing.zig");
const windows = @import("windows.zig");
const viewing = @import("../ui/view.zig");
const refreshing = @import("refresh.zig");
const before_after = @import("before_after.zig");
const hiding = @import("hiding.zig");
const pictures = @import("pictures.zig");
const layouts = @import("../ui/layout.zig");
const toolbars = @import("../ui/toolbar.zig");
const status = @import("../ui/status_bar.zig");
const viewers = @import("../ui/viewer.zig");
const scope_panel = @import("../ui/scope_panel.zig");
const searches = @import("searches.zig");
const model_offers = @import("model_offers.zig");
const print_page = @import("../ui/print_page.zig");
const inspecting = @import("../ui/inspector.zig");
const source_tool = @import("../ui/tools/source.zig");
const flat_tool = @import("../ui/tools/flat.zig");
const lens_tool = @import("../ui/tools/lens.zig");
const original_tool = @import("../ui/tools/original.zig");
const frame_tool = @import("../ui/tools/frame.zig");
const strip_tool = @import("../ui/tools/strip.zig");
const heal_tool = @import("../ui/tools/heal.zig");
const noise_tool = @import("../ui/tools/noise.zig");
const masks_tool = @import("../ui/tools/masks.zig");
const mask_shapes_tool = @import("../ui/tools/mask_shapes.zig");
const smart_looks_tool = @import("../ui/tools/smart_looks.zig");
const vignette_tool = @import("../ui/tools/vignette.zig");
const hdr_tool = @import("../ui/tools/hdr.zig");
const film_tool = @import("../ui/tools/film.zig");
const grade_tool = @import("../ui/tools/grade.zig");
const toning_tool = @import("../ui/tools/toning.zig");
const film_look_tool = @import("../ui/tools/film_look.zig");
const detail_tool = @import("../ui/tools/detail.zig");
const curve_tool = @import("../ui/tools/curve.zig");
const slices_tool = @import("../ui/tools/slices.zig");
const PanelTurn = @import("panel_input.zig").PanelTurn;
const Surface = @import("windows.zig").Surface;
const ShownFinish = @import("refresh.zig").ShownFinish;
const BeforeFinish = @import("before_after.zig").BeforeFinish;
const Marks = @import("before_after.zig").Marks;
const MaskHandle = @import("../ui/tools/mask_shapes.zig").MaskHandle;
const Brush = @import("../ui/tools/masks.zig").Brush;
const ShownTone = @import("refresh.zig").ShownTone;
const Denoising = @import("searches.zig").Denoising;
const Demoireing = @import("searches.zig").Demoireing;
const LookSearch = @import("searches.zig").LookSearch;
const Finding = @import("searches.zig").Finding;
const FogSearch = @import("searches.zig").FogSearch;
const Handle = @import("../ui/tools/frame.zig").Handle;
const OpenProfile = @import("lens_profiles.zig").OpenProfile;
const Export = @import("saving.zig").Export;
const Asked = @import("saving.zig").Asked;
const Layers = @import("../pipeline/detail/layers.zig").Layers;
const InColors = @import("../pipeline/detail/in_colors.zig").InColors;
const Raster = @import("../pipeline/masks/raster.zig").Raster;
const Curves = @import("../pipeline/monochrome/curves.zig").Curves;
const View = @import("../core/geometry/warp.zig").View;

const Ui = ui_mod.Ui;
const Rect = geo.Rect;
const Vec = geo.Vec;

pub const toolbar_h = 40;
pub const status_h = 26;
pub const inspector_w = 312;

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

    pub fn hint(s: *const InfoFor, arena: std.mem.Allocator, f: metadata.Field) ![:0]const u8 {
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

pub const MaskKind = std.meta.Tag(masks.Shape);
comptime {
    std.debug.assert(masks.max == c.FC_MASKS);
}

pub fn hasHandles(s: masks.Shape) bool {
    return s == .linear or s == .radial;
}

/// What dragging in the picture does to the selected mask.
const MaskMode = enum { shape, paint, erase };

/// What an eye button hides.
pub const Eye = union(enum) { section: Section, mask: usize, mask_tool: struct { mask: usize, tool: masks.Tool }, look: smart.Look };

const heal_usual = 4.6;
/// Wider, as it is hard to see where exactly a drying mark runs.
const drying_usual = 5.8;
const spill_usual = 6.6;
/// Wider too, as it is for things rather than specks.
const ai_usual = 6.6;
const moire_usual = heal_tool.moire_usual;

/// Marks to go through before they are repaired, from dust or from drying.
pub const Dust = struct {
    arena: std.heap.ArenaAllocator,
    specks: []dust.Speck,
    /// Those to leave alone.
    left: []bool,
    /// The scan they were found in.
    scan: editing.Rendered,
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

/// Ratios are long side / short side; the crop's own orientation decides which
/// way round they go.
/// What scripts answer to that question.
pub const ScriptedAnswer = struct { existing: ?naming.Existing, all: bool };

pub const App = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    ui: Ui,
    size: Vec = .{ .x = 1440, .y = 900 },
    scale: f32 = 2,

    doc: ?*Document = null,
    curves: Curves = .{},
    raster: Raster,
    layers: Layers,
    /// Which of those the GPU has.
    shown_layers: [c.FC_LAYERS]bool = @splat(false),
    /// Which mottle the GPU holds, and how much of it the GPU adds to the light
    /// it has: only while the amount is being changed.
    shown_flecks: ?u32 = null,
    ahead: f32 = 0,
    /// The pixels changed since they were made.
    layers_stale: bool = true,
    /// The same for a picture in color, and the scan they were made from.
    color_layers: InColors,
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
    scopes: Scopes = .{},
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
    /// That of the film look, and by `Colors.glows_stamp` what glows by it.
    shown_stock: ?usize = null,
    shown_glows: ?u32 = null,
    /// The light set last with Temp and Tint, and what became of it.
    dialled: ?struct { gains: [2]f32, camera: Camera, light: kelvins.Light } = null,
    /// The mode the picture is being switched to, which takes several redraws,
    /// so that the progress is seen.
    switching: ?struct { to: editing.Medium, prepared: ?bool = null } = null,
    shown_tone: ?ShownTone = null,
    /// The picture left of the split, as far as it isn't the edited one.
    shown_before: ?Rendered = null,
    before_curve: Curves = .{},
    before_tone: ?tone.Params = null,
    /// The same in color: how it is finished, and the scan without repairs.
    shown_before_finish: ?BeforeFinish = null,
    shown_before_scan: ?color.Scan = null,
    shown_toning: ?toning.Toning = null,
    shown_view: ?View = null,
    /// What `proof_table` was made from. There is no table if that failed.
    shown_proof: ?proof.Key = null,
    proof_table: ?proof.Table = null,
    /// The same for pictures in color, made from `shown_color_proof`.
    color_proof: ?*proof.InColors = null,
    shown_color_proof: ?Choice = null,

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
    moire_size: f32 = moire_usual,
    /// For the next stroke over moiré, 0 to 1.
    moire_amount: f32 = 1,
    /// For the selected one, while a drag goes on that is too slow to follow.
    moire_ahead: ?f32 = null,
    /// What the brush repairs. Those for drying marks, spills and edges have sizes of
    /// their own, and patches need none.
    healing: heal.Spot.Kind = .film,
    drying_size: f32 = drying_usual,
    spill_size: f32 = spill_usual,
    edge_size: f32 = heal_tool.edge_usual,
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
    demoireing: ?*Demoireing = null,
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
    dust_sense: f32 = heal_tool.dust_usual,
    drying_sense: f32 = heal_tool.dust_usual,
    spill_sense: f32 = heal_tool.dust_usual,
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
    proof: Choice = .{},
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
    merging: ?*Merging = null,
    /// The dialog for choosing settings, while that is open.
    form: ?clipboard.Form = null,
    /// The dialog for a new process.
    making: ?process_form.Form = null,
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
    /// Of another program, and whether it was read and the user asked what to import.
    catalog: ?*catalogs.Job = null,
    catalog_asked: bool = false,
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

    // in lens_profiles.zig
    pub const setLensFolders = lens_profiles.setLensFolders;
    pub const finishScan = lens_profiles.finishScan;
    pub const waitForScan = lens_profiles.waitForScan;
    pub const matchLens = lens_profiles.matchLens;
    pub const forgetProfile = lens_profiles.forgetProfile;
    pub const profileAt = lens_profiles.profileAt;
    pub const useProfile = lens_profiles.useProfile;
    pub const useOriginalProfile = lens_profiles.useOriginalProfile;
    pub const originalMatch = lens_profiles.originalMatch;

    // in flat_fields.zig
    pub const measureFlat = flat_fields.measureFlat;
    pub const finishFlat = flat_fields.finishFlat;
    pub const useFlat = flat_fields.useFlat;
    pub const loadFlats = flat_fields.loadFlats;
    pub const chooseFlat = flat_fields.chooseFlat;

    // in ../ui/papers.zig
    pub const usePaper = paper_choice.usePaper;
    pub const addPaper = paper_choice.addPaper;
    pub const loadPapers = paper_choice.loadPapers;
    pub const paperVersion = paper_choice.paperVersion;
    pub const refreshProof = paper_choice.refreshProof;
    pub const refreshColorProof = paper_choice.refreshColorProof;
    pub const paperControls = paper_choice.paperControls;

    // in processes.zig
    pub const useProcess = processes.useProcess;
    pub const matchChart = processes.matchChart;
    pub const importProcess = processes.importProcess;
    pub const showProcessForm = processes.showProcessForm;
    pub const answerProcess = processes.answerProcess;
    pub const chooseMatrix = processes.chooseMatrix;
    pub const importMatrix = processes.importMatrix;
    pub const showMatrixMenu = processes.showMatrixMenu;

    // in saving.zig
    pub const showFolder = saving.showFolder;
    pub const showLensProfiles = saving.showLensProfiles;
    pub const save = saving.save;
    pub const storeThumb = saving.storeThumb;
    pub const updateThumb = saving.updateThumb;
    pub const exportTo = saving.exportTo;
    pub const finishExport = saving.finishExport;
    pub const changeExportPreset = saving.changeExportPreset;
    pub const showExport = saving.showExport;
    pub const exportChosen = saving.exportChosen;
    pub const exportOpen = saving.exportOpen;
    pub const askExisting = saving.askExisting;
    pub const existingChosen = saving.existingChosen;
    pub const forgetAsked = saving.forgetAsked;
    pub const exportExample = saving.exportExample;
    pub const showBatch = saving.showBatch;
    pub const exportAll = saving.exportAll;
    pub const finishBatch = saving.finishBatch;
    pub const stopBatch = saving.stopBatch;

    // in culling.zig
    pub const inGrid = culling.inGrid;
    pub const rate = culling.rate;
    pub const reject = culling.reject;
    pub const isMeant = culling.isMeant;
    pub const targets = culling.targets;
    pub const targetCount = culling.targetCount;
    pub const freePaths = culling.freePaths;
    pub const askTrash = culling.askTrash;
    pub const anyRejects = culling.anyRejects;
    pub const askTrashRejected = culling.askTrashRejected;
    pub const trash = culling.trash;
    pub const confirmed = culling.confirmed;

    // in pasting.zig
    pub const showForm = pasting.showForm;
    pub const gather = pasting.gather;
    pub const answerForm = pasting.answerForm;
    pub const askRoll = pasting.askRoll;
    pub const askStitch = merging.askStitch;
    pub const stitch = merging.stitch;
    pub const stackFocus = merging.stackFocus;
    pub const finishMerging = merging.finishMerging;
    pub const stopMerging = merging.stopMerging;
    pub const measureRoll = pasting.measureRoll;
    pub const judgeDevelopment = pasting.judgeDevelopment;
    pub const bendAll = pasting.bendAll;
    pub const paste = pasting.paste;
    pub const change = pasting.change;
    pub const afterReplacing = pasting.afterReplacing;
    pub const changeAll = pasting.changeAll;
    pub const changeThese = pasting.changeThese;
    pub const advancePaste = pasting.advancePaste;
    pub const undoPaste = pasting.undoPaste;

    // in catalogs.zig
    pub const importCatalog = catalogs.importCatalog;
    pub const importPictures = catalogs.importPictures;

    // in versions.zig
    pub const savePreset = versions.savePreset;
    pub const applyPreset = versions.applyPreset;
    pub const changeDefault = versions.changeDefault;
    pub const askPreset = versions.askPreset;
    pub const deletePreset = versions.deletePreset;
    pub const askDefault = versions.askDefault;
    pub const resetDefault = versions.resetDefault;
    pub const useVersion = versions.useVersion;
    pub const askVersion = versions.askVersion;
    pub const showPresetMenu = versions.showPresetMenu;
    pub const versionButtons = versions.versionButtons;

    // in ../ui/info.zig
    pub const openInfo = info_window.openInfo;
    pub const openInfoFor = info_window.openInfoFor;
    pub const fillsInSeveral = info_window.fillsInSeveral;
    pub const waitsForInfo = info_window.waitsForInfo;
    pub const showInfo = info_window.showInfo;
    pub const takingLens = info_window.takingLens;
    pub const suggest = info_window.suggest;
    pub const suggestions = info_window.suggestions;
    pub const fillIn = info_window.fillIn;
    pub const takeBack = info_window.takeBack;
    pub const finishInfo = info_window.finishInfo;
    pub const loadRecent = info_window.loadRecent;
    // raw_metadata.zig
    pub const openInspector = raw_metadata.openInspector;
    pub const followInspector = raw_metadata.followInspector;
    pub const finishReading = raw_metadata.finishReading;
    pub const inspectorRows = raw_metadata.inspectorRows;

    // in panel_input.zig
    pub const panelEvent = panel_input.panelEvent;
    pub const panelLights = panel_input.panelLights;
    pub const panelPress = panel_input.panelPress;
    pub const panelLit = panel_input.panelLit;
    pub const followPanelTurn = panel_input.followPanelTurn;
    pub const endPanelTurn = panel_input.endPanelTurn;

    // in browsing.zig
    pub const step = browsing.step;
    pub const openItem = browsing.openItem;
    pub const browse = browsing.browse;
    pub const chooseFolder = browsing.chooseFolder;
    pub const startSearch = browsing.startSearch;
    pub const askLibrary = browsing.askLibrary;
    pub const addToLibrary = browsing.addToLibrary;
    pub const removeFromLibrary = browsing.removeFromLibrary;
    pub const searchBar = browsing.searchBar;
    pub const toggleBrowser = browsing.toggleBrowser;
    pub const showFolderMenu = browsing.showFolderMenu;
    pub const showItemMenu = browsing.showItemMenu;
    pub const commandFor = browsing.commandFor;
    pub const gridButtons = browsing.gridButtons;

    // in windows.zig
    pub const setSolo = windows.setSolo;
    pub const leftFullscreen = windows.leftFullscreen;
    pub const enter = windows.enter;
    pub const leave = windows.leave;
    pub const fitBoth = windows.fitBoth;
    pub const setInvert = windows.setInvert;

    // in ../ui/view.zig
    pub const right = viewing.right;
    pub const viewer = viewing.viewer;
    pub const updateFit = viewing.updateFit;
    pub const zoomTo = viewing.zoomTo;
    pub const toFrame = viewing.toFrame;
    pub const toScreen = viewing.toScreen;
    pub const rectToScreen = viewing.rectToScreen;
    pub const scrollTo = viewing.scrollTo;
    pub const sourceAt = viewing.sourceAt;
    pub const sampleAt = viewing.sampleAt;
    pub const pan = viewing.pan;
    pub const sourceToScreen = viewing.sourceToScreen;

    // in refresh.zig
    pub const refresh = refreshing.refresh;
    pub const refreshSome = refreshing.refreshSome;
    pub const exportIn = refreshing.exportIn;
    pub const finishedLook = refreshing.finishedLook;
    pub const bandLook = refreshing.bandLook;
    pub const forgetCalm = refreshing.forgetCalm;

    // in before_after.zig
    pub const moveSplit = before_after.moveSplit;
    pub const forgetBeforeColors = before_after.forgetBeforeColors;
    pub const beforeIsOwn = before_after.beforeIsOwn;
    pub const refreshBefore = before_after.refreshBefore;
    pub const splitArea = before_after.splitArea;
    pub const marked = before_after.marked;
    pub const printed = before_after.printed;
    pub const splitIn = before_after.splitIn;
    pub const splitHandle = before_after.splitHandle;
    pub const drawSplit = before_after.drawSplit;

    // in hiding.zig
    pub const visibleTone = hiding.visibleTone;
    pub const shown = hiding.shown;
    pub const shownHdr = hiding.shownHdr;
    pub const unhidden = hiding.unhidden;
    pub const showAll = hiding.showAll;
    pub const hide = hiding.hide;
    pub const hiddenInMasks = hiding.hiddenInMasks;
    pub const isHidden = hiding.isHidden;
    pub const setHidden = hiding.setHidden;
    pub const milliseconds = hiding.milliseconds;
    pub const releaseEye = hiding.releaseEye;
    pub const eyeButton = hiding.eyeButton;

    // in pictures.zig
    pub const picture = pictures.picture;
    pub const wholePicture = pictures.wholePicture;
    pub const videoPicture = pictures.videoPicture;
    pub const copyPicture = pictures.copyPicture;

    // in ../ui/layout.zig
    pub const layout = layouts.layout;
    pub const toggleKeys = layouts.toggleKeys;

    // in ../ui/toolbar.zig
    pub const toolbar = toolbars.toolbar;
    pub const copyButtons = toolbars.copyButtons;
    pub const exportButton = toolbars.exportButton;

    // in ../ui/status_bar.zig
    pub const currentRating = status.currentRating;
    pub const statusBar = status.statusBar;

    // in ../ui/viewer.zig
    pub const viewerPane = viewers.viewerPane;

    // in ../ui/scope_panel.zig
    pub const refreshTraces = scope_panel.refreshTraces;
    pub const measureIn = scope_panel.measureIn;
    pub const showScopes = scope_panel.showScopes;
    pub const measuredArea = scope_panel.measuredArea;
    pub const forgetArea = scope_panel.forgetArea;
    pub const toggleArea = scope_panel.toggleArea;
    pub const areaPane = scope_panel.areaPane;
    pub const drawArea = scope_panel.drawArea;
    pub const drawHistogram = scope_panel.drawHistogram;
    pub const drawWaveform = scope_panel.drawWaveform;
    pub const scopeButtons = scope_panel.scopeButtons;
    pub const areaButton = scope_panel.areaButton;
    pub const hasScopeMenu = scope_panel.hasScopeMenu;
    pub const scopeMenuAt = scope_panel.scopeMenuAt;
    pub const scopeMenu = scope_panel.scopeMenu;
    pub const drawColorWave = scope_panel.drawColorWave;
    pub const measuredIn = scope_panel.measuredIn;
    pub const drawVectorscope = scope_panel.drawVectorscope;

    // in searches.zig
    pub const foundDust = searches.foundDust;
    pub const healSense = searches.healSense;
    pub const toggleDust = searches.toggleDust;
    pub const forgetDust = searches.forgetDust;
    pub const finishFinding = searches.finishFinding;
    pub const repairDust = searches.repairDust;
    pub const finishMend = searches.finishMend;
    pub const stepMend = searches.stepMend;
    pub const findFog = searches.findFog;
    pub const seekNoise = searches.seekNoise;
    pub const stopNoise = searches.stopNoise;
    pub const pollNoise = searches.pollNoise;
    pub const seekMoire = searches.seekMoire;
    pub const stopMoire = searches.stopMoire;
    pub const pollMoire = searches.pollMoire;
    pub const seekParts = searches.seekParts;
    pub const forgetParts = searches.forgetParts;
    pub const forgetMisses = searches.forgetMisses;
    pub const pollParts = searches.pollParts;
    pub const stopFog = searches.stopFog;
    pub const pollFog = searches.pollFog;

    // in model_offers.zig
    pub const healModel = model_offers.healModel;
    pub const useNewestModel = model_offers.useNewestModel;
    pub const askForModel = model_offers.askForModel;
    pub const modelChanged = model_offers.modelChanged;

    // in ../ui/print_page.zig
    pub const pollPrint = print_page.pollPrint;
    pub const turnPage = print_page.turnPage;
    pub const askPdf = print_page.askPdf;
    pub const output = print_page.output;
    pub const printPane = print_page.printPane;
    pub const printButtons = print_page.printButtons;
    pub const printStatus = print_page.printStatus;
    pub const printPanel = print_page.printPanel;

    // in ../ui/inspector.zig
    pub const inspector = inspecting.inspector;
    pub const stepSwitch = inspecting.stepSwitch;
    pub const headingLook = inspecting.headingLook;
    pub const resetMark = inspecting.resetMark;
    pub const resetTool = inspecting.resetTool;
    pub const savePanels = inspecting.savePanels;

    // in ../ui/tools/source.zig
    pub const chartPane = source_tool.chartPane;
    pub const sourceSection = source_tool.sourceSection;

    // in ../ui/tools/flat.zig
    pub const flatSection = flat_tool.flatSection;

    // in ../ui/tools/lens.zig
    pub const showLensMenu = lens_tool.showLensMenu;
    pub const lensSection = lens_tool.lensSection;
    pub const centreSliders = lens_tool.centreSliders;
    pub const drawAxis = lens_tool.drawAxis;

    // in ../ui/tools/original.zig
    pub const autoBend = original_tool.autoBend;
    pub const originalSection = original_tool.originalSection;

    // in ../ui/tools/frame.zig
    pub const cropOverlay = frame_tool.cropOverlay;
    pub const setTilt = frame_tool.setTilt;
    pub const followGuides = frame_tool.followGuides;
    pub const guidePane = frame_tool.guidePane;
    pub const frameSection = frame_tool.frameSection;
    pub const perspectiveSection = frame_tool.perspectiveSection;

    // in ../ui/tools/strip.zig
    pub const stripPane = strip_tool.stripPane;
    pub const cycleStrip = strip_tool.cycleStrip;

    // in ../ui/tools/heal.zig
    pub const healSize = heal_tool.healSize;
    pub const canFind = heal_tool.canFind;
    pub const setHealing = heal_tool.setHealing;
    pub const selectedHeal = heal_tool.selectedHeal;
    pub const selectedCopy = heal_tool.selectedCopy;
    pub const healsWithAi = heal_tool.healsWithAi;
    pub const nextHealing = heal_tool.nextHealing;
    pub const selectHeal = heal_tool.selectHeal;
    pub const removeHeal = heal_tool.removeHeal;
    pub const healAgain = heal_tool.healAgain;
    pub const showsDust = heal_tool.showsDust;
    pub const healPane = heal_tool.healPane;
    pub const defectsSection = heal_tool.defectsSection;
    pub const healSection = heal_tool.healSection;

    // in ../ui/tools/noise.zig
    pub const noiseSection = noise_tool.noiseSection;

    // in ../ui/tools/masks.zig
    pub const selectedMask = masks_tool.selectedMask;
    pub const followMask = masks_tool.followMask;
    pub const onMask = masks_tool.onMask;
    pub const redMask = masks_tool.redMask;
    pub const forgetMasks = masks_tool.forgetMasks;
    pub const newMask = masks_tool.newMask;
    pub const newTones = masks_tool.newTones;
    pub const selectMask = masks_tool.selectMask;
    pub const finishText = masks_tool.finishText;
    pub const removeMask = masks_tool.removeMask;
    pub const maskHint = masks_tool.maskHint;
    pub const masksSection = masks_tool.masksSection;

    // in ../ui/tools/mask_shapes.zig
    pub const resizeBrush = mask_shapes_tool.resizeBrush;
    pub const liveStroke = mask_shapes_tool.liveStroke;
    pub const stopPainting = mask_shapes_tool.stopPainting;
    pub const maskPane = mask_shapes_tool.maskPane;
    pub const strokeTo = mask_shapes_tool.strokeTo;

    // in ../ui/tools/smart_looks.zig
    pub const addLook = smart_looks_tool.addLook;
    pub const peoplePane = smart_looks_tool.peoplePane;
    pub const flashLook = smart_looks_tool.flashLook;
    pub const smartSection = smart_looks_tool.smartSection;

    // in ../ui/tools/vignette.zig
    pub const vignetteSection = vignette_tool.vignetteSection;

    // in ../ui/tools/hdr.zig
    pub const hdrSection = hdr_tool.hdrSection;

    // in ../ui/tools/film.zig
    pub const filmSection = film_tool.filmSection;

    // in ../ui/tools/grade.zig
    pub const gradeSection = grade_tool.gradeSection;
    pub const colorSliders = grade_tool.colorSliders;
    pub const wheelTitle = grade_tool.wheelTitle;
    pub const printingSliders = grade_tool.printingSliders;

    // in ../ui/tools/toning.zig
    pub const toningSection = toning_tool.toningSection;

    // in ../ui/tools/film_look.zig
    pub const filmLookSection = film_look_tool.filmLookSection;

    // in ../ui/tools/detail.zig
    pub const presenceSection = detail_tool.presenceSection;
    pub const detailSection = detail_tool.detailSection;

    // in ../ui/tools/curve.zig
    pub const curveSection = curve_tool.curveSection;

    // in ../ui/tools/slices.zig
    pub const slicesSection = slices_tool.slicesSection;
    pub const sliceSliders = slices_tool.sliceSliders;

    pub fn init(gpa: std.mem.Allocator, io: std.Io) App {
        return .{ .gpa = gpa, .io = io, .raster = .init(gpa, 1, 1, Raster.detail), .layers = .{ .gpa = gpa }, .color_layers = .init(gpa), .ui = .{ .gpa = gpa }, .browser = .{ .gpa = gpa, .io = io, .library = .{ .gpa = gpa, .io = io } }, .presets = .{ .gpa = gpa, .io = io }, .export_presets = .init(gpa, io), .start = .init(gpa, io), .recent = .{ .gpa = gpa }, .print = .{ .gpa = gpa, .io = io } };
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
    pub fn openingNow(a: *App) ?browser.Browser.Opening {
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
        if (a.merging) |j| if (j.done.load(.acquire)) a.finishMerging();
        defer a.advancePaste();
        defer a.syncRating();
        if (a.scanner != null and a.scanned.load(.acquire)) a.finishScan();
        if (a.exporting) |e| if (e.done.load(.acquire)) a.finishExport();
        if (a.measuring) |j| if (j.done.load(.acquire)) a.finishFlat(j);
        if (a.catalog) |j| if (!a.catalog_asked and j.done.load(.acquire)) catalogs.finishCatalog(a);
        if (a.finding) |f| if (f.done.load(.acquire)) a.finishFinding(f);
        if (a.reading) |r| if (r.done.load(.acquire)) a.finishReading(r);
        a.pollFog();
        a.pollNoise();
        a.pollMoire();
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
            if (doc.foreign_sidecar) a.notify("The saved edits could not be read, so this starts fresh. The old file will be kept as .bak", .{}) else if (doc.source.info.incomplete) a.notify("This file is incomplete: part of the picture is missing. The rest can be edited as usual", .{}) else if (doc.source.shrunk()) |was| a.notify("This picture is {d} × {d} pixels, more than there is room for. It is shown, edited and exported at {d} × {d}", .{ was[0], was[1], doc.source.info.width, doc.source.info.height });
            a.finishMend();
            a.save();
            a.storeThumb();
            a.stopNoise();
            a.stopMoire();
            a.forgetParts();
            if (a.doc) |old| old.close();
            a.doc = doc;
            a.inspect_key = 0; // it may have been downloaded for this
            a.switching = null;
            a.other_paper = false;
            _ = doc.restart(&a.start); // if the default changed meanwhile
            a.showAll();
            a.forgetMasks();
            a.raster = .init(a.gpa, doc.source.info.width, doc.source.info.height, Raster.detail);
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

    pub fn notify(a: *App, comptime fmt: []const u8, args: anytype) void {
        @memset(&a.notice, 0);
        _ = std.fmt.bufPrint(a.notice[0 .. a.notice.len - 1], fmt, args) catch {};
    }

    // ---- menus and the end

    /// Whether a dialog waits for an answer.
    pub fn asking(a: *const App) bool {
        return a.form != null or a.making != null;
    }

    /// A choice from a popup menu.
    pub fn menu(a: *App, cmd: c_int, value: []const u8) void {
        switch (cmd) {
            c.FC_CMD_PROCESS_MATRIX => return a.chooseMatrix(value),
            c.FC_CMD_PROCESS_MATRIX_FILE => return if (value.len > 0) a.importMatrix(value) else c.fc_choose_process(cmd, "Choose a camera profile (.dcp), a 3D LUT (.cube) or a Lightroom profile (.xmp). The app keeps a copy."),
            else => {},
        }
        if (a.asking() or a.info != null) return;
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
            c.FC_CMD_FLAT_OWN => if (a.doc) |d| if (d.initial.flat.from_file) a.useFlat(d.initial.flat),
            c.FC_CMD_PAPER => a.usePaper(value),
            c.FC_CMD_SHEET_PAPER => {
                var l = a.print.layout;
                l.paper = std.meta.stringToEnum(sheet.Paper, value) orelse return;
                return a.print.setLayout(l);
            },
            c.FC_CMD_SAVE_PDF => return if (value.len > 0) a.output(.{ .pdf = a.gpa.dupeSentinel(u8, value, 0) catch return }) else a.askPdf(),
            c.FC_CMD_LIGHTROOM => return a.importCatalog(.lightroom, value),
            c.FC_CMD_CAPTURE_ONE => return a.importCatalog(.capture_one, value),
            c.FC_CMD_CATALOG_IMPORT => return a.importPictures(value),
            c.FC_CMD_ROLL_SHARE => return a.measureRoll(std.mem.eql(u8, value, "both")),
            c.FC_CMD_STITCH_KEEP => return a.stitch(std.mem.eql(u8, value, "everything")),
            c.FC_CMD_PAPER_FILE => if (value.len > 0) a.addPaper(value) else c.fc_choose_paper(c.FC_CMD_PAPER_FILE, "Choose the profile for a printer and paper."),
            c.FC_CMD_PROCESS => a.useProcess(value),
            c.FC_CMD_MODEL => return if (value.len > 0) if (models.named(value)) |i| c.fc_model_download(@intCast(i)),
            c.FC_CMD_PROCESS_NEW => return a.showProcessForm(),
            c.FC_CMD_PROCESS_FILE => if (value.len > 0) a.importProcess(value) else c.fc_choose_process(c.FC_CMD_PROCESS_FILE, "Choose a camera profile (.dcp), a 3D LUT (.cube) or a Lightroom profile (.xmp). The app keeps a copy."),
            c.FC_CMD_PROCESS_FOLDER => return if (profiles.library()) |l| a.showFolder(l.folder),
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
            c.FC_CMD_STITCH,
            c.FC_CMD_STACK,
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

    /// The process is about to end.
    pub fn quit(a: *App) void {
        a.finishMend();
        a.save();
        a.storeThumb();
        a.finishExport();
        a.stopBatch();
        a.stopMerging();
    }

    pub fn deinit(a: *App) void {
        if (a.color_proof) |t| a.gpa.destroy(t);
        if (a.traces) |t| a.gpa.destroy(t);
        a.finishExport();
        a.stopBatch();
        a.stopMerging();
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
        if (a.catalog) |j| j.destroy();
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
        a.stopMoire();
        a.forgetParts();
        if (a.doc) |d| d.close();
        profiles.close();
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
            if (!a.bare and scope_panel.scopeCells(a.scope_row).menu.contains(p)) return;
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

    // ---- undo and keys

    /// From the first movement of a knob or ring until it rests, which is one
    /// step to undo.
    /// A completed change: remember it for undo, and save it shortly.
    pub fn commit(a: *App) void {
        a.panel_turn = null;
        const d = a.doc orelse return;
        d.commit();
        if (d.needsSaving()) c.fc_save_soon();
    }

    fn key(a: *App, k: u32, shift: bool) void {
        if (a.making != null) return switch (k) {
            c.FC_KEY_ENTER => a.answerProcess(true),
            c.FC_KEY_ESCAPE => a.answerProcess(false),
            else => {},
        };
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

    // ---- commands and tools

    pub fn commandEnabled(a: *const App, cmd: c_int) bool {
        if (a.renaming != null or a.typing_search or a.asking() or a.waitsForInfo(cmd)) return false;
        switch (cmd) {
            c.FC_CMD_PATHS, c.FC_CMD_FOLDER, c.FC_CMD_KEYS, c.FC_CMD_SEARCH, c.FC_CMD_LIBRARY_ADD => return true,
            c.FC_CMD_LIGHTROOM, c.FC_CMD_CAPTURE_ONE => return a.pasting == null and a.batch == null and a.merging == null and a.exporting == null and !catalogs.readsCatalog(a),
            c.FC_CMD_RESET_PANELS, c.FC_CMD_BROWSER => return !a.solo,
            c.FC_CMD_NEXT, c.FC_CMD_PREVIOUS => return a.browser.selected.len > 0,
            c.FC_CMD_GRID, c.FC_CMD_LOUPE, c.FC_CMD_EDIT, c.FC_CMD_PRINT_PAGE, c.FC_CMD_CONFIRMED => return true,
            c.FC_CMD_INSPECT => return if (a.inGrid()) a.browser.current() != null else a.doc != null,
            c.FC_CMD_PRINT, c.FC_CMD_SAVE_PDF => return a.page != .print or a.print.count() > 0,
            c.FC_CMD_SELECT_ALL => return a.inGrid(),
            c.FC_CMD_DEFAULT_RESET => return a.start.preset != null,
            c.FC_CMD_COPY, c.FC_CMD_PRESET_SAVE, c.FC_CMD_DEFAULT_SAVE => return if (a.inGrid()) a.browser.current() != null else a.doc != null,
            c.FC_CMD_VERSION_NEW => return if (a.inGrid()) a.targetCount() > 0 and a.pasting == null else a.doc != null,
            c.FC_CMD_INFO => if (a.inGrid()) return a.targetCount() > 0 and a.pasting == null and a.batch == null and a.merging == null and a.exporting == null,
            c.FC_CMD_ROLL, c.FC_CMD_STITCH, c.FC_CMD_STACK => return a.inGrid() and a.browser.picked() > 1 and a.pasting == null and a.batch == null and a.merging == null and a.exporting == null,
            c.FC_CMD_DEVELOPMENT => return (if (a.inGrid()) a.targetCount() > 0 else a.doc != null) and a.pasting == null and a.batch == null and a.merging == null and a.exporting == null,
            c.FC_CMD_BEND => return (if (a.inGrid()) a.targetCount() > 0 else if (a.doc) |d| modes.of(d.edit.medium).has(.original) else false) and a.pasting == null and a.batch == null and a.merging == null and a.exporting == null,
            c.FC_CMD_PASTE => return a.copied != null and if (a.inGrid()) a.targetCount() > 0 and a.pasting == null else a.doc != null,
            c.FC_CMD_UNDO => if (a.inGrid()) return a.pasted != null and a.pasting == null,
            c.FC_CMD_TRASH_REJECTED => return a.anyRejects(),
            c.FC_CMD_RATE_0...c.FC_CMD_RATE_5, c.FC_CMD_REJECT, c.FC_CMD_TRASH, c.FC_CMD_TRASH_EDITS => return a.targetCount() > 0 or a.doc != null and !a.inGrid(),
            c.FC_CMD_ZOOM_IN, c.FC_CMD_ZOOM_OUT => if (a.inGrid()) return a.page == .grid,
            c.FC_CMD_EXPORT => if (a.inGrid()) return a.targetCount() > 0 and a.batch == null and a.merging == null and a.exporting == null and a.pasting == null,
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
            c.FC_CMD_EXPORT => a.exporting == null and a.batch == null and a.merging == null,
            else => true,
        };
    }

    pub fn command(a: *App, cmd: c_int) void {
        if (a.asking()) return;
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
            c.FC_CMD_LIGHTROOM => return a.importCatalog(.lightroom, ""),
            c.FC_CMD_CAPTURE_ONE => return a.importCatalog(.capture_one, ""),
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
            c.FC_CMD_STITCH => return a.askStitch(),
            c.FC_CMD_STACK => return a.stackFocus(),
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

    pub fn inColor(d: *const Document) bool {
        return modes.of(d.edit.medium).channels == .three;
    }
    pub fn suits(d: *const Document, s: Section) bool {
        return s.suits(d.edit.medium);
    }

    /// Whether the picture has the tool section that a tool belongs to.
    pub fn hasTool(d: *const Document, tool: Tool) bool {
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

    pub fn setTool(a: *App, tool: Tool) void {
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

    /// Whether something is still being worked on in the background.
    pub fn isBusy(a: *const App) bool {
        return a.browser.busy() or a.loader != null or a.reading != null or a.batch != null or a.merging != null or a.pasting != null or a.exporting != null or a.asked != null or a.measuring != null or catalogs.readsCatalog(a) or a.scanner != null or a.finding != null or a.fogging != null or a.denoising != null or a.demoireing != null or a.look_search != null or a.mend != null or a.remade != null or a.switching != null or a.print.busy();
    }

    pub fn reveal(a: *App, s: Section) void {
        a.panels.collapsed.remove(s);
        a.reveal_section = s;
    }

    pub const heading_h = 36;

    pub fn with(slider: Ui.Slider, default: f32) Ui.Slider {
        var out = slider;
        out.default = default;
        return out;
    }
};
