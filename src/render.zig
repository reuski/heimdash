const std = @import("std");
const Io = std.Io;

const format = @import("format.zig");
const metric = @import("metric.zig");

pub const ServiceReachability = enum { checking, up, down };

pub const ServiceCard = struct {
    name: []const u8,
    url: []const u8,
    reachability: ServiceReachability = .checking,
    summary: []const u8 = "",
};

pub const MetricRow = metric.Row;
pub const Metrics = metric.Snapshot;

pub const Page = struct {
    hostname: []const u8,
    metrics: Metrics,
    services: []const ServiceCard,
};

pub fn page(w: *Io.Writer, template: []const u8, data: Page) !void {
    var rest = try writeUntil(w, template, "<h1>heimdash</h1>");
    try w.writeAll("<h1>");
    try format.escape(w, data.hostname);
    try w.writeAll("</h1>");
    rest = try writeUntil(w, rest, "<span id=\"uptime\"></span>");
    try uptime(w, data.metrics.uptime_seconds);
    rest = try writeUntil(w, rest, "<section id=\"metrics\"></section>");
    try metrics(w, data.metrics);
    rest = try writeUntil(w, rest, "<ul id=\"services\"></ul>");
    try services(w, data.services);
    try w.writeAll(rest);
}

fn writeUntil(w: *Io.Writer, html: []const u8, marker: []const u8) ![]const u8 {
    const prefix, const rest = std.mem.cut(u8, html, marker) orelse return error.InvalidIndexHtml;
    try w.writeAll(prefix);
    return rest;
}

fn uptime(w: *Io.Writer, seconds: u64) !void {
    var buf: [64]u8 = undefined;
    try w.print("<span id=\"uptime\">{s}</span>", .{format.uptime(&buf, seconds)});
}

pub fn metricsPatch(w: *Io.Writer, data: Metrics) !void {
    try metrics(w, data);
    try uptime(w, data.uptime_seconds);
}

fn metrics(w: *Io.Writer, data: Metrics) !void {
    try w.writeAll("<section id=\"metrics\">");
    for (data.sections) |section| {
        try w.writeAll("<h2>");
        try format.escape(w, section.title);
        try w.writeAll("</h2><ul id=\"");
        try format.escape(w, section.id);
        try w.writeAll("\">");
        for (section.rows) |row| try metricRow(w, row);
        try w.writeAll("</ul>");
    }
    try w.writeAll("</section>");
}

pub fn services(w: *Io.Writer, items: []const ServiceCard) !void {
    try w.writeAll("<ul id=\"services\">");
    for (items) |svc| {
        try w.print("<li class=\"is-{s}\"><a href=\"", .{@tagName(svc.reachability)});
        try format.escape(w, svc.url);
        try w.writeAll("\" referrerpolicy=\"no-referrer\"><span class=\"service-name\">");
        try format.escape(w, svc.name);
        try w.writeAll("</span><span class=\"service-summary\">");
        try format.escape(w, svc.summary);
        try w.writeAll("</span><span class=\"service-state\">");
        try w.writeAll(@tagName(svc.reachability));
        try w.writeAll("</span></a></li>");
    }
    try w.writeAll("</ul>");
}

fn metricRow(w: *Io.Writer, row: MetricRow) !void {
    try w.print("<li class=\"is-{s}\"><span class=\"label\">", .{@tagName(row.state)});
    try format.escape(w, row.label);
    try w.writeAll("</span><span class=\"gauge\">");
    try sparkline(w, row);
    try w.writeAll("<span class=\"bar\">");
    if (row.segments.len == 0) {
        try meter(w, null, row.percent orelse 0);
    } else for (row.segments) |segment| {
        try meter(w, segment.signal, segment.percent);
    }
    try w.writeAll("</span></span><span class=\"free\">");
    try format.escape(w, row.detail);
    try w.writeAll("</span></li>");
}

fn meter(w: *Io.Writer, signal: ?metric.Signal, percent: u64) !void {
    try w.writeAll("<span class=\"meter");
    if (signal) |direction| try w.print(" is-{s}", .{@tagName(direction)});
    try w.print("\" style=\"--pct:{d}%\"></span>", .{@min(percent, 100)});
}

const spark_resolution = 120;

const SparkBucket = struct { lo: u64, hi: u64, mean: u64 };

fn sparkline(w: *Io.Writer, row: MetricRow) !void {
    const fixed_domain = row.percent != null and !row.spark_relative;
    const count = @min(row.history.len, spark_resolution);
    var buckets: [spark_resolution]?SparkBucket = undefined;
    sparkBuckets(row.history, buckets[0..count]);
    const span = if (count > 1) count - 1 else 1;
    try w.print("<span class=\"spark\"><svg class=\"spark-svg\" viewBox=\"0 0 {d} 100\" preserveAspectRatio=\"none\" aria-hidden=\"true\">", .{span});
    if (count > 1) {
        const ceiling: u64 = if (fixed_domain) 100 else @max(1, sparkCeiling(buckets[0..count]));
        try sparkTrace(w, buckets[0..count], ceiling);
    }
    try w.writeAll("</svg></span>");
}

fn sparkBuckets(history: []const ?u64, buckets: []?SparkBucket) void {
    for (buckets, 0..) |*bucket, k| {
        const lo = k * history.len / buckets.len;
        const hi = (k + 1) * history.len / buckets.len;
        var min_value: u64 = std.math.maxInt(u64);
        var max_value: u64 = 0;
        var sum: u128 = 0;
        var count: u64 = 0;
        for (history[lo..hi]) |sample| {
            if (sample) |value| {
                min_value = @min(min_value, value);
                max_value = @max(max_value, value);
                sum += value;
                count += 1;
            }
        }
        bucket.* = if (count == 0) null else .{ .lo = min_value, .hi = max_value, .mean = @intCast(sum / count) };
    }
}

fn sparkCeiling(buckets: []const ?SparkBucket) u64 {
    var result: u64 = 0;
    for (buckets) |maybe| {
        if (maybe) |bucket| result = @max(result, bucket.hi);
    }
    return result;
}

fn sparkTrace(w: *Io.Writer, buckets: []const ?SparkBucket, ceiling: u64) !void {
    var i: usize = 0;
    while (i < buckets.len) {
        if (buckets[i] == null) {
            i += 1;
            continue;
        }
        const start = i;
        while (i < buckets.len and buckets[i] != null) : (i += 1) {}
        const run = buckets[start..i];
        if (run.len < 2) continue;
        try sparkBand(w, run, start, ceiling);
        try sparkMeanLine(w, run, start, ceiling);
    }
}

fn sparkBand(w: *Io.Writer, run: []const ?SparkBucket, start: usize, ceiling: u64) !void {
    var has_range = false;
    for (run) |maybe| {
        const bucket = maybe.?;
        if (bucket.hi != bucket.lo) {
            has_range = true;
            break;
        }
    }
    if (!has_range) return;

    try w.writeAll("<polygon class=\"spark-band\" points=\"");
    for (run, start..) |maybe, x| {
        if (x != start) try w.writeByte(' ');
        try w.print("{d},{d}", .{ x, 100 - metric.relativePercent(maybe.?.hi, ceiling) });
    }
    var j = run.len;
    while (j > 0) {
        j -= 1;
        try w.print(" {d},{d}", .{ start + j, 100 - metric.relativePercent(run[j].?.lo, ceiling) });
    }
    try w.writeAll("\" />");
}

fn sparkMeanLine(w: *Io.Writer, run: []const ?SparkBucket, start: usize, ceiling: u64) !void {
    try w.writeAll("<polyline class=\"spark-line\" points=\"");
    for (run, start..) |maybe, x| {
        if (x != start) try w.writeByte(' ');
        try w.print("{d},{d}", .{ x, 100 - metric.relativePercent(maybe.?.mean, ceiling) });
    }
    try w.writeAll("\" />");
}

test "embedded page renders escaped host and service data into all live targets" {
    const sections = [_]metric.Section{
        .{ .id = "system", .title = "System", .rows = &.{} },
        .{ .id = "disks", .title = "Disks", .rows = &.{} },
    };
    const data: Page = .{
        .hostname = "nas<1>",
        .metrics = .{ .sections = &sections, .uptime_seconds = 60 },
        .services = &.{.{ .name = "A&B", .url = "https://example.invalid/?q=\"x\"" }},
    };
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try page(&out.writer, @embedFile("index.html"), data);
    const html = out.written();
    for ([_][]const u8{
        "<h1>nas&lt;1&gt;</h1>",                             "<span id=\"uptime\">up 0d 0h 1m</span>",
        "<section id=\"metrics\">",                          "<ul id=\"system\">",
        "<ul id=\"disks\">",                                 "<ul id=\"services\">",
        "class=\"is-checking\"",                             "A&amp;B",
        "href=\"https://example.invalid/?q=&quot;x&quot;\"",
    }) |marker| try std.testing.expectEqual(1, std.mem.count(u8, html, marker));
    try std.testing.expectError(error.InvalidIndexHtml, page(&out.writer, "<h1>heimdash</h1>", data));
}

test "service patches separate reachability from optional summaries and stay on one line" {
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try services(&out.writer, &.{
        .{ .name = "Media", .url = "/a", .reachability = .up },
        .{ .name = "Backup", .url = "/b", .reachability = .down, .summary = "late\n<&" },
    });
    const html = out.written();
    try std.testing.expectStringStartsWith(html, "<ul id=\"services\"><li class=\"is-up\">");
    try std.testing.expect(std.mem.find(u8, html, "class=\"service-summary\"></span><span class=\"service-state\">up") != null);
    try std.testing.expect(std.mem.find(u8, html, "<li class=\"is-down\">") != null);
    try std.testing.expect(std.mem.find(u8, html, "late &lt;&amp;") != null);
    try std.testing.expect(std.mem.findAny(u8, html, "\r\n") == null);
}

test "metric patches refresh uptime, clamp levels and preserve network directions" {
    const rows = [_]MetricRow{
        .{ .label = "CPU", .percent = 120, .detail = "load 9.99", .state = .critical },
        .{ .label = "NET", .percent = null, .detail = "<idle>", .state = .ok, .segments = &.{
            .{ .signal = .down, .percent = 12 }, .{ .signal = .up, .percent = 4 },
        } },
    };
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try metricsPatch(&out.writer, .{
        .sections = &.{.{ .id = "system", .title = "System", .rows = &rows }},
        .uptime_seconds = 3600,
    });
    const html = out.written();
    for ([_][]const u8{ "is-critical", "--pct:100%", "meter is-down\" style=\"--pct:12%", "meter is-up\" style=\"--pct:4%", "&lt;idle&gt;" }) |marker|
        try std.testing.expect(std.mem.find(u8, html, marker) != null);
    try std.testing.expectStringEndsWith(html, "</section><span id=\"uptime\">up 0d 1h 0m</span>");
}

test "traces preserve gaps, omit isolated samples and scale disk activity independently of usage" {
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var row = MetricRow{
        .label = "CPU",
        .percent = 50,
        .detail = "",
        .state = .ok,
        .history = &.{ 10, 20, null, 30, null, 40, 50 },
    };
    try sparkline(&out.writer, row);
    try std.testing.expectEqual(2, std.mem.count(u8, out.written(), "<polyline"));
    try std.testing.expect(std.mem.find(u8, out.written(), "0,90 1,80") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), "5,60 6,50") != null);

    out.clearRetainingCapacity();
    row.spark_relative = true;
    row.history = &.{ 200, 400, 800 };
    try sparkline(&out.writer, row);
    try std.testing.expect(std.mem.find(u8, out.written(), "0,75 1,50 2,0") != null);
}

test "downsampling preserves peaks, averages and missing intervals" {
    var history: [spark_resolution * 2]?u64 = @splat(null);
    history[0..6].* = .{ 20, 80, 60, null, null, null };
    history[6] = 100;
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try sparkline(&out.writer, .{ .label = "CPU", .percent = 50, .detail = "", .state = .ok, .history = &history });
    const html = out.written();
    try std.testing.expectEqual(1, std.mem.count(u8, html, "<polyline"));
    try std.testing.expect(std.mem.find(u8, html, "spark-band\" points=\"0,20 1,40 1,40 0,80\"") != null);
    try std.testing.expect(std.mem.find(u8, html, "spark-line\" points=\"0,50 1,40\"") != null);
}
