const std = @import("std");
const Io = std.Io;

pub const download_marker = "\u{25BC}";
pub const upload_marker = "\u{25B2}";

pub fn bytes(buf: []u8, n: u64) []const u8 {
    return binarySize(buf, n, &.{ " B", " KiB", " MiB", " GiB", " TiB", " PiB", " EiB" });
}

fn compactBytesPerSecond(buf: []u8, n: u64) []const u8 {
    return binarySize(buf, n, &.{ "B/s", "K/s", "M/s", "G/s", "T/s", "P/s", "E/s" });
}

fn binarySize(buf: []u8, n: u64, units: []const []const u8) []const u8 {
    if (n < 1024) return std.mem.print(buf, "{d}{s}", .{ n, units[0] }) catch "?";
    var value: f64 = @floatFromInt(n);
    var unit: usize = 0;
    while (value >= 1024.0 and unit + 1 < units.len) : (unit += 1) value /= 1024.0;
    return std.mem.print(buf, "{d:.1}{s}", .{ value, units[unit] }) catch "?";
}

pub fn transferSpeeds(w: *Io.Writer, down: u64, up: u64) !void {
    var down_buf: [24]u8 = undefined;
    var up_buf: [24]u8 = undefined;
    try w.print("{s} {s} {s} {s}", .{
        download_marker,
        compactBytesPerSecond(&down_buf, down),
        upload_marker,
        compactBytesPerSecond(&up_buf, up),
    });
}

pub fn milliCelsius(buf: []u8, milli: i64) []const u8 {
    const negative = milli < 0;
    const abs = @abs(milli);
    const whole = abs / 1000;
    const tenth = (abs % 1000) / 100;
    const sign = if (negative) "-" else "";
    return std.mem.print(buf, "{s}{d}.{d} °C", .{ sign, whole, tenth }) catch "? °C";
}

pub fn uptime(buf: []u8, seconds: u64) []const u8 {
    if (seconds == 0) return "uptime unknown";
    const days = seconds / 86_400;
    const hours = (seconds % 86_400) / 3_600;
    const mins = (seconds % 3_600) / 60;
    return std.mem.print(buf, "up {d}d {d}h {d}m", .{ days, hours, mins }) catch "up";
}

pub fn parseMemKb(text: []const u8, key: []const u8) u64 {
    const idx = std.mem.find(u8, text, key) orelse return 0;
    const rest = std.mem.trimStart(u8, text[idx + key.len ..], " \t");
    const end = std.mem.findAny(u8, rest, " \t\n") orelse rest.len;
    return std.fmt.parseInt(u64, rest[0..end], 10) catch 0;
}

pub fn escape(w: *Io.Writer, s: []const u8) !void {
    for (s) |c| switch (c) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        '\'' => try w.writeAll("&#39;"),
        0...0x1f, 0x7f => try w.writeByte(' '),
        else => try w.writeByte(c),
    };
}

test "binary units and compact transfer rates use the correct scales" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("512 B", bytes(&buf, 512));
    try std.testing.expectEqualStrings("1.0 KiB", bytes(&buf, 1024));
    try std.testing.expectEqualStrings("1.5 GiB", bytes(&buf, 1536 * 1024 * 1024));
    try std.testing.expectEqualStrings("0B/s", compactBytesPerSecond(&buf, 0));
    try std.testing.expectEqualStrings("1.5M/s", compactBytesPerSecond(&buf, 1536 * 1024));
}

test "sensor readings and uptime preserve signs and rollovers" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("42.1 °C", milliCelsius(&buf, 42123));
    try std.testing.expectEqualStrings("-0.5 °C", milliCelsius(&buf, -500));
    try std.testing.expectEqualStrings("uptime unknown", uptime(&buf, 0));
    try std.testing.expectEqualStrings("up 1d 1h 1m", uptime(&buf, 86_400 + 3_600 + 60));
}

test "memory values are read by key" {
    const text = "MemTotal: 16307200 kB\nMemAvailable: 8000000 kB\n";
    try std.testing.expectEqual(8000000, parseMemKb(text, "MemAvailable:"));
    try std.testing.expectEqual(0, parseMemKb(text, "Missing:"));
}

test "escaping protects HTML and keeps each SSE payload on one line" {
    var buf: [80]u8 = undefined;
    var writer = Io.Writer.fixed(&buf);
    try escape(&writer, "<a href=\"x\">&'\nline2\r\t\x00");
    try std.testing.expectEqualStrings("&lt;a href=&quot;x&quot;&gt;&amp;&#39; line2   ", writer.buffered());
}
