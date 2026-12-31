const std = @import("std");
const Io = std.Io;
const net = std.Io.net;
const http = std.http;

const health = @import("health.zig");
const host = @import("host.zig");
const render = @import("render.zig");
const sampler = @import("sampler.zig");
const service = @import("service.zig");

const style_css = @embedFile("style.css");
const datastar_js = @embedFile("datastar.js");
const index_html = versionAsset(versionAsset(@embedFile("index.html"), "/style.css", style_css), "/datastar.js", datastar_js);

fn assetQuery(comptime asset: []const u8) []const u8 {
    @setEvalBranchQuota(500_000);
    return std.fmt.comptimePrint("v={x}", .{std.hash.Wyhash.hash(0, asset)});
}

fn versionAsset(comptime html: []const u8, comptime path: []const u8, comptime asset: []const u8) []const u8 {
    const before, const after = std.mem.cut(u8, html, path) orelse @compileError("missing " ++ path);
    return before ++ path ++ "?" ++ assetQuery(asset) ++ after;
}

const Config = struct {
    listen: []const u8,
    mounts: []const []const u8,
    services: []const service.Service,
    thresholds: health.Config = .{},
    networkInterface: ?[]const u8 = null,
};

const App = struct {
    io: Io,
    gpa: std.mem.Allocator,
    services: []const service.Service,
    credentials_directory: ?[]const u8,
    metrics: *sampler.Sampler,
    service_mutex: Io.Mutex = .init,
    service_event: []const u8 = "",
    last_check: ?i64 = null,

    fn pollServices(app: *App, arena: std.mem.Allocator, seen: *?i64) !?[]const u8 {
        try app.service_mutex.lock(app.io);
        defer app.service_mutex.unlock(app.io);

        const now = Io.Timestamp.now(app.io, .awake).toSeconds();
        if (app.last_check == null or now - app.last_check.? >= 60) {
            const items = try service.collect(arena, app.io, app.gpa, app.services, app.credentials_directory);
            var next: Io.Writer.Allocating = .init(app.gpa);
            defer next.deinit();
            try writePatch(&next.writer, render.services, items);
            const event = try next.toOwnedSlice();
            app.gpa.free(app.service_event);
            app.service_event = event;
            app.last_check = now;
        }
        if (seen.* == app.last_check) return null;
        seen.* = app.last_check;
        return try arena.dupe(u8, app.service_event);
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(arena);
    const config_path = parseConfigArg(args) orelse
        std.process.fatal("usage: heimdash --config <path.json>", .{});

    const config_bytes = Io.Dir.cwd().readFileAlloc(io, config_path, arena, .limited(1 << 20)) catch |err|
        std.process.fatal("failed to read {s}: {t}", .{ config_path, err });

    const cfg = std.json.parseFromSliceLeaky(Config, arena, config_bytes, .{ .ignore_unknown_fields = true }) catch |err|
        std.process.fatal("invalid config {s}: {t}", .{ config_path, err });

    const listen_addr = net.IpAddress.parseLiteral(cfg.listen) catch |err|
        std.process.fatal("invalid listen {s}: {t}", .{ cfg.listen, err });

    var metric_sampler = sampler.Sampler.init(gpa, .{
        .mounts = cfg.mounts,
        .thresholds = cfg.thresholds,
        .network_interface = cfg.networkInterface,
    }) catch |err|
        std.process.fatal("failed to initialize metric sampler: {t}", .{err});
    defer metric_sampler.deinit();

    const sampler_thread = std.Thread.spawn(.{}, sampler.Sampler.run, .{ &metric_sampler, io }) catch |err|
        std.process.fatal("failed to start metric sampler: {t}", .{err});
    sampler_thread.detach();

    var app = App{
        .io = io,
        .gpa = gpa,
        .services = cfg.services,
        .credentials_directory = init.environ_map.get("CREDENTIALS_DIRECTORY"),
        .metrics = &metric_sampler,
    };
    defer gpa.free(app.service_event);
    var server = listen_addr.listen(io, .{ .reuse_address = true }) catch |err|
        std.process.fatal("failed to bind {f}: {t}", .{ listen_addr, err });
    defer server.deinit(io);

    std.log.info("heimdash listening on http://{f}", .{listen_addr});

    while (true) {
        const stream = server.accept(io) catch |err| {
            std.log.err("accept failed: {t}", .{err});
            continue;
        };
        const thread = std.Thread.spawn(.{}, serveConnectionThread, .{ &app, stream }) catch |err| {
            var s = stream;
            s.close(io);
            std.log.err("thread spawn failed: {t}", .{err});
            continue;
        };
        thread.detach();
    }
}

fn parseConfigArg(args: []const [:0]const u8) ?[]const u8 {
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--config") and i + 1 < args.len) return args[i + 1];
    }
    return null;
}

fn serveConnectionThread(app: *App, stream: net.Stream) void {
    serveConnection(app, stream) catch |err|
        std.log.err("connection error: {t}", .{err});
}

fn serveConnection(app: *App, stream: net.Stream) !void {
    const io = app.io;
    defer {
        var s = stream;
        s.close(io);
    }

    var request_arena: std.heap.ArenaAllocator = .init(app.gpa);
    defer request_arena.deinit();

    var recv_buf: [4096]u8 = undefined;
    var send_buf: [16 * 1024]u8 = undefined;
    var stream_reader = stream.reader(io, &recv_buf);
    var stream_writer = stream.writer(io, &send_buf);
    var conn: http.Server = .init(&stream_reader.interface, &stream_writer.interface);

    var request = conn.receiveHead() catch return;
    try route(app, &request, &request_arena);
}

fn route(app: *App, req: *http.Server.Request, request_arena: *std.heap.ArenaAllocator) !void {
    if (req.head.method != .GET and req.head.method != .HEAD) return req.respond("method not allowed\n", .{
        .status = .method_not_allowed,
        .keep_alive = false,
        .extra_headers = &.{.{ .name = "allow", .value = "GET, HEAD" }},
    });
    const path, const query = std.mem.cutScalar(u8, req.head.target, '?') orelse .{ req.head.target, "" };
    if (std.mem.eql(u8, path, "/")) return servePage(app, req, request_arena.allocator());
    if (std.mem.eql(u8, path, "/stream")) return serveStream(app, req, request_arena);
    if (std.mem.eql(u8, path, "/style.css")) return serveAsset(req, query, style_css, "text/css; charset=utf-8");
    if (std.mem.eql(u8, path, "/datastar.js")) return serveAsset(req, query, datastar_js, "text/javascript; charset=utf-8");
    try req.respond("not found\n", .{
        .status = .not_found,
        .keep_alive = false,
        .extra_headers = &.{.{ .name = "content-type", .value = "text/plain; charset=utf-8" }},
    });
}

const sse_headers = [_]http.Header{
    .{ .name = "content-type", .value = "text/event-stream" },
    .{ .name = "cache-control", .value = "no-store" },
};

const stream_tick_seconds = 15;
const stream_metrics_every_ticks = 2;

fn serveAsset(req: *http.Server.Request, query: []const u8, comptime body: []const u8, ctype: []const u8) !void {
    const cache: http.Header = .{
        .name = "cache-control",
        .value = if (std.mem.eql(u8, query, comptime assetQuery(body))) "public, max-age=31536000, immutable" else "no-cache",
    };
    try req.respond(body, .{
        .keep_alive = false,
        .extra_headers = &.{ .{ .name = "content-type", .value = ctype }, cache },
    });
}

fn servePage(app: *const App, req: *http.Server.Request, arena: std.mem.Allocator) !void {
    var hostname_buf: [256]u8 = undefined;
    const host_name = host.hostname(app.io, &hostname_buf) catch "unknown";

    var aw: Io.Writer.Allocating = .init(arena);
    try render.page(&aw.writer, index_html, .{
        .hostname = host_name,
        .metrics = try app.metrics.snapshot(arena, app.io),
        .services = try service.cards(arena, app.services),
    });
    try req.respond(aw.written(), .{
        .keep_alive = false,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html; charset=utf-8" },
            .{ .name = "cache-control", .value = "no-store" },
        },
    });
}

fn serveStream(app: *App, req: *http.Server.Request, request_arena: *std.heap.ArenaAllocator) !void {
    const method = req.head.method;
    var body_buf: [16 * 1024]u8 = undefined;
    var body = try req.respondStreaming(&body_buf, .{
        .respond_options = .{
            .extra_headers = &sse_headers,
        },
    });
    if (method == .HEAD) return body.end();

    runStream(app, &body, request_arena) catch |err|
        if (err != error.WriteFailed) return err;
}

fn runStream(app: *App, body: *http.BodyWriter, request_arena: *std.heap.ArenaAllocator) !void {
    const arena = request_arena.allocator();
    var ticks: u64 = 0;
    var last_check: ?i64 = null;
    while (true) : (ticks += 1) {
        try body.writer.writeAll(": heartbeat\n\n");
        if (ticks % stream_metrics_every_ticks == 0) {
            defer _ = request_arena.reset(.free_all);
            try writePatch(&body.writer, render.metricsPatch, try app.metrics.snapshot(arena, app.io));
        }
        try flushStream(body);
        if (try app.pollServices(arena, &last_check)) |event| {
            defer _ = request_arena.reset(.free_all);
            try body.writer.writeAll(event);
            try flushStream(body);
        }
        try Io.sleep(app.io, .fromSeconds(stream_tick_seconds), .awake);
    }
}

fn writePatch(w: *Io.Writer, comptime renderFn: anytype, data: anytype) !void {
    try w.writeAll("event: datastar-patch-elements\ndata: elements ");
    try renderFn(w, data);
    try w.writeAll("\n\n");
}

fn flushStream(body: *http.BodyWriter) !void {
    try body.writer.flush();
    try body.flush();
}
