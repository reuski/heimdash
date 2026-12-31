const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    inline for (.{ "index.html", "style.css", "datastar.js" }) |name| {
        exe_mod.addAnonymousImport(name, .{
            .root_source_file = b.path("assets/" ++ name),
        });
    }

    const exe = b.addExecutable(.{
        .name = "heimdash",
        .root_module = exe_mod,
    });

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run heimdash");
    run_step.dependOn(&run_cmd.step);

    const test_mod = b.createModule(.{
        .root_source_file = b.path("build.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_mod.addAnonymousImport("index.html", .{ .root_source_file = b.path("assets/index.html") });
    const unit_tests = b.addTest(.{ .root_module = test_mod });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
}

test {
    inline for (.{
        @import("src/health.zig"),
        @import("src/format.zig"),
        @import("src/credential.zig"),
        @import("src/summary.zig"),
        @import("src/service.zig"),
        @import("src/metric.zig"),
        @import("src/host.zig"),
        @import("src/sampler.zig"),
        @import("src/render.zig"),
    }) |module| std.testing.refAllDecls(module);
}
