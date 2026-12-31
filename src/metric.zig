const std = @import("std");

const health = @import("health.zig");

pub const Signal = enum { down, up };

pub const Segment = struct {
    signal: Signal,
    percent: u64,
};

pub const Row = struct {
    label: []const u8,
    percent: ?u64,
    detail: []const u8,
    state: health.State,
    history: []const ?u64 = &.{},
    segments: []const Segment = &.{},
    spark_relative: bool = false,
};

pub const Section = struct {
    id: []const u8,
    title: []const u8,
    rows: []const Row,
};

pub const Snapshot = struct {
    sections: []const Section,
    uptime_seconds: u64 = 0,
};

pub fn usedPercent(total: u64, free: u64) ?u64 {
    return scaledPercent(total -| free, total);
}

pub fn scaledPercent(value: u64, limit: u64) ?u64 {
    if (limit == 0) return null;
    if (value >= limit) return 100;
    return @intCast(@as(u128, value) * 100 / limit);
}

pub fn relativePercent(value: u64, max_value: u64) u64 {
    return scaledPercent(value, max_value) orelse 0;
}

pub fn ratePerSecond(previous: u64, current: u64, elapsed_ns: i96) u64 {
    if (elapsed_ns <= 0 or current <= previous) return 0;
    const bytes = @as(u128, current - previous);
    const elapsed = @as(u128, @intCast(elapsed_ns));
    const rate = bytes * std.time.ns_per_s / elapsed;
    return @intCast(@min(rate, std.math.maxInt(u64)));
}

test "percentages distinguish unknown capacity from zero and clamp large counters" {
    const max = std.math.maxInt(u64);
    try std.testing.expectEqual(null, usedPercent(0, 0));
    try std.testing.expectEqual(0, usedPercent(100, 101));
    try std.testing.expectEqual(25, usedPercent(100, 75));
    try std.testing.expectEqual(99, usedPercent(max, 1));
    try std.testing.expectEqual(100, scaledPercent(max, 1));
    try std.testing.expectEqual(0, relativePercent(0, 0));
}

test "ratePerSecond computes monotonic counter deltas" {
    try std.testing.expectEqual(@as(u64, 0), ratePerSecond(100, 99, std.time.ns_per_s));
    try std.testing.expectEqual(@as(u64, 0), ratePerSecond(100, 200, 0));
    try std.testing.expectEqual(@as(u64, 100), ratePerSecond(100, 200, std.time.ns_per_s));
    try std.testing.expectEqual(@as(u64, 200), ratePerSecond(100, 200, std.time.ns_per_s / 2));
}
