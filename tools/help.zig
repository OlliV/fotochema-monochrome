//! Turns the user guide in docs/guide into the HTML pages of the app's help
//! book. Called by build.zig:
//!   help OUT_DIR DEPFILE STYLE.css GUIDE_DIR
//!
//! DEPFILE lists every page and picture it read, for the build to watch.
//!
//! It knows only the Markdown the guide uses, as GitHub shows it: headings,
//! paragraphs, lists, tables, fenced code, emphasis, code spans, links,
//! images and inline tags such as <kbd>. Anything else, a link to a page or
//! anchor that isn't there, or a page missing from the contents, fails the
//! build, so the guide reads the same on GitHub and in the app.
//!
//! README.md becomes index.html and its links give the order of the pages.
//! Pages link to each other as `name.md` and to pictures as `../images/…`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 5) fail("usage: help OUT_DIR DEPFILE STYLE.css GUIDE_DIR", .{});
    const cwd = std.Io.Dir.cwd();
    const guide = try cwd.openDir(io, args[4], .{ .iterate = true });
    const out = try cwd.createDirPathOpen(io, args[1], .{});

    var pages: std.ArrayList(Page) = .empty;
    try pages.append(a, try .read(a, io, guide, "README.md"));
    for (pages.items[0].links.items) |link| {
        if (link.page.len == 0 or std.mem.eql(u8, link.page, "README.md")) continue;
        if (find(pages.items, link.page) != null) continue;
        try pages.append(a, try .read(a, io, guide, link.page));
    }

    // Every page has to be reachable from the contents.
    var it = guide.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".md")) continue;
        if (find(pages.items, entry.name) == null)
            fail("{s}: not linked from README.md, the contents of the help", .{entry.name});
    }

    var images: std.StringHashMapUnmanaged(void) = .empty;
    for (pages.items) |page| {
        for (page.links.items) |link| {
            const target = if (link.page.len == 0) page else pages.items[
                find(pages.items, link.page) orelse
                    fail("{s}:{d}: {s} is not linked from README.md", .{ page.name, link.line, link.page })
            ];
            if (link.anchor.len > 0 and !target.ids.contains(link.anchor))
                fail("{s}:{d}: {s} has no heading #{s}", .{ page.name, link.line, target.name, link.anchor });
        }
        for (page.images.items) |image| try images.put(a, image, {});
    }

    try out.createDirPath(io, "images");
    var images_it = images.keyIterator();
    while (images_it.next()) |image| {
        const from = try std.fmt.allocPrint(a, "../images/{s}", .{image.*});
        const to = try std.fmt.allocPrint(a, "images/{s}", .{image.*});
        guide.copyFile(from, out, to, io, .{}) catch |e| fail("docs/images/{s}: {t}", .{ image.*, e });
    }
    try cwd.copyFile(args[3], out, "style.css", io, .{});

    var deps: Writer.Allocating = .init(a);
    try deps.writer.writeAll("help:");
    for (pages.items) |page| try dependency(&deps.writer, args[4], page.name);
    images_it = images.keyIterator();
    while (images_it.next()) |image| try dependency(&deps.writer, args[4], try std.fmt.allocPrint(a, "../images/{s}", .{image.*}));
    try deps.writer.writeByte('\n');
    try cwd.writeFile(io, .{ .sub_path = args[2], .data = deps.written() });

    for (pages.items, 0..) |page, i| {
        var html: Writer.Allocating = .init(a);
        try page.write(a, &html.writer, pages.items[0].title, if (i == 0) null else pages.items[0], if (i + 1 < pages.items.len) pages.items[i + 1] else null);
        try out.writeFile(io, .{ .sub_path = try htmlName(a, page.name), .data = html.written() });
    }
}

/// One file in a Makefile-style list of dependencies, with its spaces escaped.
fn dependency(w: *Writer, guide: []const u8, name: []const u8) !void {
    try w.writeByte(' ');
    for ([_][]const u8{ guide, "/", name }) |part| for (part) |ch| {
        if (ch == ' ') try w.writeByte('\\');
        try w.writeByte(ch);
    };
}

fn find(pages: []const Page, name: []const u8) ?usize {
    for (pages, 0..) |page, i| if (std.mem.eql(u8, page.name, name)) return i;
    return null;
}

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("help: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}

/// What a page links to, checked once every page has been read.
const Link = struct { page: []const u8, anchor: []const u8, line: usize };

const Page = struct {
    name: []const u8,
    title: []const u8 = "",
    summary: []const u8 = "",
    body: []const u8 = "",
    ids: std.StringHashMapUnmanaged(void) = .empty,
    links: std.ArrayList(Link) = .empty,
    images: std.ArrayList([]const u8) = .empty,

    fn read(a: Allocator, io: std.Io, guide: std.Io.Dir, name: []const u8) !Page {
        const text = guide.readFileAlloc(io, name, a, .limited(1 << 20)) catch |e| fail("{s}: {t}", .{ name, e });
        var page: Page = .{ .name = name };
        var html: Writer.Allocating = .init(a);
        var r: Render = .{ .a = a, .page = &page, .w = &html.writer };
        r.blocks(text) catch |e| switch (e) {
            error.Invalid => fail("{s}:{d}: {s}", .{ name, r.line, r.why }),
            else => return e,
        };
        if (page.title.len == 0) fail("{s}: has no # title", .{name});
        page.body = html.written();
        return page;
    }

    fn write(page: Page, a: Allocator, w: *Writer, book: []const u8, contents: ?Page, next: ?Page) !void {
        try w.writeAll("<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n");
        try w.print("<title>{f}</title>\n", .{escaped(page.title)});
        // Marks the page Help Viewer opens first.
        if (contents == null) try w.print("<meta name=\"AppleTitle\" content=\"{f}\">\n", .{escaped(book)});
        // Shown under the page in Help Viewer's search results.
        if (page.summary.len > 0) try w.print("<meta name=\"description\" content=\"{f}\">\n", .{escaped(page.summary)});
        try w.writeAll("<link rel=\"stylesheet\" href=\"style.css\">\n</head>\n<body>\n");
        if (contents) |c| try w.print("<nav><a href=\"index.html\">{f}</a></nav>\n", .{escaped(c.title)});
        try w.writeAll("<main>\n");
        try w.writeAll(page.body);
        try w.writeAll("</main>\n");
        if (next) |n| try w.print("<nav class=\"next\">Next: <a href=\"{s}\">{f}</a></nav>\n", .{ try htmlName(a, n.name), escaped(n.title) });
        try w.writeAll("</body>\n</html>\n");
    }
};

fn htmlName(a: Allocator, md: []const u8) ![]const u8 {
    if (std.mem.eql(u8, md, "README.md")) return "index.html";
    return std.fmt.allocPrint(a, "{s}.html", .{md[0 .. md.len - ".md".len]});
}

const Render = struct {
    a: Allocator,
    page: *Page,
    w: *Writer,
    line: usize = 0,
    why: []const u8 = "",

    const Error = error{ Invalid, OutOfMemory, WriteFailed };

    fn invalid(r: *Render, comptime fmt: []const u8, args: anytype) Error {
        r.why = try std.fmt.allocPrint(r.a, fmt, args);
        return error.Invalid;
    }

    fn blocks(r: *Render, text: []const u8) Error!void {
        var all: std.ArrayList([]const u8) = .empty;
        var split = std.mem.splitScalar(u8, text, '\n');
        while (split.next()) |l| try all.append(r.a, std.mem.trimEnd(u8, l, "\r"));
        const lines = all.items;

        var i: usize = 0;
        while (i < lines.len) {
            r.line = i + 1;
            const l = lines[i];
            if (blank(l)) {
                i += 1;
            } else if (std.mem.startsWith(u8, l, "```")) {
                const end = for (lines[i + 1 ..], i + 1..) |x, j| {
                    if (std.mem.startsWith(u8, x, "```")) break j;
                } else return r.invalid("code block isn't closed", .{});
                try r.w.writeAll("<pre><code>");
                for (lines[i + 1 .. end]) |x| try r.w.print("{f}\n", .{escaped(x)});
                try r.w.writeAll("</code></pre>\n");
                i = end + 1;
            } else if (headingLine(l)) |h| {
                try r.heading(h.level, h.text);
                i += 1;
            } else if (l[0] == '|' and i + 1 < lines.len and delimiter(lines[i + 1])) {
                i = try r.table(lines, i);
            } else if (item(l) != null) {
                i = try r.list(lines, i);
            } else if (l[0] == '>' or l[0] == ' ' or l[0] == '\t' or std.mem.startsWith(u8, l, "<!--")) {
                return r.invalid("quotes, indented code and comments aren't supported", .{});
            } else {
                var end = i + 1;
                while (end < lines.len and !blank(lines[end]) and !startsBlock(lines[end])) end += 1;
                const para = try std.mem.join(r.a, "\n", lines[i..end]);
                if (r.page.summary.len == 0) r.page.summary = try summary(r.a, para);
                try r.w.writeAll("<p>");
                try r.inlines(para);
                try r.w.writeAll("</p>\n");
                i = end;
            }
        }
    }

    fn heading(r: *Render, level: usize, text: []const u8) Error!void {
        const plain_text = try plain(r.a, text);
        if (level == 1) {
            if (r.page.title.len > 0) return r.invalid("a page has one # title", .{});
            r.page.title = plain_text;
            try r.w.writeAll("<h1>");
        } else {
            // The anchors GitHub makes, so that links work in both places.
            const base = try slug(r.a, plain_text);
            var id = base;
            var n: usize = 1;
            while (r.page.ids.contains(id)) : (n += 1) id = try std.fmt.allocPrint(r.a, "{s}-{d}", .{ base, n });
            try r.page.ids.put(r.a, id, {});
            try r.w.print("<h{d} id=\"{s}\">", .{ level, id });
        }
        try r.inlines(text);
        try r.w.print("</h{d}>\n", .{level});
    }

    fn table(r: *Render, lines: []const []const u8, start: usize) Error!usize {
        const header = try cells(r.a, lines[start]);
        const delims = try cells(r.a, lines[start + 1]);
        if (header.len != delims.len) return r.invalid("the table's header has {d} cells and its rule {d}", .{ header.len, delims.len });
        const aligns = try r.a.alloc([]const u8, delims.len);
        for (delims, aligns) |d, *al| {
            const left = d.len > 0 and d[0] == ':';
            const right = d.len > 0 and d[d.len - 1] == ':';
            al.* = if (left and right) " style=\"text-align:center\"" else if (right) " style=\"text-align:right\"" else if (left) " style=\"text-align:left\"" else "";
        }
        try r.w.writeAll("<table>\n<thead>\n");
        try r.row(header, aligns, "th");
        try r.w.writeAll("</thead>\n<tbody>\n");
        var i = start + 2;
        while (i < lines.len and lines[i].len > 0 and lines[i][0] == '|') : (i += 1) {
            r.line = i + 1;
            try r.row(try cells(r.a, lines[i]), aligns, "td");
        }
        try r.w.writeAll("</tbody>\n</table>\n");
        return i;
    }

    fn row(r: *Render, values: []const []const u8, aligns: []const []const u8, tag: []const u8) Error!void {
        if (values.len > aligns.len) return r.invalid("a row has more cells than the table's header", .{});
        try r.w.writeAll("<tr>");
        for (aligns, 0..) |al, j| {
            try r.w.print("<{s}{s}>", .{ tag, al });
            if (j < values.len) try r.inlines(values[j]);
            try r.w.print("</{s}>", .{tag});
        }
        try r.w.writeAll("</tr>\n");
    }

    fn list(r: *Render, lines: []const []const u8, start: usize) Error!usize {
        const ordered = item(lines[start]).?.ordered;
        try r.w.writeAll(if (ordered) "<ol>\n" else "<ul>\n");
        var i = start;
        while (i < lines.len) {
            const first = item(lines[i]) orelse break;
            if (first.ordered != ordered) break;
            r.line = i + 1;
            var parts: std.ArrayList([]const u8) = .empty;
            try parts.append(r.a, first.text);
            i += 1;
            // Lines that go on with the item, indented or not.
            while (i < lines.len and !blank(lines[i]) and item(lines[i]) == null and !startsBlock(lines[i])) : (i += 1)
                try parts.append(r.a, std.mem.trim(u8, lines[i], " \t"));
            try r.w.writeAll("<li>");
            try r.inlines(try std.mem.join(r.a, "\n", parts.items));
            try r.w.writeAll("</li>\n");
            // A blank line between items keeps the list going.
            var next = i;
            while (next < lines.len and blank(lines[next])) next += 1;
            if (next < lines.len and item(lines[next]) != null) i = next;
        }
        try r.w.writeAll(if (ordered) "</ol>\n" else "</ul>\n");
        return i;
    }

    fn inlines(r: *Render, s: []const u8) Error!void {
        const w = r.w;
        // Open emphasis, innermost last; they have to close in order.
        var open: [8]enum { em, strong } = undefined;
        var depth: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const ch = s[i];
            switch (ch) {
                '\\' => if (i + 1 < s.len and std.ascii.isPrint(s[i + 1]) and !std.ascii.isAlphanumeric(s[i + 1])) {
                    try w.print("{f}", .{escaped(s[i + 1 .. i + 2])});
                    i += 2;
                } else {
                    try w.writeByte('\\');
                    i += 1;
                },
                '`' => {
                    var n: usize = 0;
                    while (i + n < s.len and s[i + n] == '`') n += 1;
                    const ticks = s[i .. i + n];
                    const close = std.mem.indexOfPos(u8, s, i + n, ticks) orelse return r.invalid("code span isn't closed", .{});
                    var code = s[i + n .. close];
                    if (code.len > 2 and code[0] == ' ' and code[code.len - 1] == ' ') code = code[1 .. code.len - 1];
                    try w.print("<code>{f}</code>", .{escaped(code)});
                    i = close + n;
                },
                '*' => {
                    const strong = i + 1 < s.len and s[i + 1] == '*';
                    const n: usize = if (strong) 2 else 1;
                    // Which side of a word the stars are on, as CommonMark and so GitHub
                    // decide it: `word*.` can only close, and `(*word` can open.
                    const before: u8 = if (i == 0) ' ' else s[i - 1];
                    const after: u8 = if (i + n >= s.len) ' ' else s[i + n];
                    const can_open = !std.ascii.isWhitespace(after) and
                        (!punctuation(after) or std.ascii.isWhitespace(before) or punctuation(before));
                    const can_close = !std.ascii.isWhitespace(before) and
                        (!punctuation(before) or std.ascii.isWhitespace(after) or punctuation(after));
                    const kind: @TypeOf(open[0]) = if (strong) .strong else .em;
                    const is_open = for (open[0..depth]) |o| {
                        if (o == kind) break true;
                    } else false;
                    if (is_open and can_close) {
                        if (open[depth - 1] != kind) return r.invalid("* and ** are closed in the wrong order", .{});
                        depth -= 1;
                        try w.writeAll(if (strong) "</strong>" else "</em>");
                    } else if (can_open) {
                        if (depth == open.len) return r.invalid("emphasis nested too deep", .{});
                        open[depth] = kind;
                        depth += 1;
                        try w.writeAll(if (strong) "<strong>" else "<em>");
                    } else if (can_close) {
                        // GitHub would show these stars as they are.
                        return r.invalid("{s} closes nothing; a space or the punctuation next to it may be on the wrong side", .{s[i .. i + n]});
                    } else {
                        try w.writeAll(s[i .. i + n]);
                    }
                    i += n;
                },
                '!', '[' => {
                    const image = ch == '!';
                    if (image and (i + 1 >= s.len or s[i + 1] != '[')) {
                        try w.writeByte('!');
                        i += 1;
                        continue;
                    }
                    const at = if (image) i + 1 else i;
                    const l = linkAt(s, at) orelse {
                        try w.writeAll(s[i .. at + 1]);
                        i = at + 1;
                        continue;
                    };
                    const to = try r.href(l.href, image);
                    if (image) {
                        try w.print("<img src=\"{f}\" alt=\"{f}\">", .{ escaped(to), escaped(try plain(r.a, l.text)) });
                    } else {
                        try w.print("<a href=\"{f}\">", .{escaped(to)});
                        try r.inlines(l.text);
                        try w.writeAll("</a>");
                    }
                    i = l.end;
                },
                '<' => {
                    const end = std.mem.indexOfScalarPos(u8, s, i, '>');
                    const tag = i + 1 < s.len and (std.ascii.isAlphabetic(s[i + 1]) or s[i + 1] == '/');
                    if (tag and end != null) {
                        try w.writeAll(s[i .. end.? + 1]);
                        i = end.? + 1;
                    } else {
                        try w.writeAll("&lt;");
                        i += 1;
                    }
                },
                '&' => {
                    var j = i + 1;
                    if (j < s.len and s[j] == '#') j += 1;
                    while (j < s.len and std.ascii.isAlphanumeric(s[j])) j += 1;
                    if (j > i + 1 and j < s.len and s[j] == ';') {
                        try w.writeAll(s[i .. j + 1]);
                        i = j + 1;
                    } else {
                        try w.writeAll("&amp;");
                        i += 1;
                    }
                },
                '>' => {
                    try w.writeAll("&gt;");
                    i += 1;
                },
                else => {
                    try w.writeByte(ch);
                    i += 1;
                },
            }
        }
        if (depth > 0) return r.invalid("{s} isn't closed", .{if (open[depth - 1] == .em) "*" else "**"});
    }

    /// Where a link goes in the help book. Links between pages are checked later.
    fn href(r: *Render, target: []const u8, image: bool) Error![]const u8 {
        if (std.mem.startsWith(u8, target, "https://") or std.mem.startsWith(u8, target, "http://")) return target;
        if (std.mem.startsWith(u8, target, "../images/")) {
            const name = target["../images/".len..];
            if (name.len == 0 or std.mem.indexOfScalar(u8, name, '/') != null) return r.invalid("pictures go straight in docs/images: {s}", .{target});
            try r.page.images.append(r.a, name);
            return target[3..];
        }
        if (image) return r.invalid("pictures are in docs/images, as ../images/name: {s}", .{target});
        const hash = std.mem.indexOfScalar(u8, target, '#') orelse target.len;
        const page = target[0..hash];
        const anchor = if (hash < target.len) target[hash + 1 ..] else "";
        if (page.len > 0 and (!std.mem.endsWith(u8, page, ".md") or std.mem.indexOfScalar(u8, page, '/') != null))
            return r.invalid("help pages link only to each other, to pictures and to the web: {s}", .{target});
        try r.page.links.append(r.a, .{ .page = page, .anchor = anchor, .line = r.line });
        if (page.len == 0) return target;
        return std.fmt.allocPrint(r.a, "{s}{s}", .{ try htmlName(r.a, page), target[hash..] });
    }
};

/// ASCII punctuation, which changes whether stars next to it open or close.
/// Bytes of other letters and signs count as letters.
fn punctuation(ch: u8) bool {
    return ch < 0x80 and std.ascii.isPrint(ch) and !std.ascii.isAlphanumeric(ch) and ch != ' ';
}

fn blank(l: []const u8) bool {
    return std.mem.trim(u8, l, " \t").len == 0;
}

fn startsBlock(l: []const u8) bool {
    return headingLine(l) != null or std.mem.startsWith(u8, l, "```") or l[0] == '|';
}

fn headingLine(l: []const u8) ?struct { level: usize, text: []const u8 } {
    var n: usize = 0;
    while (n < l.len and l[n] == '#') n += 1;
    if (n == 0 or n > 6 or n >= l.len or l[n] != ' ') return null;
    return .{ .level = n, .text = std.mem.trim(u8, l[n + 1 ..], " ") };
}

fn item(l: []const u8) ?struct { ordered: bool, text: []const u8 } {
    if (std.mem.startsWith(u8, l, "- ") or std.mem.startsWith(u8, l, "* ")) return .{ .ordered = false, .text = l[2..] };
    var n: usize = 0;
    while (n < l.len and std.ascii.isDigit(l[n])) n += 1;
    if (n > 0 and std.mem.startsWith(u8, l[n..], ". ")) return .{ .ordered = true, .text = l[n + 2 ..] };
    return null;
}

fn delimiter(l: []const u8) bool {
    if (l.len < 3 or l[0] != '|') return false;
    for (l) |ch| if (std.mem.indexOfScalar(u8, "|:- ", ch) == null) return false;
    return std.mem.indexOfScalar(u8, l, '-') != null;
}

/// The cells of a table row, split on | outside code and not escaped.
fn cells(a: Allocator, l: []const u8) ![]const []const u8 {
    var row = std.mem.trim(u8, l, " ");
    if (row.len > 0 and row[0] == '|') row = row[1..];
    if (row.len > 0 and row[row.len - 1] == '|' and !(row.len > 1 and row[row.len - 2] == '\\')) row = row[0 .. row.len - 1];
    var out: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    var code = false;
    var i: usize = 0;
    while (i < row.len) : (i += 1) {
        switch (row[i]) {
            '\\' => i += 1,
            '`' => code = !code,
            '|' => if (!code) {
                try out.append(a, std.mem.trim(u8, row[start..i], " "));
                start = i + 1;
            },
            else => {},
        }
    }
    try out.append(a, std.mem.trim(u8, row[start..], " "));
    return out.items;
}

/// [text](href) starting at s[at] == '['.
fn linkAt(s: []const u8, at: usize) ?struct { text: []const u8, href: []const u8, end: usize } {
    var depth: usize = 0;
    var i = at;
    const close = while (i < s.len) : (i += 1) {
        switch (s[i]) {
            '\\' => i += 1,
            '[' => depth += 1,
            ']' => {
                depth -= 1;
                if (depth == 0) break i;
            },
            else => {},
        }
    } else return null;
    if (close + 1 >= s.len or s[close + 1] != '(') return null;
    const end = std.mem.indexOfScalarPos(u8, s, close + 2, ')') orelse return null;
    return .{ .text = s[at + 1 .. close], .href = s[close + 2 .. end], .end = end + 1 };
}

/// The text without its markup, for titles, anchors and summaries.
fn plain(a: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        switch (s[i]) {
            '*', '`' => i += 1,
            '\\' => {
                if (i + 1 < s.len) try out.append(a, s[i + 1]);
                i += 2;
            },
            '<' => i = if (std.mem.indexOfScalarPos(u8, s, i, '>')) |e| e + 1 else i + 1,
            '!', '[' => {
                const at = if (s[i] == '!') i + 1 else i;
                if (at < s.len and s[at] == '[') if (linkAt(s, at)) |l| {
                    if (s[i] == '[') try out.appendSlice(a, try plain(a, l.text));
                    i = l.end;
                    continue;
                };
                try out.append(a, s[i]);
                i += 1;
            },
            '\n' => {
                try out.append(a, ' ');
                i += 1;
            },
            else => {
                try out.append(a, s[i]);
                i += 1;
            },
        }
    }
    return out.items;
}

/// GitHub's anchor for a heading: lower case, spaces to hyphens, no punctuation.
fn slug(a: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (text) |ch| {
        if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch >= 0x80) {
            try out.append(a, std.ascii.toLower(ch));
        } else if (ch == ' ') {
            try out.append(a, '-');
        }
    }
    return out.items;
}

/// The first paragraph as plain text, cut after about two hundred letters.
fn summary(a: Allocator, para: []const u8) ![]const u8 {
    const text = try plain(a, para);
    if (text.len <= 240) return text;
    const cut = std.mem.lastIndexOfScalar(u8, text[0..240], ' ') orelse 240;
    return std.fmt.allocPrint(a, "{s}…", .{std.mem.trimEnd(u8, text[0..cut], ",;:")});
}

fn escaped(s: []const u8) std.fmt.Alt([]const u8, writeEscaped) {
    return .{ .data = s };
}

fn writeEscaped(s: []const u8, w: *Writer) Writer.Error!void {
    for (s) |ch| switch (ch) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        else => try w.writeByte(ch),
    };
}

fn renderForTest(a: Allocator, text: []const u8) ![]const u8 {
    var page: Page = .{ .name = "test.md" };
    var html: Writer.Allocating = .init(a);
    var r: Render = .{ .a = a, .page = &page, .w = &html.writer };
    try r.blocks(text);
    return html.written();
}

test "inline markup" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings(
        "<p><strong>Frame.</strong> Use <em>Crop</em> &amp; <kbd>C</kbd>, <code>{seq:3}</code> &gt; 2 * 3 &#92;.</p>\n",
        try renderForTest(a, "**Frame.** Use *Crop* & <kbd>C</kbd>, `{seq:3}` > 2 * 3 &#92;."),
    );
    try std.testing.expectEqualStrings(
        "<p><em>One click on</em> Find <em>added a</em> mask.</p>\n",
        try renderForTest(a, "*One click on* Find *added a* mask."),
    );
    try std.testing.expectEqualStrings(
        "<p>See <a href=\"grading.html#paper-grades\"><em>Grade</em></a> and <a href=\"https://mise.jdx.dev\">mise</a>.</p>\n",
        try renderForTest(a, "See [*Grade*](grading.md#paper-grades) and [mise](https://mise.jdx.dev)."),
    );
    try std.testing.expectError(error.Invalid, renderForTest(a, "an *open emphasis"));
    // GitHub leaves the stars of `on* Auto*.` alone, so the build has to stop.
    try std.testing.expectError(error.Invalid, renderForTest(a, "*One click on* Auto*. It stops.*"));
    try std.testing.expectEqualStrings(
        "<p>(<em>Every photosite</em>), <em>Copy…</em>, <em>A</em> Thin edges <em>mask that</em> Find found.</p>\n",
        try renderForTest(a, "(*Every photosite*), *Copy…*, *A* Thin edges *mask that* Find found."),
    );
    try std.testing.expectError(error.Invalid, renderForTest(a, "[dev](../development.md)"));
}

test "blocks" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings(
        "<h1>Keys</h1>\n<h2 id=\"two-lenses-and-more\">Two lenses, and more</h2>\n<ul>\n<li>one\ngoes on</li>\n<li>two</li>\n</ul>\n" ++
            "<table>\n<thead>\n<tr><th>Key</th><th style=\"text-align:center\">Kept</th></tr>\n</thead>\n<tbody>\n" ++
            "<tr><td><code>a|b</code></td><td style=\"text-align:center\">✓</td></tr>\n<tr><td>x</td><td style=\"text-align:center\"></td></tr>\n</tbody>\n</table>\n" ++
            "<pre><code>mise run &lt;x&gt;\n</code></pre>\n",
        try renderForTest(a,
            \\# Keys
            \\
            \\## Two lenses, and more
            \\
            \\- one
            \\  goes on
            \\
            \\- two
            \\
            \\| Key | Kept |
            \\|---|:---:|
            \\| `a|b` | ✓ |
            \\| x | |
            \\
            \\```bash
            \\mise run <x>
            \\```
        ),
    );
}
