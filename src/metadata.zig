//! What is known about a picture besides how it looks. For a negative the RAW
//! only knows about the camera that copied it, so all of this is the user's to
//! write, and nothing else ends up in exported files.
const std = @import("std");
const c = @import("c");
const Text = @import("tools/lens/correction.zig").Text;

pub const Metadata = struct {
    camera_make: Text(64) = .{},
    camera: Text(64) = .{},
    lens_make: Text(64) = .{},
    lens: Text(128) = .{},
    /// Millimetres, 0 if unknown. So are the other numbers.
    focal: f32 = 0,
    film: Text(64) = .{},
    iso: u32 = 0,
    /// Its number on the film, which may be "12A" or "00".
    frame: Text(16) = .{},
    shutter: Fraction = .{},
    aperture: f32 = 0,
    /// As much as is known of "1998-10-12 14:05:30", from the left.
    date: Text(19) = .{},
    location: Location = .{},
    developer: Text(64) = .{},
    /// For how long, how warm and the like.
    development: Text(128) = .{},
    title: Text(128) = .{},
    caption: Text(600) = .{},
    creator: Text(128) = .{},
    copyright: Text(256) = .{},
    status: Status = .unknown,
    usage: Text(600) = .{},
    url: Text(256) = .{},

    pub const Status = enum { unknown, copyrighted, public_domain };

    /// What to write into a file.
    pub const Include = struct {
        info: bool = true,
        location: bool = true,
        copyright: bool = true,
    };

    pub fn only(m: *const Metadata, what: Include) Metadata {
        var out: Metadata = if (what.info) m.* else .{};
        out.location = if (what.location) m.location else .{};
        inline for (.{ "creator", "copyright", "status", "usage", "url" }) |name| {
            @field(out, name) = if (what.copyright) @field(m, name) else @field(Metadata{}, name);
        }
        return out;
    }

    pub fn isEmpty(m: *const Metadata) bool {
        return std.meta.eql(m.*, .{});
    }

    /// Take over what the camera wrote into the RAW: for originals, rather than
    /// copies of film.
    pub fn takeFrom(m: *Metadata, raw: *const c.FcRawInfo) void {
        m.camera_make = line(64, std.mem.sliceTo(&raw.make, 0));
        m.camera = line(64, std.mem.sliceTo(&raw.model, 0));
        m.lens_make = line(64, std.mem.sliceTo(&raw.lens_make, 0));
        m.lens = line(128, std.mem.sliceTo(&raw.lens, 0));
        m.focal = known(raw.focal);
        m.iso = @intFromFloat(@min(known(raw.iso), 10_000_000));
        m.aperture = known(raw.aperture);
        m.shutter = .of(known(raw.shutter));
        m.date = .{};
        _ = m.set(.date, std.mem.sliceTo(&raw.date, 0));
        if (raw.has_gps) m.location = .{ .known = true, .latitude = raw.latitude, .longitude = raw.longitude };
        const artist = line(128, std.mem.sliceTo(&raw.artist, 0));
        if (artist.len > 0) m.creator = artist;
    }

    /// Take over the lens from a profile, which knows nothing of the exposure.
    /// `camera_maker` is of the camera it was made with, and `measured` its focal
    /// length or 0.
    pub fn takeLens(m: *Metadata, name: []const u8, camera_maker: []const u8, measured: f32) void {
        const lens = line(128, name);
        // What belonged to another lens is wrong now, even if nothing replaces it.
        const other = m.lens.len > 0 and !std.ascii.eqlIgnoreCase(m.lens.slice(), lens.slice());
        m.lens = lens;
        const maker = lensMaker(name, camera_maker);
        if (maker.len > 0 or other) m.lens_make = line(64, maker);
        // Some profiles have a wrong number, so the name counts for more.
        const focal = focalIn(name) orelse known(measured);
        if (focal > 0 or other) m.focal = focal;
    }

    /// Whether the lens was set to something else than in `old`, which its
    /// profile depends on.
    pub fn setsLens(m: *const Metadata, old: *const Metadata) bool {
        return m.focal != old.focal or m.aperture != old.aperture;
    }

    /// As shown to the user. Empty if unknown.
    pub fn get(m: *const Metadata, f: Field, buf: []u8) []const u8 {
        return switch (f) {
            .focal => if (m.focal == 0) "" else std.fmt.bufPrint(buf, "{d} mm", .{round(m.focal)}),
            .iso => if (m.iso == 0) "" else std.fmt.bufPrint(buf, "{d}", .{m.iso}),
            .aperture => if (m.aperture == 0) "" else std.fmt.bufPrint(buf, "f/{d}", .{round(m.aperture)}),
            .shutter => m.shutter.format(buf),
            .location => if (!m.location.known) "" else std.fmt.bufPrint(buf, "{d:.6}, {d:.6}", .{ m.location.latitude, m.location.longitude }),
            .status => @as([]const u8, switch (m.status) {
                inline else => |s| statuses[@backingInt(s)],
            }),
            inline else => |t| @field(m, @tagName(t)).slice(),
        } catch "";
    }

    /// Returns whether the text made sense; if not, nothing changes.
    pub fn set(m: *Metadata, f: Field, raw: []const u8) bool {
        if (!std.unicode.utf8ValidateSlice(raw)) return false;
        const text = std.mem.trim(u8, raw, " \t\r\n");
        switch (f) {
            .focal => m.focal = number(text, "", "mm", 10_000) orelse return false,
            .iso => m.iso = @intFromFloat(@round(number(text, "iso", "", 10_000_000) orelse return false)),
            .aperture => m.aperture = number(text, "f", "", 1000) orelse return false,
            .shutter => m.shutter = Fraction.parse(text) orelse return false,
            .date => m.date = parseDate(text) orelse return false,
            .location => m.location = Location.parse(text) orelse return false,
            .status => m.status = for (statuses, 0..) |s, i| {
                if (std.mem.eql(u8, s, text)) break @fromBackingInt(@intCast(i));
            } else return false,
            .caption => m.caption = paragraph(600, text),
            .usage => m.usage = paragraph(600, text),
            inline else => |t| {
                const T = @FieldType(Metadata, @tagName(t));
                @field(m, @tagName(t)) = line(@typeInfo(@FieldType(T, "bytes")).array.len, text);
            },
        }
        return true;
    }
};

/// Some of it, to be filled in for pictures that otherwise keep their own.
pub const Filled = struct {
    values: Metadata = .{},
    fields: std.EnumSet(Field) = .empty,

    /// For the picture at this place among them, from 0.
    pub fn at(f: *const Filled, i: usize) Filled {
        var out = f.*;
        if (f.fields.contains(.frame)) if (Count.parse(f.values.frame.slice())) |count| {
            var buf: [32]u8 = undefined;
            out.values.frame = line(16, count.number(i, &buf) orelse "");
        };
        return out;
    }

    pub fn put(f: *const Filled, m: *Metadata) void {
        inline for (comptime std.enums.values(Field)) |field| if (f.fields.contains(field)) {
            @field(m, @tagName(field)) = @field(f.values, @tagName(field));
        };
    }
};

/// Numbers frames one after the other: "1+" goes up from 1, "36-" down from 36,
/// and "12A+" on to 13A.
pub const Count = struct {
    first: u32,
    /// "01+" goes on to 02.
    digits: usize,
    suffix: []const u8,
    down: bool,

    pub fn parse(text: []const u8) ?Count {
        const signs = [_]struct { []const u8, bool }{ .{ "+", false }, .{ "-", true }, .{ "−", true } };
        const rest, const down = for (signs) |s| {
            if (std.mem.endsWith(u8, text, s[0])) break .{ std.mem.trimEnd(u8, text[0 .. text.len - s[0].len], " "), s[1] };
        } else return null;
        var digits: usize = 0;
        while (digits < rest.len and std.ascii.isDigit(rest[digits])) digits += 1;
        if (digits == 0 or digits > 6) return null;
        for (rest[digits..]) |ch| if (!std.ascii.isAlphabetic(ch)) return null;
        return .{ .first = std.fmt.parseInt(u32, rest[0..digits], 10) catch return null, .digits = if (rest[0] == '0') digits else 1, .suffix = rest[digits..], .down = down };
    }

    /// Null below 0.
    pub fn number(n: Count, i: usize, buf: []u8) ?[]const u8 {
        const now = if (n.down) std.math.sub(usize, n.first, i) catch return null else n.first + i;
        return std.fmt.bufPrint(buf, "{[now]d:0>[digits]}{[suffix]s}", .{ .now = now, .digits = n.digits, .suffix = n.suffix }) catch null;
    }
};

/// What several pictures have in common.
pub const Common = struct {
    /// Empty where they differ.
    values: Metadata,
    mixed: std.EnumSet(Field) = .empty,

    pub fn of(first: Metadata) Common {
        return .{ .values = first };
    }

    pub fn add(s: *Common, m: *const Metadata) void {
        inline for (comptime std.enums.values(Field)) |field| {
            const name = @tagName(field);
            if (!s.mixed.contains(field) and !std.meta.eql(@field(s.values, name), @field(m, name))) {
                s.mixed.insert(field);
                @field(s.values, name) = @field(Metadata{}, name);
            }
        }
    }

    /// Whether filling in a field with what is in `m` leaves all of them as they
    /// are. Where they differ nothing does, not even making it empty.
    pub fn isKept(s: *const Common, m: *const Metadata, f: Field) bool {
        if (s.mixed.contains(f)) return false;
        return switch (f) {
            inline else => |field| std.meta.eql(@field(s.values, @tagName(field)), @field(m, @tagName(field))),
        };
    }

    /// Take back what was filled in.
    pub fn restore(s: *const Common, m: *Metadata, f: Field) void {
        switch (f) {
            inline else => |field| @field(m, @tagName(field)) = @field(s.values, @tagName(field)),
        }
    }
};

/// In the order of `Status`.
pub const statuses = [_][:0]const u8{ "Unknown", "Copyrighted", "Public domain" };

/// What can be typed in, in the order it is shown. Named as in `Metadata`.
pub const Field = enum {
    camera_make,
    camera,
    lens_make,
    lens,
    focal,
    film,
    iso,
    frame,
    shutter,
    aperture,
    date,
    location,
    developer,
    development,
    title,
    caption,
    creator,
    copyright,
    status,
    usage,
    url,

    pub const Info = struct {
        label: [:0]const u8,
        hint: [:0]const u8 = "",
        /// Starts a group of fields.
        group: ?[:0]const u8 = null,
        kind: enum(c_int) { line = c.FC_FIELD_LINE, paragraph = c.FC_FIELD_PARAGRAPH, suggest = c.FC_FIELD_SUGGEST, choice = c.FC_FIELD_CHOICE, place = c.FC_FIELD_PLACE, pick = c.FC_FIELD_PICK } = .line,
    };

    pub fn info(f: Field) Info {
        return switch (f) {
            .camera_make => .{ .label = "Camera maker", .hint = "Rolleiflex", .group = "Camera", .kind = .suggest },
            .camera => .{ .label = "Camera", .hint = "2.8F", .kind = .suggest },
            .lens_make => .{ .label = "Lens maker", .hint = "Carl Zeiss", .kind = .suggest },
            .lens => .{ .label = "Lens", .hint = "Planar 80mm f/2.8", .kind = .suggest },
            .focal => .{ .label = "Focal length", .hint = "80 mm" },
            .film => .{ .label = "Film", .hint = "Ilford HP5 Plus 400", .group = "Exposure", .kind = .suggest },
            .iso => .{ .label = "ISO", .hint = "400" },
            .frame => .{ .label = "Frame", .hint = "12A" },
            .shutter => .{ .label = "Shutter speed", .hint = "1/125 s", .kind = .pick },
            .aperture => .{ .label = "Aperture", .hint = "f/8", .kind = .pick },
            .date => .{ .label = "Date taken", .hint = "1998-10-12 14:05, or only 1998-10" },
            .location => .{ .label = "Location", .hint = "60.169900, 24.938400", .kind = .place },
            .developer => .{ .label = "Developer", .hint = "Rodinal 1+50", .group = "Development", .kind = .suggest },
            .development => .{ .label = "Development", .hint = "13 min at 20 °C", .kind = .suggest },
            .title => .{ .label = "Title", .group = "Description" },
            .caption => .{ .label = "Caption", .kind = .paragraph },
            .creator => .{ .label = "Creator", .group = "Copyright", .kind = .suggest },
            .copyright => .{ .label = "Copyright", .hint = "© 2026 Your Name", .kind = .suggest },
            .status => .{ .label = "Status", .kind = .choice },
            .usage => .{ .label = "Usage terms", .hint = "All rights reserved", .kind = .paragraph },
            .url => .{ .label = "Info URL", .hint = "https://" },
        };
    }
};

pub const lens_makers = [_][:0]const u8{
    "Agfa",
    "Aldis",
    "Angénieux",
    "Arsenal",
    "Astro-Berlin",
    "Balbreck",
    "Bausch & Lomb",
    "Beck",
    "BelOMO",
    "Berthiot",
    "Boyer",
    "Busch",
    "Canon",
    "Carl Zeiss",
    "Carl Zeiss Jena",
    "Chevalier",
    "Cooke",
    "Dallmeyer",
    "Darlot",
    "Demaria-Lapierre",
    "Derogy",
    "Dietzler",
    "Ducati",
    "Enna München",
    "Ernemann",
    "FED",
    "Feinoptisches Werk Görlitz",
    "Ferrania",
    "Fujinon",
    "Gasc & Charconnet",
    "Goerz",
    "GOMZ",
    "Grubb",
    "Gundlach",
    "Hasselblad",
    "Hensoldt",
    "Hermagis",
    "Hugo Meyer",
    "Ica",
    "Ilex",
    "IOR",
    "Isco-Göttingen",
    "Jamin",
    "Kern",
    "Kilfitt",
    "Kinoptik",
    "KMZ",
    "Kodak",
    "Komura",
    "KOMZ",
    "Konica",
    "Koristka",
    "Krauss",
    "Laack",
    "Lancaster",
    "Leica",
    "Leitz",
    "Lerebours et Secretan",
    "LOMO",
    "Ludwig",
    "LZOS",
    "Mamiya",
    "Meopta",
    "Meyer-Optik Görlitz",
    "Minolta",
    "MOM",
    "Nikon",
    "Novoflex",
    "Officine Galileo",
    "Old Delft",
    "Olympus",
    "OPL",
    "Optikotechna",
    "Pentacon",
    "Pentax",
    "Perken, Son & Rayment",
    "Piesker",
    "Plaubel",
    "Plössl",
    "PZO",
    "Rathenower Optische Werke",
    "Reichert",
    "Ricoh",
    "Rietzschel",
    "Rodenstock",
    "Roeschlein",
    "Rollei",
    "Ross",
    "Roussel",
    "Salmoiraghi",
    "San Giorgio",
    "Schacht",
    "Schneider-Kreuznach",
    "Schulze & Bartels",
    "Sigma",
    "SOM Berthiot",
    "Spectros",
    "Staeble",
    "Steinheil",
    "Suter",
    "Swift",
    "Tamron",
    "Taylor, Taylor & Hobson",
    "Tewe",
    "Tokina",
    "Topcon",
    "Turillon",
    "Voigtländer",
    "Will Wetzlar",
    "Wollensak",
    "Wray",
    "Yashica",
    "Zeiss",
    "Zenzanon",
    "Zoomar",
};

/// Full stops, as on the dials of most cameras. Written as `get` does.
pub const shutters = [_][:0]const u8{
    "30 s",   "15 s",   "8 s",     "4 s",     "2 s",     "1 s",      "1/2 s",    "1/4 s",    "1/8 s",    "1/15 s",
    "1/30 s", "1/60 s", "1/125 s", "1/250 s", "1/500 s", "1/1000 s", "1/2000 s", "1/4000 s", "1/8000 s",
};

/// Full stops, and in between what many lenses open up to. Written as `get` does.
pub const apertures = [_][:0]const u8{
    "f/1",   "f/1.2", "f/1.4", "f/1.8", "f/2",  "f/2.8", "f/3.5", "f/4",  "f/4.5",
    "f/5.6", "f/8",   "f/11",  "f/16",  "f/22", "f/32",  "f/45",  "f/64",
};

/// Black and white developers to suggest.
pub const developers = [_][:0]const u8{
    "ADOX FX-39 II", "ADOX Rodinal",     "ADOX XT-3",           "ars-imago #9",      "ars-imago FD",     "ars-imago MB Monobath", "ars-imago ME Monobath ECO", "Bellini Hydrofen", "CineStill Df96", "Foma Fomadon Excel",
    "Ilford ID-11",  "Ilford Ilfosol 3", "Ilford Ilfotec DD-X", "Ilford Ilfotec HC", "Ilford Microphen", "Ilford Perceptol",      "Kodak D-76",                "Kodak HC-110",     "Kodak T-Max",    "Kodak XTOL",
    "PMK Pyro",      "Pyrocat-HD",
};

/// Black and white films to suggest.
pub const films = [_][:0]const u8{
    "ADOX CHS 100 II",          "ADOX CMS 20 II",            "ADOX HR-50",                   "Agfa APX 100",               "Agfa APX 400",
    "Bergger Pancro 400",       "CineStill BwXX",            "Ferrania P30",                 "Film Washi A 12",            "Film Washi D 500",
    "Film Washi E 3",           "Film Washi F 100",          "Film Washi I 80",              "Film Washi K 100",           "Film Washi R 100",
    "Film Washi S 50",          "Film Washi V 100",          "Film Washi W 25",              "Film Washi Y 100",           "Film Washi Z 400",
    "Fomapan 100 Classic",      "Fomapan 200 Creative",      "Fomapan 400 Action",           "Fujifilm FP-100B",           "Fujifilm FP-3000B",
    "Fujifilm Neopan 400",      "Fujifilm Neopan Acros 100", "Fujifilm Neopan Acros 100 II", "Ilford Delta 100",           "Ilford Delta 400",
    "Ilford Delta 3200",        "Ilford FP4 Plus 125",       "Ilford HP5 Plus 400",          "Ilford Ortho Plus 80",       "Ilford Pan F Plus 50",
    "Ilford SFX 200",           "Ilford XP2 Super 400",      "JCH StreetPan 400",            "Kentmere Pan 100",           "Kentmere Pan 200",
    "Kentmere Pan 400",         "Kodak Double-X 5222",       "Kodak Plus-X 125",             "Kodak T-Max 100",            "Kodak T-Max 400",
    "Kodak T-Max P3200",        "Kodak Tri-X 320",           "Kodak Tri-X 400",              "Lomography Berlin Kino 400", "Lomography Earl Grey 100",
    "Lomography Lady Grey 400", "Polaroid B&W 600",          "Rollei Infrared 400",          "Rollei Ortho 25 plus",       "Rollei Retro 80S",
    "Rollei Retro 400S",        "Rollei RPX 25",             "Rollei RPX 100",               "Rollei RPX 400",             "Rollei Superpan 200",
};

/// Exact, as 1/125 is in no decimal fraction people would recognise.
pub const Fraction = struct {
    num: u32 = 0,
    den: u32 = 1,

    pub fn of(seconds: f32) Fraction {
        if (seconds <= 0 or seconds > 1_000_000) return .{};
        // Up to a third of a second cameras count in fractions.
        if (seconds < 0.4) return .{ .num = 1, .den = @intFromFloat(@round(@min(1 / seconds, 1_000_000))) };
        return reduced(@intFromFloat(@round(seconds * 10)), 10);
    }

    fn reduced(num: u32, den: u32) Fraction {
        const d = @max(1, std.math.gcd(num, den));
        return .{ .num = num / d, .den = den / d };
    }

    fn parse(text: []const u8) ?Fraction {
        if (text.len == 0) return .{};
        var t = text;
        var scale: u32 = 1;
        for ([_][]const u8{ "min", "sec", "s", "\"", "″" }, 0..) |unit, i| if (std.ascii.endsWithIgnoreCase(t, unit)) {
            t = std.mem.trimEnd(u8, t[0 .. t.len - unit.len], " ");
            if (i == 0) scale = 60;
            break;
        };
        if (std.mem.findScalar(u8, t, '/')) |slash| {
            const n = std.fmt.parseInt(u32, std.mem.trim(u8, t[0..slash], " "), 10) catch return null;
            const d = std.fmt.parseInt(u32, std.mem.trim(u8, t[slash + 1 ..], " "), 10) catch return null;
            if (n == 0 or d == 0 or n > 1_000_000) return null;
            return reduced(n * scale, d);
        }
        const v = number(t, "", "", 1_000_000) orelse return null;
        if (v == 0) return null;
        if (v * 1000 < 1) return null;
        return reduced(@intFromFloat(@round(v * 1000) * @as(f32, @floatFromInt(scale))), 1000);
    }

    fn format(f: Fraction, buf: []u8) std.fmt.BufPrintError![]const u8 {
        if (f.num == 0) return "";
        if (f.num == 1 and f.den > 1) return std.fmt.bufPrint(buf, "1/{d} s", .{f.den});
        if (f.den > 1 and f.num < f.den and 1000 % f.den != 0) return std.fmt.bufPrint(buf, "{d}/{d} s", .{ f.num, f.den });
        return std.fmt.bufPrint(buf, "{d} s", .{round(@as(f32, @floatFromInt(f.num)) / @as(f32, @floatFromInt(f.den)))});
    }
};

pub const Location = struct {
    known: bool = false,
    /// Degrees, north and east positive.
    latitude: f64 = 0,
    longitude: f64 = 0,

    /// As maps give it: "60.1699, 24.9384" or 60°10'11.6"N 24°56'18.2"E.
    pub fn parse(text: []const u8) ?Location {
        if (text.len == 0) return .{};
        var values: [2]f64 = @splat(0);
        var done: usize = 0;
        var parts: usize = 0; // of the current one: degrees, minutes, seconds
        var negative = false;
        const marked = std.mem.find(u8, text, "°") != null;
        var i: usize = 0;
        while (i < text.len) {
            const ch = text[i];
            if (std.ascii.isDigit(ch) or ((ch == '-' or ch == '+') and i + 1 < text.len and std.ascii.isDigit(text[i + 1]))) {
                var end = i + 1;
                while (end < text.len and (std.ascii.isDigit(text[end]) or text[end] == '.')) end += 1;
                // A dot that ends a sentence is not part of it.
                while (text[end - 1] == '.') end -= 1;
                const v = std.fmt.parseFloat(f64, text[i..end]) catch return null;
                // Degrees begin the next one; unmarked, every number does.
                const degrees = !marked or std.mem.startsWith(u8, std.mem.trimStart(u8, text[end..], " "), "°");
                if (degrees) {
                    if (done == 2) return null;
                    negative = ch == '-';
                    values[done] = v;
                    done += 1;
                    parts = 1;
                } else {
                    if (done == 0 or parts == 0 or parts > 2 or v < 0 or v >= 60) return null;
                    const part = v / @as(f64, if (parts == 1) 60 else 3600);
                    values[done - 1] += if (negative) -part else part;
                    parts += 1;
                }
                i = end;
                continue;
            }
            switch (std.ascii.toUpper(ch)) {
                'N', 'E' => if (done != @as(usize, if (std.ascii.toUpper(ch) == 'N') 1 else 2)) return null,
                'S', 'W' => {
                    if (done != @as(usize, if (std.ascii.toUpper(ch) == 'S') 1 else 2) or values[done - 1] < 0) return null;
                    values[done - 1] = -values[done - 1];
                },
                'A'...'D', 'F'...'M', 'O'...'R', 'T'...'V', 'X'...'Z' => return null,
                else => {},
            }
            i += 1;
        }
        if (done != 2 or @abs(values[0]) > 90 or @abs(values[1]) > 180) return null;
        return .{ .known = true, .latitude = values[0], .longitude = values[1] };
    }
};

/// Profiles name the maker of the camera only, but most lenses begin with theirs.
fn lensMaker(name: []const u8, camera_maker: []const u8) []const u8 {
    var best: []const u8 = "";
    for (lens_makers) |maker| if (maker.len > best.len and beginsWith(name, maker)) {
        best = maker;
    };
    if (best.len > 0) return best;
    if (beginsWith(name, "Voigtlander")) return "Voigtländer";
    if (std.ascii.findIgnoreCase(name, "pentax") != null) return "Pentax";
    var words = std.mem.tokenizeScalar(u8, camera_maker, ' ');
    const first = words.next() orelse return "";
    return if (beginsWith(name, first)) name[0..first.len] else "";
}

/// With whole words.
fn beginsWith(text: []const u8, start: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(text, start) and (text.len == start.len or !std.ascii.isAlphanumeric(text[start.len]));
}

/// The focal length in the name of a lens: 0 for a zoom, null if it has none.
fn focalIn(name: []const u8) ?f32 {
    const mm = std.ascii.findIgnoreCase(name, "mm") orelse return null;
    const text = std.mem.trimEnd(u8, name[0..mm], " ");
    var start = text.len;
    while (start > 0 and (std.ascii.isDigit(text[start - 1]) or text[start - 1] == '.')) start -= 1;
    const v = std.fmt.parseFloat(f32, text[start..]) catch return null;
    // "12-24mm", and "18mm-55mm" where the first one ends with a dash.
    const before = std.mem.trimEnd(u8, text[0..start], " ");
    if (std.mem.endsWith(u8, before, "-")) {
        const from = std.mem.trimEnd(u8, before[0 .. before.len - 1], " ");
        if (from.len > 0 and std.ascii.isDigit(from[from.len - 1])) return 0;
    }
    const after = std.mem.trimStart(u8, name[mm + 2 ..], " ");
    if (after.len > 1 and after[0] == '-' and std.ascii.isDigit(after[1])) return 0;
    return known(v);
}

fn known(v: f32) f32 {
    return if (std.math.isFinite(v) and v > 0) v else 0;
}

/// Without digits that are only there because of binary fractions.
pub fn round(v: f32) f32 {
    return @round(v * 1000) / 1000;
}

/// Empty is 0, for unknown.
fn number(text: []const u8, prefix: []const u8, suffix: []const u8, max: f32) ?f32 {
    var t = text;
    if (t.len == 0) return 0;
    if (prefix.len > 0 and std.ascii.startsWithIgnoreCase(t, prefix)) t = std.mem.trimStart(u8, t[prefix.len..], "/ ");
    if (suffix.len > 0 and std.ascii.endsWithIgnoreCase(t, suffix)) t = std.mem.trimEnd(u8, t[0 .. t.len - suffix.len], " ");
    var buf: [32]u8 = undefined;
    if (t.len == 0 or t.len > buf.len) return null;
    for (t, buf[0..t.len]) |ch, *out| {
        if (!std.ascii.isDigit(ch) and ch != '.' and ch != ',') return null;
        out.* = if (ch == ',') '.' else ch;
    }
    const v = std.fmt.parseFloat(f32, buf[0..t.len]) catch return null;
    return if (v <= max) v else null;
}

/// From the year to the seconds, or as far as given. Also 12.10.1998.
fn parseDate(text: []const u8) ?Text(19) {
    if (text.len == 0) return .{};
    var n: [6]u32 = .{ 0, 1, 1, 0, 0, 0 };
    var count: usize = 0;
    var digits: [6]usize = @splat(0);
    var it = std.mem.tokenizeAny(u8, text, "-:/. T");
    while (it.next()) |word| : (count += 1) {
        if (count == 6) return null;
        n[count] = std.fmt.parseInt(u32, word, 10) catch return null;
        digits[count] = word.len;
    }
    if (count >= 3 and digits[0] <= 2 and digits[2] == 4 and std.mem.findScalar(u8, text[0..3], '.') != null) {
        std.mem.swap(u32, &n[0], &n[2]);
        digits[0] = 4;
    }
    if (count == 0 or count == 4 or digits[0] != 4 or n[0] < 1800) return null;
    if (n[1] < 1 or n[1] > 12 or n[3] > 23 or n[4] > 59 or n[5] > 59) return null;
    const leap = n[0] % 4 == 0 and (n[0] % 100 != 0 or n[0] % 400 == 0);
    const days = [_]u32{ 31, if (leap) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    if (n[2] < 1 or n[2] > days[n[1] - 1]) return null;
    var buf: [19]u8 = undefined;
    const whole = std.fmt.bufPrint(&buf, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}", .{ n[0], n[1], n[2], n[3], n[4], n[5] }) catch return null;
    return .from(whole[0..([_]usize{ 0, 4, 7, 10, 0, 16, 19 })[count]]);
}

fn line(comptime n: usize, text: []const u8) Text(n) {
    return clean(n, text, false);
}
fn paragraph(comptime n: usize, text: []const u8) Text(n) {
    return clean(n, text, true);
}

/// Cut off between characters if it is too long, and without control characters.
fn clean(comptime n: usize, text: []const u8, newlines: bool) Text(n) {
    var out: Text(n) = .{};
    const view = std.unicode.Utf8View.init(std.mem.trim(u8, text, " \t\r\n")) catch return out;
    var it = view.iterator();
    while (it.nextCodepointSlice()) |ch| {
        const one = if (ch.len > 1 or ch[0] >= 32 and ch[0] != 127 or newlines and ch[0] == '\n') ch else " ";
        if (out.len + one.len > n) break;
        @memcpy(out.bytes[out.len..][0..one.len], one);
        out.len += @intCast(one.len);
    }
    return out;
}

// ---------------------------------------------------------------- tests

fn expectField(f: Field, typed: []const u8, shown: ?[]const u8) !void {
    var m: Metadata = .{};
    var buf: [64]u8 = undefined;
    const ok = m.set(f, typed);
    if (shown) |want| {
        try std.testing.expect(ok);
        try std.testing.expectEqualStrings(want, m.get(f, &buf));
        // What is shown can be typed in again.
        const first = m;
        try std.testing.expect(m.set(f, m.get(f, &buf)));
        if (f != .location) try std.testing.expectEqual(first, m);
    } else try std.testing.expect(!ok and m.isEmpty());
}

test "fields are understood the way people write them" {
    try expectField(.shutter, "1/125", "1/125 s");
    try expectField(.shutter, "1/125 sec", "1/125 s");
    try expectField(.shutter, "0.5", "1/2 s");
    try expectField(.shutter, "2\"", "2 s");
    try expectField(.shutter, "2,5 s", "2.5 s");
    try expectField(.shutter, "4 min", "240 s");
    for (shutters) |s| try expectField(.shutter, s, s);
    try expectField(.shutter, "1/0", null);
    try expectField(.shutter, "fast", null);
    try expectField(.aperture, "5,6", "f/5.6");
    try expectField(.aperture, "F8", "f/8");
    try expectField(.aperture, "f/2.8", "f/2.8");
    for (apertures) |s| try expectField(.aperture, s, s);
    try expectField(.focal, "80mm", "80 mm");
    try expectField(.focal, "wide", null);
    try expectField(.iso, "ISO 400", "400");
    try expectField(.iso, "-1", null);
    try expectField(.date, "1998", "1998");
    try expectField(.date, "1998-10", "1998-10");
    try expectField(.date, "12.10.1998", "1998-10-12");
    try expectField(.date, "12.10.1998 9:05", "1998-10-12 09:05");
    try expectField(.date, "1998:10:12T14:05:30", "1998-10-12 14:05:30");
    try expectField(.date, "2000-02-29", "2000-02-29");
    try expectField(.date, "1999-02-29", null);
    try expectField(.date, "10/12/1998", null);
    try expectField(.date, "98", null);
    try expectField(.location, "60.1699, 24.9384", "60.169900, 24.938400");
    try expectField(.location, "-33.8688 151.2093", "-33.868800, 151.209300");
    try expectField(.location, "33.8688 S, 151.2093 E", "-33.868800, 151.209300");
    try expectField(.location, "60°10'11.64\"N 24°56'18.24\"E", "60.169900, 24.938400");
    try expectField(.location, "60.5", null);
    try expectField(.location, "Helsinki", null);
    try expectField(.location, "91, 20", null);
    try expectField(.status, "Public domain", "Public domain");
    try expectField(.status, "Mine", null);
    try expectField(.camera, " Hasselblad\n500 C/M ", "Hasselblad 500 C/M");
    try expectField(.caption, "One\nTwo", "One\nTwo");
}

test "the lens of a profile" {
    const cases = [_]struct { []const u8, []const u8, f32, []const u8, f32 }{
        .{ "Hasselblad XCD 2,8/65mm", "Hasselblad", 65, "Hasselblad", 65 },
        .{ "Zeiss Otus 1.4/85 ZF.2", "NIKON CORPORATION", 85, "Zeiss", 85 },
        .{ "Viltrox AF 56mm F1.7 E", "SONY", 56, "", 56 },
        .{ "Voigtlander VM 35mm f/1.2 Nokton II", "Leica Camera AG", 35, "Voigtländer", 35 },
        .{ "smc PENTAX-DA 50 mm F1.8", "PENTAX", 50, "Pentax", 50 },
        .{ "Sony E PZ 16-50mm F3.5-5.6 OSS II", "SONY", 16, "Sony", 0 },
        .{ "Some 18mm-55mm", "", 0, "", 0 },
        .{ "Samyang 12mm f/2 NCS CS", "Olympus", 55, "", 12 },
        .{ "Carl Zeiss Jena Biotar", "", 0, "Carl Zeiss Jena", 0 },
        .{ "Canonet", "Canon", 0, "", 0 },
        .{ "Hugo Meyer Trioplan 100mm f/2.8", "", 0, "Hugo Meyer", 100 },
        .{ "Rossetti 50mm", "", 0, "", 50 },
    };
    for (cases) |case| {
        var m: Metadata = .{};
        m.takeLens(case[0], case[1], case[2]);
        try std.testing.expectEqualStrings(case[0], m.lens.slice());
        try std.testing.expectEqualStrings(case[3], m.lens_make.slice());
        try std.testing.expectEqual(case[4], m.focal);
    }
    // What was typed stays if it was about this lens, or about none.
    var m: Metadata = .{ .focal = 35, .aperture = 8, .lens_make = line(64, "Mine") };
    m.takeLens("Viltrox 16-50mm", "SONY", 0);
    try std.testing.expect(m.focal == 35 and m.aperture == 8 and std.mem.eql(u8, m.lens_make.slice(), "Mine"));
    m.takeLens("Viltrox 20-40mm", "SONY", 0);
    try std.testing.expect(m.focal == 0 and m.aperture == 8 and m.lens_make.len == 0);
}

test "what is left out of a file" {
    var m: Metadata = .{};
    for (std.enums.values(Field)) |f| try std.testing.expect(m.set(f, switch (f) {
        .status => "Copyrighted",
        .date => "2020",
        .location => "1, 2",
        else => "100",
    }));
    try std.testing.expectEqual(m, m.only(.{}));
    try std.testing.expect(m.only(.{ .info = false, .location = false, .copyright = false }).isEmpty());
    const mine = m.only(.{ .info = false, .location = false });
    try std.testing.expect(mine.creator.len > 0 and mine.status == .copyrighted and mine.camera.len == 0 and !mine.location.known);
    const rest = m.only(.{ .copyright = false });
    try std.testing.expect(rest.copyright.len == 0 and rest.url.len == 0 and rest.film.len > 0 and rest.location.known);
}

test "what pictures have in common, and filling in some of it" {
    var a: Metadata = .{ .iso = 400 };
    try std.testing.expect(a.set(.film, "HP5") and a.set(.title, "One") and a.set(.camera, "M6"));
    var b = a;
    try std.testing.expect(b.set(.title, "Two") and b.set(.camera, ""));
    var both: Common = .of(a);
    both.add(&b);
    both.add(&a);
    try std.testing.expect(both.mixed.eql(.initMany(&.{ .title, .camera })));
    try std.testing.expectEqualStrings("HP5", both.values.film.slice());
    try std.testing.expectEqual(0, both.values.title.len + both.values.camera.len);

    // Typing the same again changes nothing, unless they differ.
    var now = both.values;
    try std.testing.expect(now.set(.film, "Tri-X") and now.set(.iso, "100"));
    try std.testing.expect(!both.isKept(&now, .film) and !both.isKept(&now, .iso));
    try std.testing.expect(now.set(.film, "HP5"));
    both.restore(&now, .iso);
    try std.testing.expect(both.isKept(&now, .film) and both.isKept(&now, .iso) and now.iso == 400);
    try std.testing.expect(now.set(.title, "") and !both.isKept(&now, .title));

    // Only what was filled in changes, and that can be with nothing.
    var filled: Filled = .{ .fields = .initMany(&.{ .film, .camera }) };
    try std.testing.expect(filled.values.set(.film, "Tri-X"));
    filled.put(&a);
    try std.testing.expectEqualStrings("Tri-X", a.film.slice());
    try std.testing.expectEqualStrings("One", a.title.slice());
    try std.testing.expect(a.camera.len == 0 and a.iso == 400);
}

test "frames are numbered one after the other" {
    var filled: Filled = .{ .fields = .initOne(.frame) };
    for ([_]struct { []const u8, usize, []const u8 }{
        .{ "1+", 0, "1" },     .{ "1+", 35, "36" }, .{ "36-", 0, "36" },
        .{ "36−", 35, "1" },
        .{ "36 -", 36, "0" },  .{ "01+", 8, "09" }, .{ "01+", 9, "10" },
        .{ "12A+", 1, "13A" }, .{ "1-", 2, "" },
        // Not to be counted.
           .{ "12A", 3, "12A" },
        .{ "", 3, "" },        .{ "+", 1, "+" },    .{ "A+", 1, "A+" },
    }) |t| {
        try std.testing.expect(filled.values.set(.frame, t[0]));
        try std.testing.expectEqualStrings(t[2], filled.at(t[1]).values.frame.slice());
    }
}
