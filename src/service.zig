const std = @import("std");
const Io = std.Io;
const http = std.http;
const net = std.Io.net;

const credential = @import("credential.zig");
const render = @import("render.zig");
const summary = @import("summary.zig");

const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(2), .clock = .awake } };

pub const Service = struct {
    name: []const u8,
    url: []const u8,
    check: ?[]const u8 = null,
    api: ?[]const u8 = null,
    kind: ?[]const u8 = null,
    credential: ?[]const u8 = null,
    entity: ?[]const u8 = null,
    stamp: ?[]const u8 = null,
};

pub fn cards(arena: std.mem.Allocator, services: []const Service) ![]render.ServiceCard {
    const result = try arena.alloc(render.ServiceCard, services.len);
    for (services, 0..) |svc, i| result[i] = .{ .name = svc.name, .url = svc.url };
    return result;
}

pub fn collect(
    arena: std.mem.Allocator,
    io: Io,
    gpa: std.mem.Allocator,
    services: []const Service,
    credentials_directory: ?[]const u8,
) ![]const render.ServiceCard {
    const items = try cards(arena, services);
    const scratch = try arena.alloc(std.heap.ArenaAllocator, services.len);
    for (scratch) |*state| state.* = .init(gpa);
    defer for (scratch) |*state| state.deinit();

    var group: Io.Group = .init;
    for (services, items, scratch) |svc, *item, *state| {
        group.concurrent(io, collectOne, .{ state.allocator(), io, gpa, credentials_directory, svc, item }) catch {
            item.reachability = .down;
        };
    }
    try group.await(io);
    for (items) |*item| item.summary = try arena.dupe(u8, item.summary);
    return items;
}

fn collectOne(
    arena: std.mem.Allocator,
    io: Io,
    gpa: std.mem.Allocator,
    credentials_directory: ?[]const u8,
    svc: Service,
    item: *render.ServiceCard,
) void {
    const adapter = if (svc.kind) |kind| summary.adapterForKind(kind) else null;
    item.reachability = .down;
    const value: summary.Value = if (adapter == .backup) blk: {
        const age = stampAgeSeconds(io, svc.stamp orelse return) catch return;
        if (age <= summary.backup_stale_seconds) item.reachability = .up;
        break :blk .{ .backup = .{ .age_seconds = age } };
    } else if (adapter == .mumble) blk: {
        const endpoint = svc.api orelse svc.url;
        const ping = timedPing(io, svc.check orelse endpoint);
        if (ping != null) item.reachability = .up;
        const result = if (svc.check != null) timedPing(io, endpoint) else ping;
        break :blk .{ .mumble = result orelse return };
    } else blk: {
        item.reachability = timed(io, probeUrl, .{ gpa, io, svc.check orelse svc.url }) orelse .down;
        const result = timed(io, fetchSummaryValue, .{
            gpa, arena, io, adapter orelse return, svc, credentials_directory,
        }) orelse return;
        break :blk result catch return;
    };
    var out: Io.Writer.Allocating = .init(arena);
    value.write(&out.writer) catch return;
    item.summary = out.written();
}

fn timedPing(io: Io, endpoint: []const u8) ?summary.Mumble {
    const result = timed(io, mumblePing, .{ io, endpoint }) orelse return null;
    return result catch null;
}

fn resolveMumble(io: Io, endpoint: summary.UdpEndpoint) !net.IpAddress {
    if (net.IpAddress.resolve(io, endpoint.host, endpoint.port)) |ip| return ip else |_| {}
    const host = try net.HostName.init(endpoint.host);
    var buffer: [16]net.HostName.LookupResult = undefined;
    var results: Io.Queue(net.HostName.LookupResult) = .init(&buffer);
    try host.lookup(io, &results, .{ .port = endpoint.port });
    while (results.getOne(io)) |result| {
        if (result == .address) return result.address;
    } else |err| return err;
}

fn mumblePing(io: Io, endpoint_url: []const u8) !summary.Mumble {
    const address = try resolveMumble(io, try summary.udpEndpoint(endpoint_url));
    const bind_address: net.IpAddress = switch (address) {
        .ip4 => .{ .ip4 = .unspecified(0) },
        .ip6 => .{ .ip6 = .unspecified(0) },
    };
    const socket = try bind_address.bind(io, .{ .mode = .dgram });
    defer socket.close(io);

    var ident_bytes: [8]u8 = undefined;
    io.random(&ident_bytes);
    const ident = std.mem.readInt(u64, &ident_bytes, .big);
    const request = summary.mumblePingRequest(ident);
    try socket.send(io, &address, &request);

    var buffer: [64]u8 = undefined;
    const message = try socket.receive(io, &buffer);
    return summary.parseMumblePing(message.data, ident);
}

fn stampAgeSeconds(io: Io, stamp_path: []const u8) !u64 {
    var file = try Io.Dir.openFileAbsolute(io, stamp_path, .{});
    defer file.close(io);
    var fr = file.reader(io, &.{});
    var buf: [32]u8 = undefined;
    const n = try fr.interface.readSliceShort(&buf);
    const stamped = summary.parseStampSeconds(buf[0..n]) orelse return error.SummaryUnavailable;
    const now: u64 = @intCast(@max(Io.Timestamp.now(io, .real).toSeconds(), 0));
    return now -| stamped;
}

fn probeUrl(gpa: std.mem.Allocator, io: Io, url: []const u8) render.ServiceReachability {
    var client: http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();

    const uri = std.Uri.parse(url) catch return .down;
    var request = client.request(.GET, uri, .{ .redirect_behavior = .unhandled, .keep_alive = false }) catch return .down;
    defer request.deinit();
    request.sendBodiless() catch return .down;
    const response = request.receiveHead(&.{}) catch return .down;
    return if (isReachableStatus(response.head.status)) .up else .down;
}

fn isReachableStatus(status: http.Status) bool {
    return switch (status.class()) {
        .success, .redirect => true,
        else => status == .unauthorized or status == .forbidden,
    };
}

fn readCredentialBytes(arena: std.mem.Allocator, io: Io, credentials_directory: ?[]const u8, name: []const u8) ![]u8 {
    const directory = credentials_directory orelse return error.CredentialUnavailable;
    const credential_path = credential.path(arena, directory, name) catch return error.CredentialUnavailable;
    return Io.Dir.cwd().readFileAlloc(io, credential_path, arena, .limited(64 * 1024)) catch return error.CredentialUnavailable;
}

const RequestAuth = struct {
    header: ?http.Header = null,
    secret: ?[]u8 = null,

    fn init(client: *http.Client, base_url: []const u8, adapter: summary.Adapter, credential_value: ?[]const u8) !RequestAuth {
        const cred = credential_value orelse return .{};
        const gpa = client.allocator;
        const method = summary.authMethod(adapter);
        const value = switch (method) {
            .none, .subsonic, .query_api_key => return .{},
            .api_key => return .{ .header = .{ .name = "X-Api-Key", .value = cred } },
            .media_browser => try summary.jellyfinAuthorizationValue(gpa, cred),
            .bearer => try summary.bearerAuthorizationValue(gpa, cred),
            .basic, .basic_optional => try summary.basicAuthorizationValue(gpa, cred),
            .session_cookie => try fetchVaultwardenCookie(client, base_url, cred),
        };
        return .{
            .header = .{ .name = if (method == .session_cookie) "Cookie" else "Authorization", .value = value },
            .secret = value,
        };
    }

    fn deinit(auth: RequestAuth, gpa: std.mem.Allocator) void {
        if (auth.secret) |value| {
            @memset(value, 0);
            gpa.free(value);
        }
    }
};

fn fetchSummaryValue(
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    io: Io,
    adapter: summary.Adapter,
    svc: Service,
    credentials_directory: ?[]const u8,
) !summary.Value {
    if (adapter == .attic) {
        const age = try stampAgeSeconds(io, svc.stamp orelse return error.SummaryUnavailable);
        return .{ .attic = .{ .primed_age_seconds = age } };
    }

    const bytes = if (svc.credential) |name| try readCredentialBytes(arena, io, credentials_directory, name) else null;
    defer if (bytes) |raw| @memset(raw, 0);
    const credential_value = if (bytes) |raw| summary.credentialHeaderValue(raw) orelse return error.InvalidCredential else null;
    if (summary.requiresCredential(adapter) and credential_value == null) return error.CredentialUnavailable;

    const base_url = svc.api orelse svc.url;
    var client: http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    const auth: RequestAuth = try .init(&client, base_url, adapter, credential_value);
    defer auth.deinit(gpa);
    const api = SummaryApi{ .client = &client, .base_url = base_url, .adapter = adapter, .auth = &auth };

    const custom_path = switch (adapter) {
        .sabnzbd => try summary.sabnzbdQueuePath(gpa, credential_value.?),
        .home_assistant => try summary.homeAssistantStatePath(gpa, svc.entity orelse return error.SummaryUnavailable),
        .navidrome => blk: {
            var salt_bytes: [8]u8 = undefined;
            io.random(&salt_bytes);
            const salt = std.fmt.bytesToHex(salt_bytes, .lower);
            break :blk try summary.navidromePath(gpa, credential_value.?, &salt);
        },
        else => null,
    };
    defer if (custom_path) |path| {
        @memset(path, 0);
        gpa.free(path);
    };
    const body = try api.get(custom_path orelse summary.requestPath(adapter).?);
    defer gpa.free(body);

    return switch (adapter) {
        .sonarr, .radarr, .lidarr => .{ .arr = try summary.parseArr(arena, body) },
        .prowlarr => blk: {
            const indexers = try api.get("/api/v1/indexer");
            defer gpa.free(indexers);
            break :blk .{ .prowlarr = try summary.parseProwlarr(arena, body, indexers) };
        },
        .jellyfin => .{ .jellyfin = try summary.parseJellyfin(arena, body) },
        .adguard => blk: {
            const stats = try api.get("/control/stats");
            defer gpa.free(stats);
            break :blk .{ .adguard = try summary.parseAdGuard(arena, body, stats) };
        },
        .qbittorrent => .{ .qbittorrent = try summary.parseQbittorrent(arena, body) },
        .sabnzbd => .{ .sabnzbd = try summary.parseSabnzbd(arena, body) },
        .home_assistant => .{ .home_assistant = try summary.parseHomeAssistant(arena, body) },
        .audiobookshelf => blk: {
            const ids = try summary.parseAudiobookshelfBookLibraries(arena, body);
            var books: summary.Audiobookshelf = .{ .book_count = 0, .duration_seconds = 0 };
            for (ids) |id| {
                const path = try summary.audiobookshelfStatsPath(gpa, id);
                defer gpa.free(path);
                const stats_body = try api.get(path);
                defer gpa.free(stats_body);
                const stats = try summary.parseAudiobookshelfStats(arena, stats_body);
                books.book_count = try std.math.add(u64, books.book_count, stats.items);
                books.duration_seconds = try std.math.add(u64, books.duration_seconds, stats.duration_seconds);
            }
            break :blk .{ .audiobookshelf = books };
        },
        .vaultwarden => .{ .vaultwarden = try summary.parseVaultwarden(arena, body) },
        .maintainerr => .{ .maintainerr = try summary.parseMaintainerr(arena, body) },
        .valheim => .{ .valheim = try summary.parseValheim(arena, body) },
        .calibre => .{ .calibre = try summary.parseCalibre(arena, body) },
        .navidrome => .{ .navidrome = try summary.parseNavidrome(arena, body) },
        .skaldi => .{ .skaldi = try summary.parseSkaldi(arena, body) },
        .tome => .{ .tome = try summary.parseTome(arena, body) },
        .trek => .{ .trek = try summary.parseTrek(arena, body) },
        .ntfy => .{ .ntfy = summary.parseNtfy(arena, body) },
        .mumble, .attic, .backup => unreachable,
    };
}

const SummaryApi = struct {
    client: *http.Client,
    base_url: []const u8,
    adapter: summary.Adapter,
    auth: *const RequestAuth,

    fn get(api: SummaryApi, path: []const u8) ![]u8 {
        const gpa = api.client.allocator;
        const url = try endpointUrl(gpa, api.base_url, path);
        defer {
            @memset(url, 0);
            gpa.free(url);
        }
        const headers: []const http.Header = if (api.auth.header) |*h| h[0..1] else &.{};
        var request = try api.client.request(.GET, try std.Uri.parse(url), .{
            .redirect_behavior = .unhandled,
            .headers = .{ .authorization = .omit },
            .extra_headers = headers,
        });
        defer request.deinit();
        try request.sendBodiless();
        var response = try request.receiveHead(&.{});
        if (!summary.acceptsStatus(api.adapter, response.head.status)) return error.SummaryUnavailable;

        var transfer: [64]u8 = undefined;
        var decompress: http.Decompress = undefined;
        var window: [std.compress.flate.max_window_len]u8 = undefined;
        const reader = response.readerDecompressing(&transfer, &decompress, &window);
        return reader.allocRemaining(gpa, .limited(4 * 1024 * 1024));
    }
};

fn fetchVaultwardenCookie(client: *http.Client, base_url: []const u8, credential_value: []const u8) ![]u8 {
    const gpa = client.allocator;
    const url = try endpointUrl(gpa, base_url, "/admin");
    defer gpa.free(url);
    const body = try summary.vaultwardenLoginBody(gpa, credential_value);
    defer {
        @memset(body, 0);
        gpa.free(body);
    }

    const uri = try std.Uri.parse(url);
    const referer = std.mem.trimEnd(u8, base_url, "/");
    const headers = [_]http.Header{.{ .name = "Referer", .value = referer }};
    var req = try client.request(.POST, uri, .{
        .redirect_behavior = .unhandled,
        .keep_alive = false,
        .headers = .{ .content_type = .{ .override = "application/x-www-form-urlencoded" } },
        .extra_headers = &headers,
    });
    defer req.deinit();

    try req.sendBodyComplete(body);
    var response = try req.receiveHead(&.{});

    var it = response.head.iterateHeaders();
    while (it.next()) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, "set-cookie")) continue;
        const cookie = summary.vaultwardenSessionCookie(header.value) orelse continue;
        return try gpa.dupe(u8, cookie);
    }
    return error.SummaryUnavailable;
}

fn endpointUrl(allocator: std.mem.Allocator, base_url: []const u8, path: []const u8) ![]u8 {
    const root = std.mem.trimEnd(u8, base_url, "/");
    return allocator.print("{s}{s}", .{ root, path });
}

fn timed(io: Io, comptime func: anytype, args: std.meta.ArgsTuple(@TypeOf(func))) ?@typeInfo(@TypeOf(func)).@"fn".return_type.? {
    const Result = @typeInfo(@TypeOf(func)).@"fn".return_type.?;
    const Task = struct {
        fn run(ctx: Io, done: *Io.Event, out: *Result, params: @TypeOf(args)) void {
            defer done.set(ctx);
            out.* = @call(.auto, func, params);
        }
    };
    var done: Io.Event = .unset;
    var result: Result = undefined;
    var future = io.concurrent(Task.run, .{ io, &done, &result, args }) catch return null;
    defer future.cancel(io);
    done.waitTimeout(io, timeout) catch return null;
    return result;
}

test "protected services can be reachable without usable summary responses" {
    for ([_]http.Status{ .ok, .found, .unauthorized, .forbidden }) |status|
        try std.testing.expect(isReachableStatus(status));
    try std.testing.expect(!summary.acceptsStatus(.jellyfin, .unauthorized));
    try std.testing.expect(!isReachableStatus(.not_found));
    try std.testing.expect(!isReachableStatus(.service_unavailable));
    try std.testing.expect(summary.acceptsStatus(.trek, .service_unavailable));
}
