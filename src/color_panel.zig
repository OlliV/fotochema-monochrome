//! The DaVinci Resolve Micro Color Panel, over USB or Bluetooth: finding it,
//! and lighting its keys, and what is turned and pressed on it. What it says and understands is in
//! docs/color-panel.md. macOS shows both kinds of connection as the same HID
//! device, so no driver software is needed.
//!
//! All that talks to the panel is on a thread of its own, as an answer over
//! Bluetooth can take a while. The main thread leaves what it wants in `wanted`
//! and reads how things are from `state`.
const std = @import("std");
const c = @import("c");
const log = std.log.scoped(.color_panel);

/// How bright the white lights of the keys can be made here, in percent. The
/// panel goes down to 0, but then the keys can't be read in the dark.
pub const min_light = 5;
pub const max_light = 100;
pub const usual_light = 60;

/// From the Settings window.
pub const Choice = struct { on: bool = false, light: u8 = usual_light };

pub const State = packed struct(u32) {
    link: Link = .none,
    use: Use = .off,
    /// Percent, or `unknown`.
    battery: u8 = unknown,
    charging: bool = false,
    _: u7 = 0,

    pub const Link = enum(u8) { none, usb, bluetooth };
    pub const Use = enum(u8) { off, on, taken, silent };
    pub const unknown = 0xff;

    /// In words, for the Settings window. In `buf`.
    pub fn describe(s: State, on: bool, buf: []u8) []const u8 {
        const over = switch (s.link) {
            .none => return print(buf, "{s}", .{if (on) "On, but no panel is connected." else "No panel is connected."}),
            .usb => "USB",
            .bluetooth => "Bluetooth",
        };
        if (!on) return print(buf, "Off. A panel is connected over {s}.", .{over});
        return switch (s.use) {
            .off => print(buf, "Found a panel, connected over {s}.", .{over}),
            .taken => print(buf, "Another program has the panel to itself. Quit it, then come back to this app.", .{}),
            .silent => print(buf, "The panel is connected over {s}, but doesn’t respond.", .{over}),
            .on => if (s.battery == unknown)
                print(buf, "On. Connected over {s}.", .{over})
            else
                print(buf, "On. Connected over {s}, battery at {d}%{s}.", .{ over, s.battery, if (s.charging) ", charging" else "" }),
        };
    }

    fn print(buf: []u8, comptime format: []const u8, args: anytype) []const u8 {
        return std.fmt.bufPrint(buf, format, args) catch "";
    }
};

const Wanted = packed struct(u32) { on: bool = false, quit: bool = false, light: u8 = usual_light, lights: Lights = .{}, _: u6 = 0 };

var wanted: std.atomic.Value(u32) = .init(@bitCast(Wanted{}));
var current: std.atomic.Value(u32) = .init(@bitCast(State{}));
var loop: std.atomic.Value(?*anyopaque) = .init(null);
var ended: std.atomic.Value(bool) = .init(false);
/// Main thread only.
var started = false;
var wake_up: Ref = null;

// ---- main thread

pub fn state() State {
    return @bitCast(current.load(.acquire));
}

/// Look for panels from now on, without using them.
pub fn look() void {
    if (started) return;
    var context: CFRunLoopSourceContext = .{ .perform = woken };
    wake_up = CFRunLoopSourceCreate(null, 0, &context) orelse return;
    const thread = std.Thread.spawn(.{}, run, .{}) catch |e| {
        log.warn("can't look for a color panel: {s}", .{@errorName(e)});
        return;
    };
    thread.detach();
    started = true;
}

/// Follow the settings. Again with the same tries a panel that another program had.
pub fn set(choice: Choice) void {
    var w = asked();
    w.on = choice.on;
    w.light = std.math.clamp(choice.light, min_light, max_light);
    want(w);
    if (choice.on) look();
}

/// Light these keys, and no others.
pub fn show(lights: Lights) void {
    var w = asked();
    if (w.lights == lights) return;
    w.lights = lights;
    want(w);
}

/// Before the app quits: the lights go out. Doesn't wait long for a panel that
/// has stopped answering.
pub fn end(io: std.Io) void {
    if (!started) return;
    want(.{ .quit = true });
    for (0..200) |_| {
        if (ended.load(.acquire)) return;
        io.sleep(.fromMilliseconds(5), .awake) catch return;
    }
}

fn want(w: Wanted) void {
    wanted.store(@bitCast(w), .release);
    if (!started) return;
    // Before the thread has its loop, the signal waits for it.
    CFRunLoopSourceSignal(wake_up);
    if (loop.load(.acquire)) |l| CFRunLoopWakeUp(l);
}

// ---- what is done on the panel

/// A knob, a ring or a ball, each kind in the order of the reports.
pub const Dial = enum(u8) {
    y_lift,
    y_gamma,
    y_gain,
    contrast,
    pivot,
    mid_detail,
    color_boost,
    shadows,
    highlights,
    saturation,
    hue,
    lum_mix,
    left_ring,
    middle_ring,
    right_ring,
    left_ball,
    middle_ball,
    right_ball,

    pub const knobs = 12;
    const rings = @backingInt(Dial.left_ring);
    const balls = @backingInt(Dial.left_ball);

    pub fn isBall(d: Dial) bool {
        return @backingInt(d) >= balls;
    }

    /// Which of the three trackballs with a ring it is part of.
    pub fn wheel(d: Dial) ?usize {
        const i: usize = @backingInt(d);
        return if (i < rings) null else (i - rings) % 3;
    }

    /// How much its numbers count, for all to be as quick as a knob. Going by
    /// how fast they came in when turned briskly.
    fn weight(d: Dial) f32 {
        return if (@backingInt(d) < knobs) 1 else if (d.isBall()) 0.4 else 5;
    }
};

/// Bits of the report on buttons. The first are the knobs, pressed.
pub const Button = enum(u6) {
    y_lift,
    y_gamma,
    y_gain,
    contrast,
    pivot,
    mid_detail,
    color_boost,
    shadows,
    highlights,
    saturation,
    hue,
    lum_mix,
    auto_color,
    offset,
    copy,
    paste,
    undo,
    redo,
    delete,
    reset,
    bypass,
    disable,
    user,
    loop,
    shift_up,
    shift_down,
    play_still,
    wipe_still,
    grab_still,
    h_lite,
    viewer,
    cursor,
    select,
    reset_lift,
    reset_gamma,
    reset_gain,
    add_node,
    add_window,
    add_keyframe,
    prev_still,
    next_still,
    prev_keyframe,
    next_keyframe,
    prev_node,
    next_node,
    prev_frame,
    next_frame,
    prev_clip,
    next_clip,
    play_backward,
    play_forward,
    stop,

    pub fn bit(b: Button) u64 {
        return @as(u64, 1) << @backingInt(b);
    }
};

/// The red and green lights, in the order of their bits.
pub const Lights = packed struct(u16) {
    bypass: bool = false,
    user: bool = false,
    offset: bool = false,
    disable: bool = false,
    shift_up: bool = false,
    shift_down: bool = false,
    play_still: bool = false,
    wipe_still: bool = false,
    h_lite: bool = false,
    _: u1 = 0,
    cursor: bool = false,
    __: u5 = 0,
};

pub const Event = struct {
    /// Seconds, only to compare with those of other events.
    at: f64 = 0,
    what: What,

    pub const What = union(enum) {
        turn: struct { dial: Dial, by: i32 },
        /// Of a ball, to the right and away from the user.
        roll: struct { dial: Dial, x: i32, y: i32 },
        /// All that are held now.
        buttons: u64,
    };
};

/// From the thread of the panel, which only moves `head`, to the main thread,
/// which only moves `tail`.
var queue: [256]Event = undefined;
var head: std.atomic.Value(u32) = .init(0);
var tail: std.atomic.Value(u32) = .init(0);

/// The next thing that was done. Main thread only.
pub fn next() ?Event {
    const t = tail.load(.monotonic);
    if (t == head.load(.acquire)) return null;
    const e = queue[t % queue.len];
    tail.store(t +% 1, .release);
    return e;
}

/// If the main thread is so far behind that there is no room, it is lost.
fn put(e: Event) void {
    const h = head.load(.monotonic);
    if (h -% tail.load(.acquire) >= queue.len) return;
    queue[h % queue.len] = e;
    head.store(h +% 1, .release);
    c.fc_wake();
}

var incoming: [128]u8 = undefined;

fn received(_: Ref, result: c_int, _: Ref, _: c_uint, _: u32, report: [*]const u8, len: c_long) callconv(.c) void {
    if (result == 0 and len > 0) receive(report[0..@intCast(len)]);
}

/// Hands on what a report says. Scripts, which have no panel, come in here.
pub fn receive(report: []const u8) void {
    const at = CFAbsoluteTimeGetCurrent();
    var it: Decoder = .{ .report = report };
    while (it.next()) |what| put(.{ .at = at, .what = what });
}

const Decoder = struct {
    report: []const u8,
    i: usize = 0,

    fn next(d: *Decoder) ?Event.What {
        if (d.report.len == 0) return null;
        const body = d.report[1..];
        switch (d.report[0]) {
            report_buttons => if (d.i == 0 and body.len >= 8) {
                d.i = 1;
                return .{ .buttons = std.mem.readInt(u64, body[0..8], .little) };
            },
            // x, y and ring of each trackball, first the ball and then the ring.
            report_balls => while (d.i < 6) {
                const i = d.i;
                d.i += 1;
                const at = i / 2 * 3;
                if (i % 2 == 0) {
                    const x = number(body, at) orelse return null;
                    const y = number(body, at + 1) orelse return null;
                    // The panel counts to the left and towards the user.
                    if (x != 0 or y != 0) return .{ .roll = .{ .dial = @fromBackingInt(@intCast(Dial.balls + i / 2)), .x = -%x, .y = -%y } };
                } else {
                    const by = number(body, at + 2) orelse return null;
                    if (by != 0) return .{ .turn = .{ .dial = @fromBackingInt(@intCast(Dial.rings + i / 2)), .by = by } };
                }
            },
            report_knobs => while (d.i < Dial.knobs) {
                const i = d.i;
                d.i += 1;
                const by = number(body, i) orelse return null;
                if (by != 0) return .{ .turn = .{ .dial = @fromBackingInt(@intCast(i)), .by = by } };
            },
            else => {},
        }
        return null;
    }

    fn number(body: []const u8, i: usize) ?i32 {
        if (body.len < i * 4 + 4) return null;
        return std.mem.readInt(i32, body[i * 4 ..][0..4], .little);
    }
};

/// How a report says it, for scripts and tests. In `buf`.
pub fn encode(what: Event.What, buf: *[65]u8) []const u8 {
    @memset(buf, 0);
    switch (what) {
        .buttons => |held| {
            buf[0] = report_buttons;
            std.mem.writeInt(u64, buf[1..9], held, .little);
            return buf[0..9];
        },
        .roll => |r| {
            const i = (@as(usize, @backingInt(r.dial)) - Dial.balls) * 3;
            buf[0] = report_balls;
            std.mem.writeInt(i32, buf[1 + i * 4 ..][0..4], -%r.x, .little);
            std.mem.writeInt(i32, buf[5 + i * 4 ..][0..4], -%r.y, .little);
            return buf[0..37];
        },
        .turn => |t| {
            const d: usize = @backingInt(t.dial);
            const ring = d >= Dial.knobs;
            const i = if (ring) (d - Dial.knobs) * 3 + 2 else d;
            buf[0] = if (ring) report_balls else report_knobs;
            std.mem.writeInt(i32, buf[1 + i * 4 ..][0..4], t.by, .little);
            return buf[0..@as(usize, if (ring) 37 else 65)];
        },
    }
}

/// How far a turn goes. A fast one counts for more than a slow one of the same
/// length, as in Resolve. That goes by time and not by report, since they come
/// more often over USB than over Bluetooth.
pub const Pace = struct {
    at: f64 = 0,
    /// Of the numbers in the reports, per second.
    speed: f32 = 0,

    /// After which a turn begins anew, slowly.
    const pause = 0.2;
    /// Up to here every bit counts the same.
    const slow = 150_000;
    const most = 8;
    /// Of the whole range of a slider, for each that the reports count.
    const share = 0.02 / 360_000.0;

    /// The share of the range of a slider that this goes.
    pub fn go(p: *Pace, dial: Dial, by: i32, at: f64) f32 {
        const amount = @as(f32, @floatFromInt(by)) * dial.weight();
        return amount * share * p.gain(@abs(amount), at);
    }

    /// The same for a ball, to the right and away from the user.
    pub fn roll(p: *Pace, dial: Dial, x: i32, y: i32, at: f64) [2]f32 {
        const v: [2]f32 = .{ @as(f32, @floatFromInt(x)) * dial.weight(), @as(f32, @floatFromInt(y)) * dial.weight() };
        const k = share * p.gain(@sqrt(v[0] * v[0] + v[1] * v[1]), at);
        return .{ v[0] * k, v[1] * k };
    }

    fn gain(p: *Pace, amount: f32, at: f64) f32 {
        const since = at - p.at;
        if (since > pause or since < 0) p.speed = 0;
        // Reports can arrive in bunches, which isn't being fast.
        const dt: f32 = @floatCast(std.math.clamp(since, 0.008, 0.04));
        p.speed += (amount / dt - p.speed) * (1 - @exp(-dt / 0.06));
        p.at = at;
        return std.math.clamp(std.math.pow(f32, p.speed / slow, 0.6), 1, most);
    }
};

// ---- the panel's thread

/// The same panel is there twice while it is connected both ways.
var devices: [4]Ref = @splat(null);
var in_use: Ref = null;
/// What the panel was last told, or null if it has to be told again.
var lit: ?u8 = null;
var shown: ?Lights = null;
var now: State = .{};

/// The panel forgets the light if it isn't repeated. Resolve does so every 30 s.
const refresh_seconds = 20;

fn run() void {
    defer ended.store(true, .release);
    const l = CFRunLoopGetCurrent();
    CFRunLoopAddSource(l, wake_up, kCFRunLoopDefaultMode);
    const timer = CFRunLoopTimerCreate(null, CFAbsoluteTimeGetCurrent() + refresh_seconds, refresh_seconds, 0, 0, refresh, null);
    CFRunLoopAddTimer(l, timer, kCFRunLoopDefaultMode);

    const manager = IOHIDManagerCreate(null, 0);
    const ids = CFDictionaryCreateMutable(null, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    for ([_][*:0]const u8{ "VendorID", "ProductID" }, [_]c_int{ vendor, product }) |key, id| {
        const k = string(key);
        defer CFRelease(k);
        const number = CFNumberCreate(null, cf_int, &id);
        defer CFRelease(number);
        CFDictionarySetValue(ids, k, number);
    }
    IOHIDManagerSetDeviceMatching(manager, ids);
    CFRelease(ids);
    IOHIDManagerRegisterDeviceMatchingCallback(manager, found, null);
    IOHIDManagerRegisterDeviceRemovalCallback(manager, lost, null);
    // Not opened as a whole: that would open panels that aren't to be used.
    IOHIDManagerScheduleWithRunLoop(manager, l, kCFRunLoopDefaultMode);

    loop.store(l, .release);
    while (!asked().quit) _ = CFRunLoopRunInMode(kCFRunLoopDefaultMode, 3600, 1);
    letGo();
}

fn asked() Wanted {
    return @bitCast(wanted.load(.acquire));
}

fn woken(_: Ref) callconv(.c) void {
    follow();
}

fn refresh(_: Ref, _: Ref) callconv(.c) void {
    lit = null;
    shown = null;
    follow();
}

fn found(_: Ref, _: c_int, _: Ref, device: Ref) callconv(.c) void {
    for (&devices) |*d| if (d.* == null) {
        d.* = device;
        break;
    };
    follow();
}

fn lost(_: Ref, _: c_int, _: Ref, device: Ref) callconv(.c) void {
    for (&devices) |*d| if (d.* == device) {
        d.* = null;
    };
    if (in_use == device) {
        in_use = null; // there is nothing left to close
        put(.{ .what = .{ .buttons = 0 } });
    }
    follow();
}

/// Brings the panel in line with what is wanted.
fn follow() void {
    const w = asked();
    if (w.quit) return; // `run` sees to it
    var best: Ref = null;
    var link: State.Link = .none;
    // USB is quicker, and what someone plugs in is what they want to use.
    for (devices) |d| if (d != null and link != .usb) {
        best = d;
        link = if (isUsb(d)) .usb else .bluetooth;
    };
    if (in_use != null and (!w.on or in_use != best)) letGo();
    now.link = link;
    if (best == null or !w.on) {
        now = .{ .link = link };
    } else if (in_use != null or take(best)) {
        if (lit == null) {
            now.use = if (send(feature, &.{ report_session, 1 }) and send(feature, &lightReport(w.light))) .on else .silent;
            if (now.use == .on) lit = w.light;
            readBattery();
        } else if (lit != w.light) {
            now.use = if (send(feature, &lightReport(w.light))) .on else .silent;
            lit = if (now.use == .on) w.light else null;
        }
        if (now.use == .on and shown != w.lights) {
            shown = if (send(output, &lightsReport(w.lights))) w.lights else null;
        }
    }
    const bits: u32 = @bitCast(now);
    if (current.swap(bits, .acq_rel) != bits) c.fc_color_panel_changed();
}

/// Shared with other programs, so that this one doesn't take the panel away
/// from Resolve.
fn take(device: Ref) bool {
    const result = IOHIDDeviceOpen(device, 0);
    if (result != 0) {
        now = .{ .link = now.link, .use = if (result == exclusive_access) .taken else .silent };
        if (now.use == .silent) log.warn("can't open the color panel: 0x{x}", .{@as(u32, @bitCast(result))});
        return false;
    }
    IOHIDDeviceRegisterInputReportCallback(device, &incoming, incoming.len, received, null);
    in_use = device;
    lit = null;
    shown = null;
    return true;
}

/// Leaves the panel as it is when no program uses it: every light off, and no
/// session. It has no command to reset it, so each has to be put back.
fn letGo() void {
    if (in_use == null) return;
    IOHIDDeviceRegisterInputReportCallback(in_use, &incoming, incoming.len, null, null);
    put(.{ .what = .{ .buttons = 0 } }); // nothing is held any more
    _ = send(output, &lightsReport(.{}));
    _ = send(feature, &lightReport(0));
    _ = send(feature, &.{ report_session, 0 });
    _ = IOHIDDeviceClose(in_use, 0);
    in_use = null;
    lit = null;
}

fn send(kind: c_uint, report: []const u8) bool {
    const result = IOHIDDeviceSetReport(in_use, kind, report[0], report.ptr, @intCast(report.len));
    if (result != 0) log.warn("the color panel didn't take report {d}: 0x{x}", .{ report[0], @as(u32, @bitCast(result)) });
    return result == 0;
}

fn readBattery() void {
    var report: [3]u8 = .{ report_battery, 0, 0 };
    var len: c_long = report.len;
    if (IOHIDDeviceGetReport(in_use, feature, report_battery, &report, &len) != 0) len = 0;
    const b = parseBattery(report[0..@intCast(std.math.clamp(len, 0, report.len))]);
    now.battery = b.percent;
    now.charging = b.charging;
}

fn isUsb(device: Ref) bool {
    const key = string("Transport");
    defer CFRelease(key);
    const usb = string("USB");
    defer CFRelease(usb);
    const transport = IOHIDDeviceGetProperty(device, key) orelse return false;
    return CFEqual(transport, usb) != 0;
}

fn string(text: [*:0]const u8) Ref {
    return CFStringCreateWithCString(null, text, cf_utf8);
}

// ---- reports, each starting with its number

const vendor = 0x1edb;
const product = 0xda0f;

const report_buttons = 0x02;
const report_balls = 0x05;
const report_knobs = 0x06;
const report_light = 0x03;
/// The red and green lights of ten keys, a bit each.
const report_indicators = 0x04;
const report_battery = 0x08;
const report_session = 0x0a;

/// More than 100 would start again from dark.
fn lightReport(percent: u8) [3]u8 {
    const p = @min(percent, 100);
    return .{ report_light, p, p };
}

fn lightsReport(lights: Lights) [7]u8 {
    var report: [7]u8 = @splat(0);
    report[0] = report_indicators;
    std.mem.writeInt(u16, report[1..3], @bitCast(lights), .little);
    return report;
}

const Battery = struct { percent: u8 = State.unknown, charging: bool = false };

fn parseBattery(report: []const u8) Battery {
    if (report.len < 3 or report[0] != report_battery or report[2] > 100) return .{};
    return .{ .percent = report[2], .charging = report[1] == 1 };
}

test lightReport {
    try std.testing.expectEqual([3]u8{ 0x03, 0x3c, 0x3c }, lightReport(60));
    try std.testing.expectEqual([3]u8{ 0x03, 100, 100 }, lightReport(255));
}

test lightsReport {
    const all: Lights = .{ .bypass = true, .user = true, .offset = true, .disable = true, .shift_up = true, .shift_down = true, .play_still = true, .wipe_still = true, .h_lite = true, .cursor = true };
    try std.testing.expectEqual([7]u8{ 0x04, 0xff, 0x05, 0, 0, 0, 0 }, lightsReport(all));
    try std.testing.expectEqual([7]u8{ 0x04, 0x08, 0, 0, 0, 0, 0 }, lightsReport(.{ .disable = true }));
}

test parseBattery {
    try std.testing.expectEqual(Battery{ .percent = 99, .charging = true }, parseBattery(&.{ 0x08, 0x01, 0x63 }));
    try std.testing.expectEqual(Battery{ .percent = 94 }, parseBattery(&.{ 0x08, 0x00, 0x5e }));
    try std.testing.expectEqual(Battery{}, parseBattery(&.{ 0x08, 0x00 }));
    try std.testing.expectEqual(Battery{}, parseBattery(&.{}));
}

fn expectDecoded(expected: []const Event.What, report: []const u8) !void {
    var it: Decoder = .{ .report = report };
    for (expected) |e| try std.testing.expectEqual(e, it.next().?);
    try std.testing.expectEqual(null, it.next());
}

test "reports of buttons, knobs and rings" {
    try expectDecoded(&.{.{ .buttons = Button.offset.bit() }}, &.{ 0x02, 0, 0x20, 0, 0, 0, 0, 0, 0 });
    try expectDecoded(&.{.{ .turn = .{ .dial = .left_ring, .by = 4096 } }}, &([_]u8{0x05} ++ @as([8]u8, @splat(0)) ++ [_]u8{ 0, 0x10, 0, 0 } ++ @as([24]u8, @splat(0))));
    // A ball is one movement, and its ring another.
    try expectDecoded(&.{ .{ .roll = .{ .dial = .left_ball, .x = -4096, .y = 4096 } }, .{ .turn = .{ .dial = .left_ring, .by = 4096 } } }, &([_]u8{ 0x05, 0, 0x10, 0, 0, 0, 0xf0, 0xff, 0xff, 0, 0x10, 0, 0 } ++ @as([24]u8, @splat(0))));
    // Two knobs at once, one of them to the left.
    try expectDecoded(&.{ .{ .turn = .{ .dial = .y_lift, .by = 360 } }, .{ .turn = .{ .dial = .y_gamma, .by = -360 } } }, &([_]u8{ 0x06, 0x68, 0x01, 0, 0, 0x98, 0xfe, 0xff, 0xff } ++ @as([56]u8, @splat(0))));
    for ([_][]const u8{ &.{}, &.{ 0x02, 1 }, &.{ 0x06, 1, 0 }, &.{ 0x08, 0, 90 } }) |report| try expectDecoded(&.{}, report);
    try std.testing.expectEqual(33, @backingInt(Button.reset_lift));
    try std.testing.expectEqual(51, @backingInt(Button.stop));
}

test encode {
    var buf: [65]u8 = undefined;
    for (std.enums.values(Dial)) |d| {
        const what: Event.What = if (d.isBall()) .{ .roll = .{ .dial = d, .x = 0, .y = -8192 } } else .{ .turn = .{ .dial = d, .by = -7200 } };
        try expectDecoded(&.{what}, encode(what, &buf));
    }
    try expectDecoded(&.{.{ .buttons = Button.stop.bit() }}, encode(.{ .buttons = Button.stop.bit() }, &buf));
}

fn turned(dial: Dial, reports: usize, by: i32, every: f64) f32 {
    var p: Pace = .{};
    var sum: f32 = 0;
    for (0..reports) |i| sum += p.go(dial, by, 100 + every * @as(f64, @floatFromInt(i)));
    return sum;
}

test Pace {
    // Slowly, each bit counts the same, whichever way it is turned.
    try std.testing.expectApproxEqAbs(0.02, turned(.contrast, 100, 3600, 0.024), 0.0005);
    try std.testing.expectApproxEqAbs(-0.02, turned(.contrast, 100, -3600, 0.024), 0.0005);
    // The same way, but ten times as fast.
    const fast = turned(.contrast, 10, 36_000, 0.024);
    try std.testing.expect(fast > 0.05 and fast < 0.09);
    // USB sends more reports than Bluetooth for the same turn.
    try std.testing.expectApproxEqRel(turned(.contrast, 50, 30_000, 0.03), turned(.contrast, 150, 10_000, 0.01), 0.1);
}

test "what the Settings window says" {
    var buf: [160]u8 = undefined;
    const s: State = .{ .link = .bluetooth, .use = .on, .battery = 94 };
    try std.testing.expectEqualStrings("On. Connected over Bluetooth, battery at 94%.", s.describe(true, &buf));
    try std.testing.expectEqualStrings("Off. A panel is connected over Bluetooth.", s.describe(false, &buf));
    const usb: State = .{ .link = .usb, .use = .on, .battery = 99, .charging = true };
    try std.testing.expectEqualStrings("On. Connected over USB, battery at 99%, charging.", usb.describe(true, &buf));
    try std.testing.expectEqualStrings("On, but no panel is connected.", (State{}).describe(true, &buf));
}

// ---- CoreFoundation and IOKit, as far as needed

const Ref = ?*anyopaque;

const cf_int = 9; // kCFNumberIntType
const cf_utf8 = 0x08000100;
const output = 1; // kIOHIDReportTypeOutput
const feature = 2; // kIOHIDReportTypeFeature
const exclusive_access: c_int = @bitCast(@as(u32, 0xe00002c5)); // kIOReturnExclusiveAccess

const CFRunLoopSourceContext = extern struct {
    version: c_long = 0,
    info: Ref = null,
    retain: Ref = null,
    release: Ref = null,
    copyDescription: Ref = null,
    equal: Ref = null,
    hash: Ref = null,
    schedule: Ref = null,
    cancel: Ref = null,
    perform: *const fn (Ref) callconv(.c) void,
};

extern const kCFRunLoopDefaultMode: Ref;
extern const kCFTypeDictionaryKeyCallBacks: u8;
extern const kCFTypeDictionaryValueCallBacks: u8;
extern fn CFRelease(Ref) void;
extern fn CFEqual(Ref, Ref) u8;
extern fn CFStringCreateWithCString(Ref, [*:0]const u8, u32) Ref;
extern fn CFNumberCreate(Ref, c_long, *const anyopaque) Ref;
extern fn CFDictionaryCreateMutable(Ref, c_long, *const anyopaque, *const anyopaque) Ref;
extern fn CFDictionarySetValue(Ref, Ref, Ref) void;
extern fn CFAbsoluteTimeGetCurrent() f64;
extern fn CFRunLoopGetCurrent() Ref;
extern fn CFRunLoopRunInMode(Ref, f64, u8) i32;
extern fn CFRunLoopWakeUp(Ref) void;
extern fn CFRunLoopSourceCreate(Ref, c_long, *CFRunLoopSourceContext) Ref;
extern fn CFRunLoopSourceSignal(Ref) void;
extern fn CFRunLoopAddSource(Ref, Ref, Ref) void;
extern fn CFRunLoopTimerCreate(Ref, f64, f64, c_ulong, c_long, *const fn (Ref, Ref) callconv(.c) void, Ref) Ref;
extern fn CFRunLoopAddTimer(Ref, Ref, Ref) void;
const DeviceCallback = *const fn (Ref, c_int, Ref, Ref) callconv(.c) void;
extern fn IOHIDManagerCreate(Ref, u32) Ref;
extern fn IOHIDManagerSetDeviceMatching(Ref, Ref) void;
extern fn IOHIDManagerRegisterDeviceMatchingCallback(Ref, DeviceCallback, Ref) void;
extern fn IOHIDManagerRegisterDeviceRemovalCallback(Ref, DeviceCallback, Ref) void;
extern fn IOHIDManagerScheduleWithRunLoop(Ref, Ref, Ref) void;
extern fn IOHIDDeviceOpen(Ref, u32) c_int;
extern fn IOHIDDeviceClose(Ref, u32) c_int;
const ReportCallback = *const fn (Ref, c_int, Ref, c_uint, u32, [*]const u8, c_long) callconv(.c) void;
extern fn IOHIDDeviceRegisterInputReportCallback(Ref, [*]u8, c_long, ?ReportCallback, Ref) void;
extern fn IOHIDDeviceGetProperty(Ref, Ref) Ref;
extern fn IOHIDDeviceSetReport(Ref, c_uint, c_long, [*]const u8, c_long) c_int;
extern fn IOHIDDeviceGetReport(Ref, c_uint, c_long, [*]u8, *c_long) c_int;

/// A ball and the ring around it. Moving one shakes the other a little, so
/// only the one that is really moved counts.
pub const Wheel = struct {
    /// How much each moved lately, first the ball.
    moved: [2]f32 = @splat(0),
    holder: ?u1 = null,
    at: f64 = 0,

    /// Seconds after which a movement is mostly forgotten.
    const memory = 0.15;
    /// And after which either may begin.
    const rest = 0.5;

    /// Whether to go by this movement. `least` is how much it takes to begin.
    pub fn takes(w: *Wheel, dial: Dial, distance: f32, at: f64, least: f32) bool {
        const past = @max(0, at - w.at);
        w.at = at;
        if (past > rest) w.holder = null;
        for (&w.moved) |*m| m.* *= @exp(-@as(f32, @floatCast(@min(past, 10))) / memory);
        const me: u1 = if (dial.isBall()) 0 else 1;
        w.moved[me] += distance * dial.weight();
        if (w.holder == me) return true;
        if (w.moved[me] < least or w.moved[me] <= 2 * w.moved[1 - me]) return false;
        w.holder = me;
        return true;
    }
};

test Wheel {
    var w: Wheel = .{};
    var at: f64 = 100;
    // A roll with a shaking ring.
    for (0..20) |i| {
        try std.testing.expect(w.takes(.left_ball, 100_000, at, 10_000));
        if (i % 3 == 0) try std.testing.expect(!w.takes(.left_ring, 4096, at, 0));
        at += 0.01;
    }
    // The ring is turned right after, and the ball touched meanwhile.
    var taken: usize = 0;
    for (0..60) |_| {
        if (w.takes(.left_ring, 20_000, at, 0)) taken += 1;
        at += 0.01;
    }
    try std.testing.expect(taken > 40);
    try std.testing.expect(!w.takes(.left_ball, 100_000, at, 10_000));
    // After a rest the smallest turn counts, but not the lightest touch.
    at += 1;
    try std.testing.expect(!w.takes(.left_ball, 4096, at, 10_000));
    at += 1;
    try std.testing.expect(w.takes(.left_ring, 4096, at, 0));
    try std.testing.expectEqual(2, Dial.right_ball.wheel());
    try std.testing.expectEqual(null, Dial.lum_mix.wheel());
}
