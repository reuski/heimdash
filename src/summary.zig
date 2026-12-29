const std = @import("std");
const Io = std.Io;
const http = std.http;
const format = @import("format.zig");

pub const Adapter = enum {
    sonarr,
    radarr,
    lidarr,
    prowlarr,
    jellyfin,
    adguard,
    qbittorrent,
    sabnzbd,
    home_assistant,
    audiobookshelf,
    vaultwarden,
    maintainerr,
    valheim,
    calibre,
    navidrome,
    skaldi,
    tome,
    trek,
    mumble,
    attic,
    backup,
    ntfy,
};

pub const Auth = enum {
    none,
    api_key,
    media_browser,
    bearer,
    basic,
    basic_optional,
    subsonic,
    session_cookie,
    query_api_key,
};

pub fn authMethod(adapter: Adapter) Auth {
    return switch (adapter) {
        .maintainerr, .valheim, .skaldi, .tome, .trek, .mumble, .attic, .backup, .ntfy => .none,
        .sonarr, .radarr, .lidarr, .prowlarr => .api_key,
        .jellyfin => .media_browser,
        .qbittorrent, .home_assistant, .audiobookshelf => .bearer,
        .sabnzbd => .query_api_key,
        .calibre => .basic,
        .adguard => .basic_optional,
        .navidrome => .subsonic,
        .vaultwarden => .session_cookie,
    };
}

pub fn requiresCredential(adapter: Adapter) bool {
    return switch (authMethod(adapter)) {
        .none, .basic_optional => false,
        else => true,
    };
}

pub const Arr = struct {
    queue_count: u64,
};

pub const Prowlarr = struct {
    health_count: u64,
    indexer_count: u64,
};

pub const Jellyfin = struct {
    movie_count: u64,
    series_count: u64,
};

pub const AdGuard = struct {
    protection_enabled: bool,
    query_count: u64,
    blocked_count: u64,
};

pub const Qbittorrent = struct {
    download_speed: u64,
    upload_speed: u64,
};

pub const Sabnzbd = struct {
    queue_count: u64,
    paused: bool,
};

pub const HomeAssistant = struct {
    entity_name: []const u8,
    entity_state: []const u8,
    entity_unit: ?[]const u8 = null,
    temperature: ?f64 = null,
    temperature_unit: ?[]const u8 = null,
};

pub const Audiobookshelf = struct {
    book_count: u64,
    duration_seconds: u64,
};

pub const AudiobookshelfStats = struct {
    items: u64,
    duration_seconds: u64,
};

pub const Vaultwarden = struct {
    user_count: u64,
};

pub const Maintainerr = struct {
    reclaimable_count: u64,
    reclaimable_bytes: u64,
};

pub const Valheim = struct {
    online: bool,
    players: u8,
    max_players: u8,
};

pub const Calibre = struct {
    books: u64,
};

pub const Navidrome = struct {
    song_count: u64,
};

pub const Skaldi = struct {
    playback: Playback,
    queue: u64,

    pub const Playback = enum { idle, playing, paused, unknown };
};

pub const Tome = struct {
    currently_reading: u64,
    books_read_this_year: u64,
};

pub const Trek = enum { ready, unavailable };

pub const Mumble = struct {
    users: u32,
    max_users: u32,
};

pub const Attic = struct {
    primed_age_seconds: u64,
};

pub const Backup = struct {
    age_seconds: u64,
};

pub const backup_stale_seconds: u64 = 36 * 60 * 60;

pub const Ntfy = struct {
    count: u64,
};

pub const UserPassword = struct {
    username: []const u8,
    password: []const u8,
};

pub const Value = union(enum) {
    arr: Arr,
    prowlarr: Prowlarr,
    jellyfin: Jellyfin,
    adguard: AdGuard,
    qbittorrent: Qbittorrent,
    sabnzbd: Sabnzbd,
    home_assistant: HomeAssistant,
    audiobookshelf: Audiobookshelf,
    vaultwarden: Vaultwarden,
    maintainerr: Maintainerr,
    valheim: Valheim,
    calibre: Calibre,
    navidrome: Navidrome,
    skaldi: Skaldi,
    tome: Tome,
    trek: Trek,
    mumble: Mumble,
    attic: Attic,
    backup: Backup,
    ntfy: Ntfy,

    pub fn write(value: Value, w: *Io.Writer) !void {
        switch (value) {
            .arr => |item| try w.print("queue {d}", .{item.queue_count}),
            .prowlarr => |item| {
                try writeCount(w, item.indexer_count, "indexer");
                if (item.health_count > 0) {
                    try w.writeByte(' ');
                    try writeCount(w, item.health_count, "alert");
                }
            },
            .jellyfin => |item| {
                try writeCount(w, item.movie_count, "film");
                try w.writeByte(' ');
                try writeCount(w, item.series_count, "show");
            },
            .adguard => |item| if (item.protection_enabled) {
                try w.print("blocked {d}%", .{blockedPercent(item.blocked_count, item.query_count)});
            } else {
                try w.writeAll("protection off");
            },
            .qbittorrent => |item| try format.transferSpeeds(w, item.download_speed, item.upload_speed),
            .sabnzbd => |item| if (item.paused) {
                if (item.queue_count == 0) {
                    try w.writeAll("paused");
                } else {
                    try w.print("paused {d} queued", .{item.queue_count});
                }
            } else if (item.queue_count == 0) {
                try w.writeAll("idle");
            } else {
                try w.print("{d} queued", .{item.queue_count});
            },
            .home_assistant => |item| if (item.temperature) |temperature| {
                try w.print("{d:.0}", .{temperature});
                if (item.temperature_unit) |unit| try w.writeAll(unit);
                try w.print(" {s}", .{item.entity_state});
            } else {
                try w.print("{s} {s}", .{ item.entity_name, item.entity_state });
                if (item.entity_unit) |unit| try w.print(" {s}", .{unit});
            },
            .audiobookshelf => |item| {
                try writeCount(w, item.book_count, "book");
                if (item.duration_seconds > 0) try w.print(" {d}h", .{item.duration_seconds / 3600});
            },
            .vaultwarden => |item| try writeCount(w, item.user_count, "user"),
            .maintainerr => |item| if (item.reclaimable_bytes > 0) {
                var bytes_buf: [32]u8 = undefined;
                try w.writeAll(format.bytes(&bytes_buf, item.reclaimable_bytes));
            } else {
                try writeCount(w, item.reclaimable_count, "item");
            },
            .valheim => |item| if (!item.online) {
                try w.writeAll("offline");
            } else if (item.max_players > 0) {
                try w.print("{d}/{d} online", .{ item.players, item.max_players });
            } else {
                try w.print("{d} online", .{item.players});
            },
            .calibre => |item| try writeCount(w, item.books, "book"),
            .navidrome => |item| try writeCount(w, item.song_count, "song"),
            .skaldi => |item| switch (item.playback) {
                .idle, .unknown => try w.print("{d} queued", .{item.queue}),
                .playing => try w.print("\u{25B6} {d} queued", .{item.queue}),
                .paused => try w.print("\u{23F8} {d} queued", .{item.queue}),
            },
            .tome => |item| try w.print("{d} reading {d} YTD", .{ item.currently_reading, item.books_read_this_year }),
            .trek => |item| try w.writeAll(@tagName(item)),
            .mumble => |item| if (item.max_users > 0) {
                try w.print("{d}/{d} online", .{ item.users, item.max_users });
            } else {
                try w.print("{d} online", .{item.users});
            },
            .attic => |item| try writeAge(w, "primed ", item.primed_age_seconds),
            .backup => |item| try writeAge(w, "", item.age_seconds),
            .ntfy => |item| if (item.count == 0) {
                try w.writeAll("idle");
            } else {
                try w.print("{d} new", .{item.count});
            },
        }
    }
};

const ArrQueueJson = struct {
    totalCount: u64,
};

const JellyfinCountsJson = struct {
    MovieCount: u64 = 0,
    SeriesCount: u64 = 0,
};

const AdGuardStatusJson = struct {
    protection_enabled: bool,
};

const AdGuardStatsJson = struct {
    num_dns_queries: u64,
    num_blocked_filtering: u64,
};

const QbittorrentTransferJson = struct {
    dl_info_speed: u64,
    up_info_speed: u64,
};

const SabnzbdQueueJson = struct {
    paused: bool,
    noofslots_total: u64,
};

const SabnzbdResponseJson = struct {
    queue: SabnzbdQueueJson,
};

const HomeAssistantAttributesJson = struct {
    friendly_name: ?[]const u8 = null,
    unit_of_measurement: ?[]const u8 = null,
    temperature: ?f64 = null,
    temperature_unit: ?[]const u8 = null,
};

const HomeAssistantEntityJson = struct {
    entity_id: []const u8,
    state: []const u8,
    attributes: HomeAssistantAttributesJson = .{},
};

const AudiobookshelfLibraryJson = struct {
    id: []const u8 = "",
    mediaType: []const u8 = "",
};

const AudiobookshelfLibrariesJson = struct {
    libraries: []const AudiobookshelfLibraryJson = &.{},
};

const AudiobookshelfStatsJson = struct {
    totalItems: u64 = 0,
    totalDuration: f64 = 0,
};

const MaintainerrCollectionSummaryJson = struct {
    reclaimableCollectionCount: u64 = 0,
    reclaimableMovieCount: u64 = 0,
    reclaimableShowCount: u64 = 0,
    reclaimableSeasonCount: u64 = 0,
    reclaimableEpisodeCount: u64 = 0,
    movieSizeBytes: u64 = 0,
    showSizeBytes: u64 = 0,
    seasonSizeBytes: u64 = 0,
    episodeSizeBytes: u64 = 0,
};

const MaintainerrStorageMetricsJson = struct {
    collectionSummary: MaintainerrCollectionSummaryJson = .{},
};

const ValheimStatusJson = struct {
    online: bool = false,
    players: u8 = 0,
    max_players: u8 = 0,
};

const NavidromeScanStatusJson = struct {
    count: u64 = 0,
};

const NavidromeResponseJson = struct {
    status: []const u8 = "",
    scanStatus: NavidromeScanStatusJson = .{},
};

const NavidromeStatusJson = struct {
    @"subsonic-response": NavidromeResponseJson = .{},
};

const SkaldiHealthJson = struct {
    playback: []const u8 = "",
    queue: u64 = 0,
};

const TomeBooksReadJson = struct {
    thisYear: u64 = 0,
};

const TomeOverviewJson = struct {
    currentlyReading: u64 = 0,
    booksRead: TomeBooksReadJson = .{},
};

const NtfyMessageJson = struct {
    event: []const u8 = "",
};

pub fn adapterForKind(kind: []const u8) ?Adapter {
    const adapters = std.StaticStringMapWithEql(Adapter, std.static_string_map.eqlAsciiIgnoreCase).initEnum();
    return adapters.get(kind);
}

pub fn requestPath(adapter: Adapter) ?[]const u8 {
    return switch (adapter) {
        .sonarr, .radarr => "/api/v3/queue/status",
        .lidarr => "/api/v1/queue/status",
        .prowlarr => "/api/v1/health",
        .jellyfin => "/Items/Counts",
        .adguard => "/control/status",
        .qbittorrent => "/api/v2/transfer/info",
        .audiobookshelf => "/api/libraries",
        .vaultwarden => "/admin/users",
        .maintainerr => "/api/storage-metrics",
        .valheim => "/status",
        .calibre => "/opds/stats",
        .skaldi => "/health",
        .tome => "/api/stats/overview",
        .trek => "/api/health/ready",
        .ntfy => "/json?poll=1&since=24h",
        .sabnzbd, .home_assistant, .navidrome, .mumble, .attic, .backup => null,
    };
}

fn blockedPercent(blocked: u64, queries: u64) u64 {
    if (queries == 0) return 0;
    const percent = (@as(u128, blocked) * 100 + queries / 2) / queries;
    return @intCast(@min(100, percent));
}

pub fn sabnzbdQueuePath(allocator: std.mem.Allocator, api_key: []const u8) ![]u8 {
    var aw: Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    try aw.writer.writeAll("/api?mode=queue&limit=1&output=json&apikey=");
    try writeFormValue(&aw.writer, api_key);
    return try aw.toOwnedSlice();
}

pub fn homeAssistantStatePath(allocator: std.mem.Allocator, entity_id: []const u8) ![]u8 {
    const entity: std.Uri.Component = .{ .raw = entity_id };
    return allocator.print("/api/states/{f}", .{std.fmt.alt(entity, .formatEscaped)});
}

pub fn audiobookshelfStatsPath(allocator: std.mem.Allocator, library_id: []const u8) ![]u8 {
    const library: std.Uri.Component = .{ .raw = library_id };
    return allocator.print("/api/libraries/{f}/stats", .{std.fmt.alt(library, .formatEscaped)});
}

pub fn credentialHeaderValue(bytes: []const u8) ?[]const u8 {
    const value = std.mem.trim(u8, bytes, " \t\r\n");
    if (value.len == 0) return null;
    for (value) |c| if (std.ascii.isControl(c)) return null;
    return value;
}

pub fn userPassword(bytes: []const u8) ?UserPassword {
    const value = credentialHeaderValue(bytes) orelse return null;
    const username, const password = std.mem.cutScalar(u8, value, ':') orelse return null;
    if (username.len == 0 or password.len == 0) return null;
    return .{ .username = username, .password = password };
}

pub fn basicAuthorizationValue(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const value = credentialHeaderValue(bytes) orelse return error.InvalidCredential;
    if (userPassword(value) == null) return error.InvalidCredential;
    const prefix = "Basic ";
    const encoded_len = std.base64.standard.Encoder.calcSize(value.len);
    const out = try allocator.alloc(u8, prefix.len + encoded_len);
    @memcpy(out[0..prefix.len], prefix);
    _ = std.base64.standard.Encoder.encode(out[prefix.len..], value);
    return out;
}

pub fn bearerAuthorizationValue(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const value = credentialHeaderValue(bytes) orelse return error.InvalidCredential;
    return allocator.print("Bearer {s}", .{value});
}

pub fn jellyfinAuthorizationValue(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const value = credentialHeaderValue(bytes) orelse return error.InvalidCredential;
    if (std.mem.findAny(u8, value, "\"\\,") != null) return error.InvalidCredential;
    return allocator.print("MediaBrowser Token=\"{s}\"", .{value});
}

pub fn navidromePath(allocator: std.mem.Allocator, bytes: []const u8, salt: []const u8) ![]u8 {
    const account = userPassword(bytes) orelse return error.InvalidCredential;
    if (salt.len == 0) return error.InvalidCredential;

    var digest: [std.crypto.hash.Md5.digest_length]u8 = undefined;
    var hash = std.crypto.hash.Md5.init(.{});
    hash.update(account.password);
    hash.update(salt);
    hash.final(&digest);
    const token = std.fmt.bytesToHex(digest, .lower);

    var aw: Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    try aw.writer.writeAll("/rest/getScanStatus.view?u=");
    try writeFormValue(&aw.writer, account.username);
    try aw.writer.writeAll("&t=");
    try aw.writer.writeAll(&token);
    try aw.writer.writeAll("&s=");
    try writeFormValue(&aw.writer, salt);
    try aw.writer.writeAll("&v=1.16.1&c=heimdash&f=json");
    return try aw.toOwnedSlice();
}

pub fn vaultwardenLoginBody(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    const token = credentialHeaderValue(bytes) orelse return error.InvalidCredential;
    var aw: Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    try aw.writer.writeAll("token=");
    try writeFormValue(&aw.writer, token);
    return try aw.toOwnedSlice();
}

pub fn vaultwardenSessionCookie(set_cookie: []const u8) ?[]const u8 {
    const value = std.mem.trim(u8, set_cookie, " \t\r\n");
    const eq = std.mem.findScalar(u8, value, '=') orelse return null;
    if (!std.mem.eql(u8, value[0..eq], "VW_ADMIN")) return null;
    const end = std.mem.findScalar(u8, value, ';') orelse value.len;
    const cookie = value[0..end];
    if (cookie.len <= eq + 1) return null;
    if (std.mem.findAny(u8, cookie, " \t\r\n;") != null) return null;
    return cookie;
}

pub fn acceptsStatus(adapter: Adapter, status: http.Status) bool {
    return status.class() == .success or (adapter == .trek and status == .service_unavailable);
}

fn parseJson(comptime T: type, allocator: std.mem.Allocator, body: []const u8) !T {
    return std.json.parseFromSliceLeaky(T, allocator, body, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });
}

pub fn parseArr(allocator: std.mem.Allocator, queue_json: []const u8) !Arr {
    const queue = try parseJson(ArrQueueJson, allocator, queue_json);
    return .{ .queue_count = queue.totalCount };
}

pub fn parseProwlarr(allocator: std.mem.Allocator, health_json: []const u8, indexer_json: []const u8) !Prowlarr {
    const health = try parseJson([]const struct {}, allocator, health_json);
    const indexers = try parseJson([]const struct {}, allocator, indexer_json);
    return .{ .health_count = health.len, .indexer_count = indexers.len };
}

pub fn parseJellyfin(allocator: std.mem.Allocator, counts_json: []const u8) !Jellyfin {
    const counts = try parseJson(JellyfinCountsJson, allocator, counts_json);
    return .{ .movie_count = counts.MovieCount, .series_count = counts.SeriesCount };
}

pub fn parseAdGuard(allocator: std.mem.Allocator, status_json: []const u8, stats_json: []const u8) !AdGuard {
    const status = try parseJson(AdGuardStatusJson, allocator, status_json);
    const stats = try parseJson(AdGuardStatsJson, allocator, stats_json);
    return .{
        .protection_enabled = status.protection_enabled,
        .query_count = stats.num_dns_queries,
        .blocked_count = stats.num_blocked_filtering,
    };
}

pub fn parseQbittorrent(allocator: std.mem.Allocator, transfer_json: []const u8) !Qbittorrent {
    const transfer = try parseJson(QbittorrentTransferJson, allocator, transfer_json);
    return .{ .download_speed = transfer.dl_info_speed, .upload_speed = transfer.up_info_speed };
}

pub fn parseSabnzbd(allocator: std.mem.Allocator, queue_json: []const u8) !Sabnzbd {
    const parsed = try parseJson(SabnzbdResponseJson, allocator, queue_json);
    return .{
        .queue_count = parsed.queue.noofslots_total,
        .paused = parsed.queue.paused,
    };
}

pub fn parseHomeAssistant(allocator: std.mem.Allocator, entity_json: []const u8) !HomeAssistant {
    const entity = try parseJson(HomeAssistantEntityJson, allocator, entity_json);
    if (entity.entity_id.len == 0) return error.MissingEntity;
    if (entity.state.len == 0) return error.MissingEntityState;
    const name = nonempty(entity.attributes.friendly_name) orelse entity.entity_id;
    return .{
        .entity_name = name,
        .entity_state = entity.state,
        .entity_unit = nonempty(entity.attributes.unit_of_measurement),
        .temperature = entity.attributes.temperature,
        .temperature_unit = nonempty(entity.attributes.temperature_unit),
    };
}

fn nonempty(value: ?[]const u8) ?[]const u8 {
    const text = value orelse return null;
    return if (text.len == 0) null else text;
}

pub fn parseAudiobookshelfBookLibraries(allocator: std.mem.Allocator, libraries_json: []const u8) ![]const []const u8 {
    const parsed = try parseJson(AudiobookshelfLibrariesJson, allocator, libraries_json);
    const ids = try allocator.alloc([]const u8, parsed.libraries.len);
    var count: usize = 0;
    for (parsed.libraries) |library| {
        if (!std.mem.eql(u8, library.mediaType, "book")) continue;
        if (library.id.len == 0) return error.MissingLibraryId;
        ids[count] = library.id;
        count += 1;
    }
    return ids[0..count];
}

pub fn parseAudiobookshelfStats(allocator: std.mem.Allocator, stats_json: []const u8) !AudiobookshelfStats {
    const stats = try parseJson(AudiobookshelfStatsJson, allocator, stats_json);
    if (!(stats.totalDuration >= 0 and stats.totalDuration < 0x1p64)) return error.InvalidDuration;
    return .{ .items = stats.totalItems, .duration_seconds = @intFromFloat(stats.totalDuration) };
}

pub fn parseVaultwarden(allocator: std.mem.Allocator, users_json: []const u8) !Vaultwarden {
    const users = try parseJson([]const struct {}, allocator, users_json);
    return .{ .user_count = users.len };
}

pub fn parseMaintainerr(allocator: std.mem.Allocator, metrics_json: []const u8) !Maintainerr {
    const metrics = try parseJson(MaintainerrStorageMetricsJson, allocator, metrics_json);
    const data = metrics.collectionSummary;
    return .{
        .reclaimable_count = if (data.reclaimableCollectionCount != 0) data.reclaimableCollectionCount else try sum(&.{
            data.reclaimableMovieCount, data.reclaimableShowCount, data.reclaimableSeasonCount, data.reclaimableEpisodeCount,
        }),
        .reclaimable_bytes = try sum(&.{ data.movieSizeBytes, data.showSizeBytes, data.seasonSizeBytes, data.episodeSizeBytes }),
    };
}

fn sum(values: []const u64) !u64 {
    var total: u64 = 0;
    for (values) |value| total = try std.math.add(u64, total, value);
    return total;
}

pub fn parseValheim(allocator: std.mem.Allocator, status_json: []const u8) !Valheim {
    const status = try parseJson(ValheimStatusJson, allocator, status_json);
    return .{ .online = status.online, .players = status.players, .max_players = status.max_players };
}

pub fn parseCalibre(allocator: std.mem.Allocator, stats_json: []const u8) !Calibre {
    return parseJson(Calibre, allocator, stats_json);
}

pub fn parseNavidrome(allocator: std.mem.Allocator, status_json: []const u8) !Navidrome {
    const parsed = try parseJson(NavidromeStatusJson, allocator, status_json);
    const response = parsed.@"subsonic-response";
    if (!std.mem.eql(u8, response.status, "ok")) return error.SummaryUnavailable;
    return .{ .song_count = response.scanStatus.count };
}

pub fn parseSkaldi(allocator: std.mem.Allocator, health_json: []const u8) !Skaldi {
    const health = try parseJson(SkaldiHealthJson, allocator, health_json);
    const playback = std.meta.stringToEnum(Skaldi.Playback, health.playback) orelse .unknown;
    return .{ .playback = playback, .queue = health.queue };
}

pub const UdpEndpoint = struct {
    host: []const u8,
    port: u16,
};

pub fn udpEndpoint(url: []const u8) !UdpEndpoint {
    const authority = std.mem.cutPrefix(u8, url, "udp://") orelse return error.InvalidEndpoint;
    const raw, const port_text = std.mem.cutScalarLast(u8, authority, ':') orelse return error.InvalidEndpoint;
    const host = if (std.mem.cutPrefix(u8, raw, "[")) |v| std.mem.cutSuffix(u8, v, "]") orelse return error.InvalidEndpoint else raw;
    if (host.len == 0) return error.InvalidEndpoint;
    const port = std.fmt.parseInt(u16, port_text, 10) catch return error.InvalidEndpoint;
    if (port == 0) return error.InvalidEndpoint;
    return .{ .host = host, .port = port };
}

pub fn mumblePingRequest(ident: u64) [12]u8 {
    var request: [12]u8 = @splat(0);
    std.mem.writeInt(u64, request[4..12], ident, .big);
    return request;
}

pub fn parseMumblePing(reply: []const u8, ident: u64) !Mumble {
    if (reply.len < 24) return error.SummaryUnavailable;
    if (std.mem.readInt(u64, reply[4..12], .big) != ident) return error.SummaryUnavailable;
    return .{
        .users = std.mem.readInt(u32, reply[12..16], .big),
        .max_users = std.mem.readInt(u32, reply[16..20], .big),
    };
}

pub fn parseTome(allocator: std.mem.Allocator, overview_json: []const u8) !Tome {
    const overview = try parseJson(TomeOverviewJson, allocator, overview_json);
    return .{
        .currently_reading = overview.currentlyReading,
        .books_read_this_year = overview.booksRead.thisYear,
    };
}

pub fn parseTrek(allocator: std.mem.Allocator, health_json: []const u8) !Trek {
    const health = try parseJson(struct { status: Trek }, allocator, health_json);
    return health.status;
}

pub fn parseNtfy(allocator: std.mem.Allocator, body: []const u8) Ntfy {
    var count: u64 = 0;
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;
        const message = parseJson(NtfyMessageJson, allocator, line) catch continue;
        if (!std.mem.eql(u8, message.event, "message")) continue;
        count += 1;
    }
    return .{ .count = count };
}

pub fn parseStampSeconds(text: []const u8) ?u64 {
    const value = std.mem.trim(u8, text, " \t\r\n");
    if (value.len == 0) return null;
    return std.fmt.parseInt(u64, value, 10) catch null;
}

fn writeCount(w: *Io.Writer, count: u64, noun: []const u8) !void {
    try w.print("{d} {s}", .{ count, noun });
    if (count != 1) try w.writeByte('s');
}

fn writeAge(w: *Io.Writer, prefix: []const u8, age_seconds: u64) !void {
    if (age_seconds < 60) {
        try w.print("{s}just now", .{prefix});
    } else if (age_seconds < 3600) {
        try w.print("{s}{d}m ago", .{ prefix, age_seconds / 60 });
    } else if (age_seconds < 86400) {
        try w.print("{s}{d}h ago", .{ prefix, age_seconds / 3600 });
    } else {
        try w.print("{s}{d}d ago", .{ prefix, age_seconds / 86400 });
    }
}

fn writeFormValue(w: *Io.Writer, value: []const u8) !void {
    for (value) |c| {
        if (c == ' ') {
            try w.writeByte('+');
        } else if (isFormUnreserved(c)) {
            try w.writeByte(c);
        } else {
            try w.print("%{X:0>2}", .{c});
        }
    }
}

fn isFormUnreserved(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '*' or c == '-' or c == '.' or c == '_';
}

test "service kinds select the right API and credential scheme" {
    try std.testing.expectEqual(.home_assistant, adapterForKind("Home_Assistant"));
    try std.testing.expectEqual(null, adapterForKind("other"));
    try std.testing.expectEqualStrings("/api/v3/queue/status", requestPath(.sonarr).?);
    try std.testing.expectEqualStrings("/api/v1/queue/status", requestPath(.lidarr).?);
    try std.testing.expectEqualStrings("/Items/Counts", requestPath(.jellyfin).?);
    try std.testing.expectEqual(.media_browser, authMethod(.jellyfin));
    try std.testing.expectEqual(.session_cookie, authMethod(.vaultwarden));
    try std.testing.expect(requiresCredential(.sabnzbd));
    try std.testing.expect(!requiresCredential(.adguard));
    try std.testing.expect(!requiresCredential(.trek));
}

test "paths encode segments separately from query values" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("/api/states/sensor.a%20b", try homeAssistantStatePath(a, "sensor.a b"));
    try std.testing.expectEqualStrings("/api/libraries/a%2Fb/stats", try audiobookshelfStatsPath(a, "a/b"));
    try std.testing.expectEqualStrings("/api?mode=queue&limit=1&output=json&apikey=a+b%26%2B%3D", try sabnzbdQueuePath(a, "a b&+="));
    try std.testing.expectEqualStrings(
        "/rest/getScanStatus.view?u=admin&t=a34b73cdd2cd20e8d06d1bff5f11cd3b&s=c19b2d&v=1.16.1&c=heimdash&f=json",
        try navidromePath(a, "admin:s3cret\n", "c19b2d"),
    );
    try std.testing.expectError(error.InvalidCredential, navidromePath(a, "admin:s3cret", ""));
}

test "credentials trim file endings, reject injected headers and isolate the admin cookie" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("Basic YWRtaW46czNjcmV0", try basicAuthorizationValue(a, "admin:s3cret\n"));
    try std.testing.expectEqualStrings("MediaBrowser Token=\"key\"", try jellyfinAuthorizationValue(a, "key\n"));
    try std.testing.expectError(error.InvalidCredential, jellyfinAuthorizationValue(a, "x\", Token=\"y"));
    try std.testing.expectEqualStrings("Bearer token", try bearerAuthorizationValue(a, " token\n"));
    try std.testing.expectError(error.InvalidCredential, bearerAuthorizationValue(a, "x\r\nother: value"));
    for ([_][]const u8{ "", "admin", ":password", "admin:" }) |bad| {
        try std.testing.expectError(error.InvalidCredential, basicAuthorizationValue(a, bad));
    }
    try std.testing.expectEqualStrings("token=s3cret+token%2B", try vaultwardenLoginBody(a, " s3cret token+\n"));
    try std.testing.expectEqualStrings("VW_ADMIN=abc", vaultwardenSessionCookie("VW_ADMIN=abc; Path=/; HttpOnly").?);
    try std.testing.expect(vaultwardenSessionCookie("session=abc") == null);
    try std.testing.expect(vaultwardenSessionCookie("VW_ADMIN=") == null);
}

fn expectSummary(expected: []const u8, value: Value) !void {
    var buf: [128]u8 = undefined;
    var writer = Io.Writer.fixed(&buf);
    try value.write(&writer);
    try std.testing.expectEqualStrings(expected, writer.buffered());
}

test "download services show queue state, health alerts and transfer direction" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectSummary("queue 3", .{ .arr = try parseArr(a, "{\"totalCount\":3,\"unknown\":true}") });
    try expectSummary("3 indexers 2 alerts", .{ .prowlarr = try parseProwlarr(a, "[{},{}]", "[{},{},{}]") });
    try expectSummary("1 indexer", .{ .prowlarr = try parseProwlarr(a, "[]", "[{}]") });
    try expectSummary("▼ 1.0M/s ▲ 2.0K/s", .{ .qbittorrent = try parseQbittorrent(a, "{\"dl_info_speed\":1048576,\"up_info_speed\":2048}") });
    try expectSummary("paused 3 queued", .{ .sabnzbd = try parseSabnzbd(a, "{\"queue\":{\"paused\":true,\"noofslots_total\":3}}") });
    try expectSummary("idle", .{ .sabnzbd = try parseSabnzbd(a, "{\"queue\":{\"paused\":false,\"noofslots_total\":0}}") });
    try std.testing.expectError(error.MissingField, parseArr(a, "{}"));
    try std.testing.expectError(error.MissingField, parseSabnzbd(a, "{\"queue\":{\"paused\":false}}"));
    try std.testing.expectError(error.UnexpectedEndOfInput, parseQbittorrent(a, "{"));
}

test "Home Assistant sensor and weather summaries own their strings after the response is freed" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body = try a.dupe(u8,
        \\{"entity_id":"sensor.kitchen","state":"21.4","attributes":{"friendly_name":"Kitchen","unit_of_measurement":"°C"}}
    );
    const sensor = try parseHomeAssistant(a, body);
    @memset(body, 0);
    try expectSummary("Kitchen 21.4 °C", .{ .home_assistant = sensor });
    const weather = try parseHomeAssistant(a,
        \\{"entity_id":"weather.home","state":"cloudy","attributes":{"temperature":11.6,"temperature_unit":"°C"}}
    );
    try expectSummary("12°C cloudy", .{ .home_assistant = weather });
    try std.testing.expectError(error.MissingEntityState, parseHomeAssistant(a, "{\"entity_id\":\"sensor.x\",\"state\":\"\"}"));
}

test "media summaries ignore unrelated fields and reject failed scans" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectSummary("320 films 45 shows", .{ .jellyfin = try parseJellyfin(a, "{\"MovieCount\":320,\"SeriesCount\":45,\"EpisodeCount\":1280}") });
    try expectSummary("128 books", .{ .calibre = try parseCalibre(a, "{\"books\":128,\"authors\":42}") });
    try std.testing.expectError(error.MissingField, parseCalibre(a, "{}"));
    const scan = try parseNavidrome(a,
        \\{"subsonic-response":{"status":"ok","scanStatus":{"folderCount":3,"count":12345}}}
    );
    try expectSummary("12345 songs", .{ .navidrome = scan });
    try std.testing.expectError(error.SummaryUnavailable, parseNavidrome(a, "{\"subsonic-response\":{\"status\":\"failed\"}}"));
    try expectSummary("▶ 4 queued", .{ .skaldi = try parseSkaldi(a, "{\"playback\":\"playing\",\"queue\":4}") });
    try expectSummary("0 queued", .{ .skaldi = try parseSkaldi(a, "{}") });
    try expectSummary("2 reading 12 YTD", .{ .tome = try parseTome(a, "{\"booksRead\":{\"thisYear\":12},\"currentlyReading\":2}") });
}

test "Audiobookshelf only counts book libraries and validates durations" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ids = try parseAudiobookshelfBookLibraries(a,
        \\{"libraries":[{"id":"a","mediaType":"book"},{"id":"b","mediaType":"podcast"},{"id":"c","mediaType":"book"}]}
    );
    try std.testing.expectEqual(2, ids.len);
    try std.testing.expectEqualStrings("c", ids[1]);
    try std.testing.expectError(error.MissingLibraryId, parseAudiobookshelfBookLibraries(a, "{\"libraries\":[{\"mediaType\":\"book\"}]}"));
    const stats = try parseAudiobookshelfStats(a, "{\"totalItems\":42,\"totalDuration\":12000.946}");
    try std.testing.expectEqual(12000, stats.duration_seconds);
    try expectSummary("42 books 3h", .{ .audiobookshelf = .{ .book_count = stats.items, .duration_seconds = stats.duration_seconds } });
    try std.testing.expectError(error.InvalidDuration, parseAudiobookshelfStats(a, "{\"totalDuration\":1e30}"));
}

test "storage summaries prefer reclaimable bytes and guard totals against overflow" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const metrics = try parseMaintainerr(a,
        \\{"collectionSummary":{"movieSizeBytes":1073741824,"showSizeBytes":2147483648}}
    );
    try expectSummary("3.0 GiB", .{ .maintainerr = metrics });
    try expectSummary("5 items", .{ .maintainerr = try parseMaintainerr(a, "{\"collectionSummary\":{\"reclaimableMovieCount\":5}}") });
    try std.testing.expectError(error.Overflow, parseMaintainerr(a,
        \\{"collectionSummary":{"movieSizeBytes":18446744073709551615,"showSizeBytes":1}}
    ));
}

test "network services report DNS filtering, registered users, readiness and actual notifications" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dns = try parseAdGuard(a, "{\"protection_enabled\":true}", "{\"num_dns_queries\":1200,\"num_blocked_filtering\":83}");
    try expectSummary("blocked 7%", .{ .adguard = dns });
    try std.testing.expectEqual(0, blockedPercent(0, 0));
    try std.testing.expectEqual(100, blockedPercent(std.math.maxInt(u64), std.math.maxInt(u64)));
    try expectSummary("2 users", .{ .vaultwarden = try parseVaultwarden(a, "[{\"Email\":\"a\"},{}]") });
    try std.testing.expect(!acceptsStatus(.sonarr, .service_unavailable));
    try expectSummary("ready", .{ .trek = try parseTrek(a, "{\"status\":\"ready\"}") });
    try expectSummary("unavailable", .{ .trek = try parseTrek(a, "{\"status\":\"unavailable\"}") });
    const events =
        \\{"event":"message","id":"a"}
        \\{"event":"open"}
        \\invalid
        \\{"event":"message","id":"b"}
    ;
    try expectSummary("2 new", .{ .ntfy = parseNtfy(a, events) });
    try expectSummary("idle", .{ .ntfy = parseNtfy(a, "") });
}

test "Valheim distinguishes an empty server from an offline world" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try expectSummary("0/10 online", .{ .valheim = try parseValheim(arena.allocator(), "{\"online\":true,\"max_players\":10}") });
    try expectSummary("offline", .{ .valheim = try parseValheim(arena.allocator(), "{\"online\":false}") });
}

test "Mumble endpoint and ping reject missing ports, short replies and mismatched identifiers" {
    const endpoint = try udpEndpoint("udp://127.0.0.1:64738");
    try std.testing.expectEqualStrings("127.0.0.1", endpoint.host);
    try std.testing.expectEqual(64738, endpoint.port);
    try std.testing.expectEqualStrings("::1", (try udpEndpoint("udp://[::1]:64738")).host);
    for ([_][]const u8{ "http://host:123", "udp://host", "udp://:123", "udp://host:0" }) |url|
        try std.testing.expectError(error.InvalidEndpoint, udpEndpoint(url));

    const id = 0x0102030405060708;
    var reply: [24]u8 = @splat(0);
    reply[0..12].* = mumblePingRequest(id);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8 }, reply[0..12]);
    std.mem.writeInt(u32, reply[12..16], 2, .big);
    std.mem.writeInt(u32, reply[16..20], 100, .big);
    try expectSummary("2/100 online", .{ .mumble = try parseMumblePing(&reply, id) });
    try std.testing.expectError(error.SummaryUnavailable, parseMumblePing(reply[0..12], id));
    try std.testing.expectError(error.SummaryUnavailable, parseMumblePing(&reply, id + 1));
}

test "stamp ages roll over at minute, hour and day boundaries" {
    try std.testing.expectEqual(1719421200, parseStampSeconds("1719421200\n"));
    try std.testing.expectEqual(null, parseStampSeconds("invalid"));
    try expectSummary("primed just now", .{ .attic = .{ .primed_age_seconds = 59 } });
    try expectSummary("primed 1m ago", .{ .attic = .{ .primed_age_seconds = 60 } });
    try expectSummary("1h ago", .{ .backup = .{ .age_seconds = 3600 } });
    try expectSummary("1d ago", .{ .backup = .{ .age_seconds = 86400 } });
}
