const std = @import("std");
const Io = std.Io;

const format = @import("format.zig");
const health = @import("health.zig");
const host = @import("host.zig");
const metric = @import("metric.zig");

pub const history_capacity = 1920;
pub const sample_interval_seconds = 15;

pub const Config = struct {
    mounts: []const []const u8,
    thresholds: health.Config,
    network_interface: ?[]const u8 = null,
};

const Usage = struct { total: u64, free: u64 };
const Cpu = struct { util: u64, load: f64 };
const Net = struct { rx_rate: u64, tx_rate: u64, link_speed: ?u64 };
const Psi = struct { cpu: u64, memory: u64, io: u64 };
const DiskSample = struct {
    usage: ?Usage = null,
    temperature: ?host.DiskTemperature = null,
    io_rate: ?u64 = null,
};

const network_unknown_detail = format.download_marker ++ " --/s " ++ format.upload_marker ++ " --/s";

pub const Sampler = struct {
    allocator: std.mem.Allocator,
    cfg: Config,
    mutex: Io.Mutex = .init,
    histories: []History,
    disks: []DiskSample,
    pending_disks: []DiskSample,
    disk_io: []?TimedDiskIo,
    uptime_seconds: u64 = 0,
    cpu: ?Cpu = null,
    memory: ?Usage = null,
    temperature: ?i64 = null,
    network: ?Net = null,
    psi: ?Psi = null,
    last_network: ?TimedNetwork = null,
    last_cpu: ?host.CpuTimes = null,

    const cpu_index = 0;
    const memory_index = 1;
    const temperature_index = 2;
    const network_index = 3;
    const psi_index = 4;
    const disk_start_index = psi_index + 1;

    pub fn init(allocator: std.mem.Allocator, cfg: Config) !Sampler {
        const histories = try allocator.alloc(History, disk_start_index + cfg.mounts.len);
        errdefer allocator.free(histories);
        @memset(histories, .{});
        const disks = try allocator.alloc(DiskSample, cfg.mounts.len);
        errdefer allocator.free(disks);
        @memset(disks, .{});
        const disk_io = try allocator.alloc(?TimedDiskIo, cfg.mounts.len);
        errdefer allocator.free(disk_io);
        @memset(disk_io, null);
        return .{
            .allocator = allocator,
            .cfg = cfg,
            .histories = histories,
            .disks = disks,
            .disk_io = disk_io,
            .pending_disks = try allocator.alloc(DiskSample, cfg.mounts.len),
        };
    }

    pub fn deinit(self: *Sampler) void {
        self.allocator.free(self.histories);
        self.allocator.free(self.disks);
        self.allocator.free(self.disk_io);
        self.allocator.free(self.pending_disks);
    }

    pub fn run(self: *Sampler, io: Io) void {
        self.tick(io);
        while (true) {
            Io.sleep(io, .fromSeconds(sample_interval_seconds), .awake) catch return;
            self.tick(io);
        }
    }

    fn tick(self: *Sampler, io: Io) void {
        const now = Io.Timestamp.now(io, .awake);
        const uptime = host.uptime(io) catch 0;
        const cpu = self.sampleCpu(io);
        const memory = memoryUsage(io) catch null;
        const temperature = host.temperature(io) catch null;
        const network = self.sampleNetwork(io, now);
        const psi = samplePressure(io);
        for (self.cfg.mounts, self.pending_disks, 0..) |mount, *disk, i| {
            disk.* = .{
                .usage = diskUsage(mount) catch null,
                .temperature = host.diskTemperature(io, mount) catch null,
                .io_rate = self.diskIoSample(io, mount, i, now),
            };
        }

        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.uptime_seconds = uptime;
        self.cpu = cpu;
        self.memory = memory;
        self.temperature = temperature;
        self.network = network;
        self.psi = psi;
        std.mem.swap([]DiskSample, &self.disks, &self.pending_disks);

        self.histories[cpu_index].push(if (cpu) |value| value.util else null);
        self.histories[memory_index].push(usagePercent(memory));
        self.histories[temperature_index].push(if (temperature) |milli| metric.scaledPercent(temperatureCelsius(milli), self.cfg.thresholds.temperature.critical) else null);
        self.histories[network_index].push(if (network) |net| net.rx_rate else null);
        self.histories[psi_index].push(if (psi) |value| psiPeak(value) / 10 else null);
        for (self.disks, self.histories[disk_start_index..]) |disk, *history| history.push(disk.io_rate);
    }

    fn diskIoSample(self: *Sampler, io: Io, mount: []const u8, index: usize, now: Io.Timestamp) ?u64 {
        const current = host.diskIo(io, mount) catch return null;
        return self.diskIoRate(index, current, now);
    }

    fn diskIoRate(self: *Sampler, index: usize, current: host.DiskIo, now: Io.Timestamp) u64 {
        defer self.disk_io[index] = .{ .counters = current, .timestamp = now };
        const previous = self.disk_io[index] orelse return 0;
        const elapsed_ns = previous.timestamp.durationTo(now).toNanoseconds();
        return metric.ratePerSecond(previous.counters.read_bytes, current.read_bytes, elapsed_ns) +|
            metric.ratePerSecond(previous.counters.write_bytes, current.write_bytes, elapsed_ns);
    }

    fn sampleCpu(self: *Sampler, io: Io) ?Cpu {
        const load = host.loadAverage(io) catch return null;
        const current = host.cpuTimes(io) catch return null;
        return .{ .util = self.cpuUtilRate(current), .load = load };
    }

    fn cpuUtilRate(self: *Sampler, current: host.CpuTimes) u64 {
        defer self.last_cpu = current;
        const previous = self.last_cpu orelse return 0;
        return metric.usedPercent(current.total -| previous.total, current.idle -| previous.idle) orelse 0;
    }

    pub fn snapshot(self: *Sampler, arena: std.mem.Allocator, io: Io) !metric.Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);

        const system_rows = try arena.alloc(metric.Row, disk_start_index);
        system_rows[cpu_index] = try self.cpuRow(arena);
        system_rows[memory_index] = try self.memoryRow(arena);
        system_rows[temperature_index] = try self.temperatureRow(arena);
        system_rows[network_index] = try self.networkRow(arena);
        system_rows[psi_index] = try self.psiRow(arena);

        const disks = try arena.alloc(metric.Row, self.cfg.mounts.len);
        for (self.cfg.mounts, 0..) |mount, i| disks[i] = try self.storageRow(arena, mount, i);

        const sections = try arena.alloc(metric.Section, 2);
        sections[0] = .{ .id = "system", .title = "System", .rows = system_rows };
        sections[1] = .{ .id = "disks", .title = "Disks", .rows = disks };
        return .{ .sections = sections, .uptime_seconds = self.uptime_seconds };
    }

    fn cpuRow(self: *Sampler, arena: std.mem.Allocator) !metric.Row {
        const history = try self.histories[cpu_index].snapshot(arena);
        const cpu = self.cpu orelse return unknownRow("CPU", "load --", history);
        return .{
            .label = "CPU",
            .percent = cpu.util,
            .detail = try arena.print("{d}% load {d:.2}", .{ cpu.util, cpu.load }),
            .state = health.classify(cpu.util, self.cfg.thresholds.cpu),
            .history = history,
        };
    }

    fn memoryRow(self: *Sampler, arena: std.mem.Allocator) !metric.Row {
        const history = try self.histories[memory_index].snapshot(arena);
        return usageRow(arena, "MEM", self.memory, self.cfg.thresholds.memory, history);
    }

    fn temperatureRow(self: *Sampler, arena: std.mem.Allocator) !metric.Row {
        const history = try self.histories[temperature_index].snapshot(arena);
        const milli = self.temperature orelse return unknownRow("THERM", "-- °C", history);
        const celsius: u64 = temperatureCelsius(milli);
        var buf: [32]u8 = undefined;
        return .{
            .label = "THERM",
            .percent = metric.scaledPercent(celsius, self.cfg.thresholds.temperature.critical),
            .detail = try arena.dupe(u8, format.milliCelsius(&buf, milli)),
            .state = health.classify(celsius, self.cfg.thresholds.temperature),
            .history = history,
        };
    }

    fn networkRow(self: *Sampler, arena: std.mem.Allocator) !metric.Row {
        const history = try self.histories[network_index].snapshot(arena);
        const net = self.network orelse return .{
            .label = "NET I/O",
            .percent = null,
            .detail = network_unknown_detail,
            .state = .unknown,
            .history = history,
        };
        var detail: Io.Writer.Allocating = .init(arena);
        try format.transferSpeeds(&detail.writer, net.rx_rate, net.tx_rate);
        const segments = try arena.alloc(metric.Segment, 2);
        segments[0] = .{ .signal = .down, .percent = networkPercent(net.rx_rate, net.link_speed) };
        segments[1] = .{ .signal = .up, .percent = networkPercent(net.tx_rate, net.link_speed) };
        return .{
            .label = "NET I/O",
            .percent = null,
            .detail = detail.written(),
            .state = .ok,
            .history = history,
            .segments = segments,
        };
    }

    fn psiRow(self: *Sampler, arena: std.mem.Allocator) !metric.Row {
        const history = try self.histories[psi_index].snapshot(arena);
        const psi = self.psi orelse return unknownRow("PSI", "cpu -- mem -- io --", history);
        const peak = psiPeak(psi);
        return .{
            .label = "PSI",
            .percent = peak / 10,
            .detail = try arena.print("cpu {d}.{d} mem {d}.{d} io {d}.{d}", .{
                psi.cpu / 10,
                psi.cpu % 10,
                psi.memory / 10,
                psi.memory % 10,
                psi.io / 10,
                psi.io % 10,
            }),
            .state = health.classify(peak / 10, self.cfg.thresholds.pressure),
            .history = history,
        };
    }

    fn storageRow(self: *Sampler, arena: std.mem.Allocator, mount: []const u8, i: usize) !metric.Row {
        const history = try self.histories[disk_start_index + i].snapshot(arena);
        return diskRow(
            arena,
            mount,
            self.disks[i].usage,
            self.disks[i].temperature,
            health.diskThresholdFor(self.cfg.thresholds, mount),
            self.cfg.thresholds.disk_temperature,
            history,
        );
    }

    fn sampleNetwork(self: *Sampler, io: Io, now: Io.Timestamp) ?Net {
        var interface_buf: [64]u8 = undefined;
        const interface = self.cfg.network_interface orelse host.defaultInterface(io, &interface_buf) catch return null;
        const counters = host.network(io, interface) catch return null;
        const link_speed = host.linkSpeed(io, interface) catch null;
        const rates = self.networkRates(interface, counters, now);
        return .{ .rx_rate = rates.rx_bytes_per_second, .tx_rate = rates.tx_bytes_per_second, .link_speed = link_speed };
    }

    fn networkRates(self: *Sampler, interface: []const u8, counters: host.Network, now: Io.Timestamp) NetworkRates {
        defer self.last_network = TimedNetwork.init(interface, counters, now);
        const previous = self.last_network orelse return .{};
        if (!std.mem.eql(u8, previous.interfaceName(), interface)) return .{};
        const elapsed_ns = previous.timestamp.durationTo(now).toNanoseconds();
        return .{
            .rx_bytes_per_second = metric.ratePerSecond(previous.counters.rx_bytes, counters.rx_bytes, elapsed_ns),
            .tx_bytes_per_second = metric.ratePerSecond(previous.counters.tx_bytes, counters.tx_bytes, elapsed_ns),
        };
    }
};

fn samplePressure(io: Io) ?Psi {
    return .{
        .cpu = host.pressure(io, "cpu") catch return null,
        .memory = host.pressure(io, "memory") catch return null,
        .io = host.pressure(io, "io") catch return null,
    };
}

fn psiPeak(psi: Psi) u64 {
    return @max(psi.cpu, @max(psi.memory, psi.io));
}

fn diskRow(
    arena: std.mem.Allocator,
    mount: []const u8,
    usage: ?Usage,
    temperature: ?host.DiskTemperature,
    usage_thresholds: health.Thresholds,
    temperature_thresholds: health.Thresholds,
    history: []const ?u64,
) !metric.Row {
    var row = try usageRow(arena, mount, usage, usage_thresholds, history);
    row.spark_relative = true;
    const temp = temperature orelse return row;
    const celsius = temperatureCelsius(temp.milli_celsius);
    var buf: [32]u8 = undefined;
    row.detail = try arena.print("{s} {s}", .{ row.detail, format.milliCelsius(&buf, temp.milli_celsius) });
    row.state = health.worst(row.state, health.classify(celsius, temperature_thresholds));
    return row;
}

fn usageRow(
    arena: std.mem.Allocator,
    label: []const u8,
    usage: ?Usage,
    thresholds: health.Thresholds,
    history: []const ?u64,
) !metric.Row {
    const value = usage orelse return unknownRow(label, "-- free", history);
    const pct = metric.usedPercent(value.total, value.free);
    var buf: [32]u8 = undefined;
    return .{
        .label = label,
        .percent = pct,
        .detail = try arena.print("{s} free", .{format.bytes(&buf, value.free)}),
        .state = health.classify(pct, thresholds),
        .history = history,
    };
}

fn unknownRow(label: []const u8, detail: []const u8, history: []const ?u64) metric.Row {
    return .{ .label = label, .percent = null, .detail = detail, .state = .unknown, .history = history };
}

fn usagePercent(usage: ?Usage) ?u64 {
    const value = usage orelse return null;
    return metric.usedPercent(value.total, value.free);
}

fn temperatureCelsius(milli: i64) u64 {
    return @intCast(@max(@as(i64, 0), @divTrunc(milli, 1000)));
}

fn memoryUsage(io: Io) !Usage {
    const mem = try host.memory(io);
    return .{ .total = mem.total, .free = mem.available };
}

fn diskUsage(path: []const u8) !Usage {
    const value = try host.disk(path);
    return .{ .total = value.total, .free = value.free };
}

fn networkPercent(rate: u64, link_speed: ?u64) u64 {
    if (rate == 0) return 0;
    const capacity = link_speed orelse return 0;
    return @max(1, metric.scaledPercent(rate, capacity) orelse 0);
}

const NetworkRates = struct {
    rx_bytes_per_second: u64 = 0,
    tx_bytes_per_second: u64 = 0,
};

const TimedDiskIo = struct {
    counters: host.DiskIo,
    timestamp: Io.Timestamp,
};

const TimedNetwork = struct {
    interface: [64]u8 = undefined,
    interface_len: usize,
    counters: host.Network,
    timestamp: Io.Timestamp,

    fn init(interface: []const u8, counters: host.Network, timestamp: Io.Timestamp) TimedNetwork {
        var timed: TimedNetwork = .{
            .interface_len = @min(interface.len, 64),
            .counters = counters,
            .timestamp = timestamp,
        };
        @memcpy(timed.interface[0..timed.interface_len], interface[0..timed.interface_len]);
        return timed;
    }

    fn interfaceName(timed: *const TimedNetwork) []const u8 {
        return timed.interface[0..timed.interface_len];
    }
};

const History = struct {
    values: [history_capacity]?u64 = undefined,
    start: usize = 0,
    len: usize = 0,

    fn push(history: *History, value: ?u64) void {
        if (history.len < history.values.len) {
            history.values[(history.start + history.len) % history.values.len] = value;
            history.len += 1;
            return;
        }
        history.values[history.start] = value;
        history.start = (history.start + 1) % history.values.len;
    }

    fn snapshot(history: *const History, arena: std.mem.Allocator) ![]const ?u64 {
        const values = try arena.alloc(?u64, history.len);
        for (values, 0..) |*value, i| value.* = history.values[(history.start + i) % history.values.len];
        return values;
    }
};

test "diskRow folds usage and composite temperature into one row" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const usage_thresholds: health.Thresholds = .{ .warn = 80, .critical = 90 };
    const temp_thresholds: health.Thresholds = .{ .warn = 70, .critical = 80 };
    const gib = 1024 * 1024 * 1024;

    const cool = try diskRow(arena, "/srv", .{ .total = 100 * gib, .free = 58 * gib }, .{ .milli_celsius = 41_200 }, usage_thresholds, temp_thresholds, &.{});
    try std.testing.expectEqualStrings("/srv", cool.label);
    try std.testing.expectEqual(@as(?u64, 42), cool.percent);
    try std.testing.expectEqualStrings("58.0 GiB free 41.2 °C", cool.detail);
    try std.testing.expectEqual(health.State.ok, cool.state);
    try std.testing.expect(cool.spark_relative);

    const hot = try diskRow(arena, "/srv", .{ .total = 100 * gib, .free = 58 * gib }, .{ .milli_celsius = 82_000 }, usage_thresholds, temp_thresholds, &.{});
    try std.testing.expectEqual(health.State.critical, hot.state);

    const untemped = try diskRow(arena, "/srv", .{ .total = 100 * gib, .free = 4 * gib }, null, usage_thresholds, temp_thresholds, &.{});
    try std.testing.expectEqualStrings("4.0 GiB free", untemped.detail);
    try std.testing.expectEqual(health.State.critical, untemped.state);

    const unknown = try diskRow(arena, "/srv", null, .{ .milli_celsius = 41_200 }, usage_thresholds, temp_thresholds, &.{});
    try std.testing.expectEqualStrings("-- free 41.2 °C", unknown.detail);
    try std.testing.expectEqual(health.State.unknown, unknown.state);
}

test "history keeps newest values in order" {
    var history: History = .{};
    var i: u64 = 0;
    while (i < history_capacity + 5) : (i += 1) history.push(i);

    const values = try history.snapshot(std.testing.allocator);
    defer std.testing.allocator.free(values);

    try std.testing.expectEqual(@as(usize, history_capacity), values.len);
    try std.testing.expectEqual(@as(?u64, 5), values[0]);
    try std.testing.expectEqual(@as(?u64, history_capacity + 4), values[values.len - 1]);
}

test "CPU, network and disk rates use consecutive samples and tolerate resets" {
    var sampler = try Sampler.init(std.testing.allocator, .{ .mounts = &.{"/"}, .thresholds = .{} });
    defer sampler.deinit();
    const first = Io.Timestamp.fromNanoseconds(1_000_000_000);
    const second = Io.Timestamp.fromNanoseconds(2_000_000_000);

    try std.testing.expectEqual(0, sampler.cpuUtilRate(.{ .total = 1000, .idle = 800 }));
    try std.testing.expectEqual(75, sampler.cpuUtilRate(.{ .total = 1100, .idle = 825 }));
    try std.testing.expectEqual(0, sampler.cpuUtilRate(.{ .total = 1110, .idle = 850 }));

    try std.testing.expectEqual(NetworkRates{}, sampler.networkRates("eth0", .{ .rx_bytes = 100, .tx_bytes = 200 }, first));
    try std.testing.expectEqual(
        NetworkRates{ .rx_bytes_per_second = 50, .tx_bytes_per_second = 100 },
        sampler.networkRates("eth0", .{ .rx_bytes = 150, .tx_bytes = 300 }, second),
    );
    try std.testing.expectEqual(NetworkRates{}, sampler.networkRates("wlan0", .{ .rx_bytes = 1000, .tx_bytes = 1000 }, second));

    try std.testing.expectEqual(0, sampler.diskIoRate(0, .{ .read_bytes = 1000, .write_bytes = 2000 }, first));
    try std.testing.expectEqual(1500, sampler.diskIoRate(0, .{ .read_bytes = 1500, .write_bytes = 3000 }, second));
}

test "network percent scales against link speed" {
    try std.testing.expectEqual(@as(u64, 0), networkPercent(50, null));
    try std.testing.expectEqual(@as(u64, 0), networkPercent(0, 100));
    try std.testing.expectEqual(@as(u64, 1), networkPercent(1, 1000));
    try std.testing.expectEqual(@as(u64, 50), networkPercent(50, 100));
    try std.testing.expectEqual(@as(u64, 100), networkPercent(120, 100));
}
