const std = @import("std");

// Although this function looks imperative, note that its job is to
// declaratively construct a build graph that will be executed by an external
// runner.
pub fn build(b: *std.Build) void {
    // Standard target options allows the person running `zig build` to choose
    // what target to build for. Here we do not override the defaults, which
    // means any target is allowed, and the default is native. Other options
    // for restricting supported target set are available.
    // const target = b.standardTargetOptions(.{ .default_target = .{ .cpu_arch = .riscv64, .os_tag = .freestanding, .abi = .gnu } });
    const target = b.resolveTargetQuery(.{ .cpu_arch = .riscv64, .os_tag = .freestanding, .abi = .gnu });
    // Standard optimization options allow the person running `zig build` to select
    // between Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = b.standardOptimizeOption(.{});

    const wc = b.addObject(.{ .name = "_zig_ls", .target = target, .optimize = optimize });
    wc.addIncludePath(b.path("."));
    wc.addCSourceFile(.{ .file = b.path("user/ls.c"), .flags = &[_][]const u8{ "-Wall", "-Werror", "-fno-omit-frame-pointer", "-ggdb", "-gdwarf-2", "-mcmodel=medany", "-fno-common", "-nostdlib", "-fno-builtin-strncpy", "-fno-builtin-strncmp", "-fno-builtin-strlen", "-fno-builtin-memset", "-fno-builtin-memmove", "-fno-builtin-memcmp", "-fno-builtin-log", "-fno-builtin-bzero", "-fno-builtin-strchr", "-fno-builtin-exit", "-fno-builtin-malloc", "-fno-builtin-putc", "-fno-builtin-free", "-fno-builtin-memcpy", "-Wno-main", "-fno-builtin-printf", "-fno-builtin-fprintf", "-fno-builtin-vprintf", "-fno-stack-protector", "-fno-pie" } });
    const install_obj = b.addInstallFile(wc.getEmittedBin(), "../user/zig_ls.o");
    b.getInstallStep().dependOn(&install_obj.step);

    // zig cc --target=riscv64-freestanding-gnu \
    //     -Wall -Werror -O -fno-omit-frame-pointer \
    //     -ggdb -gdwarf-2 -MD -mcmodel=medany -fno-common \
    //     -nostdlib -fno-builtin-strncpy -fno-builtin-strncmp \
    //     -fno-builtin-strlen -fno-builtin-memset -fno-builtin-memmove \
    //     -fno-builtin-memcmp -fno-builtin-log -fno-builtin-bzero \
    //     -fno-builtin-strchr -fno-builtin-exit -fno-builtin-malloc \
    //     -fno-builtin-putc -fno-builtin-free -fno-builtin-memcpy \
    //     -Wno-main -fno-builtin-printf -fno-builtin-fprintf \
    //     -fno-builtin-vprintf -I. -fno-stack-protector -fno-pie -no-pie \
    //     -c -o user/zig_wc.o user/wc.c

}
