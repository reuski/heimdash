const std = @import("std");

pub const Thresholds = struct {
    warn: u8 = 80,
    critical: u8 = 90,
};

pub const MountThreshold = struct {
    mount: []const u8,
    warn: u8 = 80,
    critical: u8 = 90,
};

pub const Config = struct {
    cpu: Thresholds = .{ .warn = 75, .critical = 90 },
    memory: Thresholds = .{ .warn = 80, .critical = 90 },
    disk: Thresholds = .{ .warn = 80, .critical = 90 },
    disks: []const MountThreshold = &.{},
    temperature: Thresholds = .{ .warn = 75, .critical = 85 },
    disk_temperature: Thresholds = .{ .warn = 70, .critical = 80 },
    pressure: Thresholds = .{ .warn = 25, .critical = 50 },
};

pub const State = enum { ok, warn, critical, unknown };

pub fn classify(pct: ?u64, t: Thresholds) State {
    const p = pct orelse return .unknown;
    if (p >= @as(u64, t.critical)) return .critical;
    if (p >= @as(u64, t.warn)) return .warn;
    return .ok;
}

pub fn worst(a: State, b: State) State {
    if (a == .critical or b == .critical) return .critical;
    if (a == .warn or b == .warn) return .warn;
    if (a == .unknown or b == .unknown) return .unknown;
    return .ok;
}

pub fn diskThresholdFor(cfg: Config, mount: []const u8) Thresholds {
    for (cfg.disks) |d| {
        if (std.mem.eql(u8, d.mount, mount)) return .{ .warn = d.warn, .critical = d.critical };
    }
    return cfg.disk;
}

test "inclusive thresholds and composite health prioritize critical signals" {
    const limits = Thresholds{ .warn = 80, .critical = 90 };
    try std.testing.expectEqual(.unknown, classify(null, limits));
    try std.testing.expectEqual(.ok, classify(79, limits));
    try std.testing.expectEqual(.warn, classify(80, limits));
    try std.testing.expectEqual(.critical, classify(90, limits));
    try std.testing.expectEqual(.critical, worst(.warn, .critical));
    try std.testing.expectEqual(.warn, worst(.unknown, .warn));
    try std.testing.expectEqual(.unknown, worst(.unknown, .ok));
}

test "partial JSON keeps defaults and overrides only the requested mount" {
    const json =
        \\{"cpu":{"warn":60},"disks":[{"mount":"/srv","warn":95,"critical":99}]}
    ;
    const parsed = try std.json.parseFromSlice(Config, std.testing.allocator, json, .{});
    defer parsed.deinit();
    const cfg = parsed.value;
    try std.testing.expectEqual(Thresholds{ .warn = 60, .critical = 90 }, cfg.cpu);
    try std.testing.expectEqual(Thresholds{ .warn = 95, .critical = 99 }, diskThresholdFor(cfg, "/srv"));
    try std.testing.expectEqual(cfg.disk, diskThresholdFor(cfg, "/"));
    try std.testing.expectEqual(Thresholds{ .warn = 25, .critical = 50 }, cfg.pressure);
}
