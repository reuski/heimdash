const std = @import("std");

pub const Error = error{
    EmptyName,
    UnsafeName,
};

pub fn validateName(name: []const u8) Error!void {
    if (name.len == 0) return error.EmptyName;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..") or
        std.mem.findAny(u8, name, "/:\x00") != null) return error.UnsafeName;
}

pub fn path(allocator: std.mem.Allocator, directory: []const u8, name: []const u8) ![]u8 {
    try validateName(name);
    return std.Io.Dir.path.join(allocator, &.{ directory, name });
}

test "credential lookup is confined to a single named file" {
    const joined = try path(std.testing.allocator, "/run/credentials", "api-key");
    defer std.testing.allocator.free(joined);
    try std.testing.expectEqualStrings("/run/credentials/api-key", joined);
    try std.testing.expectError(error.EmptyName, path(std.testing.allocator, "/run/credentials", ""));
    for ([_][]const u8{ ".", "..", "bad/name", "bad:name", "bad\x00name" }) |name| {
        try std.testing.expectError(error.UnsafeName, path(std.testing.allocator, "/run/credentials", name));
    }
}
