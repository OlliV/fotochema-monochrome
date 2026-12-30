//! The DaVinci Resolve Micro Color Panel, over USB or Bluetooth: finding it,
//! and lighting its keys. What it says and understands is in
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

const Wanted = packed struct(u32) { on: bool = false, quit: bool = false, light: u8 = usual_light, _: u22 = 0 };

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
    want(.{ .on = choice.on, .light = std.math.clamp(choice.light, min_light, max_light) });
    if (choice.on) look();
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

// ---- the panel's thread

/// The same panel is there twice while it is connected both ways.
var devices: [4]Ref = @splat(null);
var in_use: Ref = null;
/// What the panel was last told, or null if it has to be told again.
var lit: ?u8 = null;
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
    if (in_use == device) in_use = null; // there is nothing left to close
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
    in_use = device;
    lit = null;
    return true;
}

/// Leaves the panel as it is when no program uses it: every light off, and no
/// session. It has no command to reset it, so each has to be put back.
fn letGo() void {
    if (in_use == null) return;
    _ = send(output, &.{ report_indicators, 0, 0, 0, 0, 0, 0 });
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

const Battery = struct { percent: u8 = State.unknown, charging: bool = false };

fn parseBattery(report: []const u8) Battery {
    if (report.len < 3 or report[0] != report_battery or report[2] > 100) return .{};
    return .{ .percent = report[2], .charging = report[1] == 1 };
}

test lightReport {
    try std.testing.expectEqual([3]u8{ 0x03, 0x3c, 0x3c }, lightReport(60));
    try std.testing.expectEqual([3]u8{ 0x03, 100, 100 }, lightReport(255));
}

test parseBattery {
    try std.testing.expectEqual(Battery{ .percent = 99, .charging = true }, parseBattery(&.{ 0x08, 0x01, 0x63 }));
    try std.testing.expectEqual(Battery{ .percent = 94 }, parseBattery(&.{ 0x08, 0x00, 0x5e }));
    try std.testing.expectEqual(Battery{}, parseBattery(&.{ 0x08, 0x00 }));
    try std.testing.expectEqual(Battery{}, parseBattery(&.{}));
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
extern fn IOHIDDeviceGetProperty(Ref, Ref) Ref;
extern fn IOHIDDeviceSetReport(Ref, c_uint, c_long, [*]const u8, c_long) c_int;
extern fn IOHIDDeviceGetReport(Ref, c_uint, c_long, [*]u8, *c_long) c_int;
