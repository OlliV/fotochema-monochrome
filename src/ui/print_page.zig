//! The Print page.
const std = @import("std");
const c = @import("c");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("ui.zig");
const tips = @import("tips.zig");
const browser = @import("browser/browser.zig");
const printing = @import("../output/print/print.zig");
const sheet = @import("../output/print/sheet.zig");
const sidecar = @import("../document/sidecar.zig");
const App = @import("../app/app.zig").App;
const app_mod = @import("../app/app.zig");
const Column = @import("column.zig").Column;
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const inset = ui_mod.inset;
const Rect = geo.Rect;

pub fn pollPrint(a: *App) void {
    const p = &a.print;
    if (a.page == .print) gatherSheet(a);
    p.poll(&a.start, a.page == .print);
    if (p.waiting == null or !p.ready()) return;
    const what = p.waiting.?;
    p.waiting = null;
    defer if (what == .pdf) a.gpa.free(what.pdf);
    writeSheet(a, what);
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

pub fn turnPage(a: *App, by: isize) void {
    const n: isize = @intCast(a.print.pages().count);
    a.print.page = @intCast(std.math.clamp(@as(isize, @intCast(a.print.page)) + by, 0, n - 1));
}

pub fn askPdf(a: *App) void {
    if (a.page != .print) a.setPage(.print);
    gatherSheet(a);
    if (a.print.count() == 0) return a.notify("There is nothing to print here", .{});
    var name_buf: [1024]u8 = undefined;
    const name = a.print.fileName(&name_buf);
    const z = a.gpa.dupeSentinel(u8, a.browser.folder, 0) catch return;
    defer a.gpa.free(z);
    c.fc_choose_save(c.FC_CMD_SAVE_PDF, if (a.print.layout.kind == .single) "Save the print as a PDF." else "Save the contact sheet as a PDF.", name.ptr, z.ptr);
}

/// Print or save the sheet, as soon as every picture on it is rendered.
/// Takes the path of a PDF over.
pub fn output(a: *App, what: printing.Waiting) void {
    if (a.page != .print) a.setPage(.print);
    gatherSheet(a);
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

pub fn printPane(a: *App) void {
    const u = &a.ui;
    const v = a.viewer();
    u.box(v, theme.viewer, 0);
    gatherSheet(a);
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

pub fn printButtons(a: *App) void {
    const u = &a.ui;
    const p = &a.print;
    const pages = p.pages();
    var buf: [128]u8 = undefined;
    const end = a.size.x - app_mod.inspector_w;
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

pub fn printStatus(a: *App, bar: Rect) void {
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

pub fn printPanel(a: *App) void {
    const u = &a.ui;
    const x = a.size.x - app_mod.inspector_w;
    u.box(.{ .x0 = x, .y0 = app_mod.toolbar_h, .x1 = a.size.x, .y1 = a.size.y }, theme.panel, 0);
    u.box(rect(x, 0, 1, a.size.y), theme.line, 0);
    var col: Column = .{ .x = x + 14, .w = app_mod.inspector_w - 28, .y = app_mod.toolbar_h + 14 };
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
    if (u.button(at, std.fmt.bufPrint(&buf, "{s} ▾", .{l.paper.title()}) catch "Paper ▾", .{})) showSheetPaperMenu(a, at);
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
