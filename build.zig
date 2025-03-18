const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.resolveTargetQuery(.{ .cpu_arch = .riscv64, .os_tag = .freestanding, .abi = .gnu });
    // Standard optimization options allow the person running `zig build` to select
    // between Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = b.standardOptimizeOption(.{});

    const user_flags = &[_][]const u8{
        "-Wall",               "-Werror",              "-O",                   "-fno-omit-frame-pointer",
        "-ggdb",               "-gdwarf-2",            "-mcmodel=medany",      "-fno-common",
        "-nostdlib",           "-fno-builtin-strncpy", "-fno-builtin-strncmp", "-fno-builtin-strlen",
        "-fno-builtin-memset", "-fno-builtin-memmove", "-fno-builtin-memcmp",  "-fno-builtin-log",
        "-fno-builtin-bzero",  "-fno-builtin-strchr",  "-fno-builtin-exit",    "-fno-builtin-malloc",
        "-fno-builtin-putc",   "-fno-builtin-free",    "-fno-builtin-memcpy",  "-Wno-main",
        "-fno-builtin-printf", "-fno-builtin-fprintf", "-fno-builtin-vprintf", "-fno-stack-protector",
        "-fno-pie",
    };

    const user_programs = comptime [_][]const u8{
        "cat",
        "echo",
        "forktest",
        "grep",
        "init",
        "kill",
        "ln",
        "ls",
        "mkdir",
        "rm",
        "sh",
        "stressfs",
        "usertests",
        "grind",
        "wc",
        "zombie",
    };

    inline for (user_programs) |user_program| {
        const obj_name = std.fmt.comptimePrint(
            "_{s}",
            .{user_program},
        );
        const path = std.fmt.comptimePrint(
            "user/{s}.c",
            .{user_program},
        );
        const install_path = std.fmt.comptimePrint(
            "../user/{s}.o",
            .{user_program},
        );
        const user_obj = b.addObject(.{
            .name = obj_name,
            .target = target,
            .optimize = optimize,
        });
        user_obj.addIncludePath(b.path("."));
        user_obj.addCSourceFile(.{
            .file = b.path(path),
            .flags = user_flags,
        });
        const install_obj = b.addInstallFile(
            user_obj.getEmittedBin(),
            install_path,
        );
        // const install_exe = b.addInstallFile(
        //     user_obj.getEmittedBin(),
        //     install_path,
        // );
        b.getInstallStep().dependOn(&install_obj.step);
    }
}
