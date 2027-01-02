//! Choosing the paper to proof on.
const std = @import("std");
const c = @import("c");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("ui.zig");
const document = @import("../document/document.zig");
const toning = @import("../pipeline/monochrome/toning.zig");
const proof = @import("../output/print/proof.zig");
const Choice = @import("../output/print/paper.zig").Choice;
const Kind = @import("../output/print/paper.zig").Kind;
const Paper = @import("../output/print/paper.zig").Paper;
const App = @import("../app/app.zig").App;
const Column = @import("column.zig").Column;
const Menu = @import("menu.zig").Menu;
const Document = document.Document;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const Rect = geo.Rect;

/// The one to proof on: that of the version, unless another was chosen since.
fn paper(a: *const App) Paper {
    if (!a.other_paper) if (a.doc) |d| if (d.versions.items[d.current].paper) |p| return p;
    return a.proof.paper;
}

/// Go on from the paper of the version, before changing something about it.
fn keepPaper(a: *App) void {
    a.proof.paper = paper(a);
    a.other_paper = true;
}

pub fn usePaper(a: *App, value: []const u8) void {
    const kind = std.meta.stringToEnum(Kind, value) orelse .profile;
    var new: Paper = .{ .kind = kind, .intent = paper(a).intent };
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
    savePapers(a);
}

/// Use a profile from a file, and offer it from now on.
pub fn addPaper(a: *App, path: []const u8) void {
    a.usePaper(path);
    const now = paper(a);
    if (now.kind != .profile or !std.mem.eql(u8, now.path.slice(), path)) return;
    const copy = a.gpa.dupeSentinel(u8, path, 0) catch return;
    for (a.papers.items, 0..) |p, i| if (std.mem.eql(u8, p, path)) {
        a.gpa.free(a.papers.orderedRemove(i));
        break;
    };
    a.papers.insert(a.gpa, 0, copy) catch return a.gpa.free(copy);
    while (a.papers.items.len > 12) a.gpa.free(a.papers.pop().?);
    savePapers(a);
}

const SavedPapers = struct { choice: Choice = .{}, files: []const []const u8 = &.{} };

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

pub fn paperVersion(a: *App) void {
    const now = paper(a);
    a.change(.{ .add = true, .name = .of(now.title()), .paper = now }, now.title(), false);
}

fn showPaperMenu(a: *App, at: Rect) void {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    buildPaperMenu(a, arena.allocator(), at) catch a.notify("Not enough memory for the menu", .{});
}

fn buildPaperMenu(a: *App, arena: std.mem.Allocator, at: Rect) !void {
    var m: Menu = .{ .arena = arena };
    const now = paper(a);
    for ([_]Kind{ .matte, .glossy, .baryta }) |kind| {
        const p: Paper = .{ .kind = kind };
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

pub fn refreshProof(a: *App, tint: toning.Toning) void {
    var want: proof.Key = .{ .choice = a.proof, .toning = if (tint.isNeutral()) .{} else tint };
    want.choice.paper = paper(a);
    if (a.shown_proof) |now| if (std.meta.eql(now, want)) return;
    a.shown_proof = want;
    a.proof_table = proof.Table.of(want) catch null;
    if (a.proof_table) |*t| c.fc_upload_proof(&t.data[0], proof.Table.size * 4);
}

pub fn refreshColorProof(a: *App) void {
    var want = a.proof;
    want.paper = paper(a);
    // The shader marks them.
    want.warnings = false;
    if (a.shown_color_proof) |now| if (std.meta.eql(now, want)) return;
    a.shown_color_proof = want;
    if (a.color_proof) |t| a.gpa.destroy(t);
    a.color_proof = proof.InColors.of(a.gpa, &want) catch null;
    if (a.color_proof) |t| c.fc_upload_color_proof(&t.grids[0][0][0], t.grids.len * proof.InColors.nodes * 4);
}

/// What the picture is printed on. Only there while proofing.
pub fn paperControls(a: *App, col: *Column, d: *const Document) void {
    const u = &a.ui;
    const now = paper(a);
    const failed = if (App.inColor(d)) a.shown_color_proof != null and a.color_proof == null else a.shown_proof != null and a.proof_table == null;
    const row = col.row(24);
    u.label(row, "Paper", .body, theme.dim, .left);
    const at = rect(row.x0 + 46, row.y0, row.width() - 46, 24);
    var short: [256]u8 = undefined;
    var buf: [300]u8 = undefined;
    const name = std.fmt.bufPrint(&buf, "{s} ▾", .{u.shortened(&short, .body, now.title(), at.width() - 34)}) catch "Paper ▾";
    u.explain(at, "Paper");
    if (u.button(at, name, .{})) showPaperMenu(a, at);
    col.y += 6;
    if (failed) {
        u.label(col.row(20), "This profile is gone or can’t be used", .body, theme.accent, .left);
        return;
    }
    if (now.kind == .profile) {
        if (u.segmented(col.row(26), &.{ "Perceptual", "Relative" }, @backingInt(now.intent))) |i| {
            keepPaper(a);
            a.proof.paper.intent = @fromBackingInt(@intCast(i));
            savePapers(a);
        }
        col.y += 6;
    }
    const boxes = Column.cells(col.row(20), 2);
    if (u.checkbox(boxes[0], "Paper white", a.proof.white)) {
        a.proof.white = !a.proof.white;
        savePapers(a);
    }
    if (u.checkbox(boxes[1], "Warnings", a.proof.warnings)) {
        a.proof.warnings = !a.proof.warnings;
        savePapers(a);
    }
    col.y += 6;
    const made_for = if (d.versions.items[d.current].paper) |*p| p.same(&now) else false;
    if (u.button(col.row(24), "New version for this paper", .{ .enabled = !made_for })) a.command(c.FC_CMD_PAPER_VERSION);
}
