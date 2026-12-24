const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // 1. CLI Tool: viethoa.exe
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe_mod.linkSystemLibrary("gdi32", .{});
    exe_mod.linkSystemLibrary("user32", .{});
    const exe = b.addExecutable(.{
        .name = "viethoa",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    // 2. Runtime Proxy DLL: dinput8.dll (x86-windows for Steam v1 32-bit EXE)
    const dll_target = b.resolveTargetQuery(.{
        .cpu_arch = .x86,
        .os_tag = .windows,
    });
    const dll_mod = b.createModule(.{
        .root_source_file = b.path("src/dinput8_proxy.zig"),
        .target = dll_target,
        .optimize = .ReleaseFast,
    });
    const dll = b.addLibrary(.{
        .name = "dinput8",
        .linkage = .dynamic,
        .root_module = dll_mod,
    });
    dll_mod.linkSystemLibrary("kernel32", .{});
    dll_mod.addObjectFile(b.path("src/dinput8.def"));
    b.installArtifact(dll);

    // 3. Unit tests
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    const unit_tests = b.addTest(.{
        .root_module = test_mod,
    });
    const run_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);
}
