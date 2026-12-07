const std = @import("std");
const Compile = std.Build.Step.Compile;

pub fn build(b: *std.Build) void {
    const target = b.resolveTargetQuery(.{ .cpu_arch = .riscv64, .os_tag = .freestanding, .abi = null });
    // const target = b.resolveTargetQuery(.{ .cpu_arch = .riscv64, .os_tag = .freestanding, .abi = .gnu });
    // Standard optimization options allow the person running `zig build` to select
    // between Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = .ReleaseSmall;
    const kernel_optimize = .Debug;
    // const kernel_optimize = .ReleaseSafe;

    const user_flags = &[_][]const u8{
        "-Wall",               "-Werror",                 "-O",                   "-fno-omit-frame-pointer",
        "-ggdb",               "-gdwarf-2",               "-mcmodel=medany",      "-fno-common",
        "-nostdlib",           "-fno-builtin-strncpy",    "-fno-builtin-strncmp", "-fno-builtin-strlen",
        "-fno-builtin-memset", "-fno-builtin-memmove",    "-fno-builtin-memcmp",  "-fno-builtin-log",
        "-fno-builtin-bzero",  "-fno-builtin-strchr",     "-fno-builtin-exit",    "-fno-builtin-malloc",
        "-fno-builtin-putc",   "-fno-builtin-free",       "-fno-builtin-memcpy",  "-Wno-main",
        "-fno-builtin-printf", "-fno-builtin-fprintf",    "-fno-builtin-vprintf", "-fno-stack-protector",
        "-fno-pie",            "-fno-sanitize=undefined",
    };

    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var kernel_objs = std.ArrayList(*Compile).init(allocator);
    defer kernel_objs.deinit(); // Ensure memory is freed when we're done

    const asm_filenames = comptime [_][]const u8{
        "entry",
        "trampoline",
        "kernelvec",
        "swtch",
    };

    inline for (asm_filenames) |asm_filename| {
        const obj_name = std.fmt.comptimePrint(
            "{s}",
            .{asm_filename},
        );
        const path = std.fmt.comptimePrint(
            "kernel/{s}.S",
            .{asm_filename},
        );
        const install_path = std.fmt.comptimePrint(
            "../kernel/{s}.o",
            .{asm_filename},
        );
        const kernel_obj = b.addObject(.{
            .name = obj_name,
            .target = target,
            .optimize = kernel_optimize,
        });
        kernel_obj.bundle_compiler_rt = false;
        kernel_obj.bundle_ubsan_rt = false;
        kernel_obj.addIncludePath(b.path("."));
        kernel_obj.addCSourceFile(.{
            .file = b.path(path),
            .flags = user_flags,
        });
        const install_obj = b.addInstallFile(
            kernel_obj.getEmittedBin(),
            install_path,
        );
        kernel_objs.append(kernel_obj) catch |err| {
            std.debug.print("An error has occurred: {}\n", .{err});
            std.process.exit(1);
        };
        b.getInstallStep().dependOn(&install_obj.step);
    }

    const start_zig = b.addObject(.{
        .name = "start",
        .target = target,
        .optimize = kernel_optimize,
        .root_source_file = b.path("kernel/start.zig"),
        .code_model = .medium,
    });
    const install_start_zig = b.addInstallArtifact(start_zig, .{
        .dest_dir = .{ .override = .{ .custom = "../kernel" } },
    });
    b.getInstallStep().dependOn(&install_start_zig.step);

    const main_zig = b.addObject(.{
        .name = "main",
        .target = target,
        .optimize = kernel_optimize,
        .root_source_file = b.path("kernel/main.zig"),
        .code_model = .medium,
    });
    const install_main_zig = b.addInstallArtifact(main_zig, .{
        .dest_dir = .{ .override = .{ .custom = "../kernel" } },
    });
    b.getInstallStep().dependOn(&install_main_zig.step);

    const exec_zig = b.addObject(.{
        .name = "exec",
        .target = target,
        .optimize = kernel_optimize,
        .root_source_file = b.path("kernel/exec.zig"),
        .code_model = .medium,
    });
    const install_exec_zig = b.addInstallArtifact(exec_zig, .{
        .dest_dir = .{ .override = .{ .custom = "../kernel" } },
    });
    b.getInstallStep().dependOn(&install_exec_zig.step);

    const kernel_filenames = comptime [_][]const u8{
        "spinlock", //TODO: remove .h and .c later
        "vm",
        // "trap",
        "syscall",
        "sysproc",
        "fs",
        "log",
        "sleeplock",
        "file",
        "pipe",
        // "exec",
        "sysfile",
        "plic",
        "virtio_disk",
        "printf",
    };

    inline for (kernel_filenames) |kernel_filename| {
        const obj_name = std.fmt.comptimePrint(
            "{s}",
            .{kernel_filename},
        );
        const path = std.fmt.comptimePrint(
            "kernel/{s}.c",
            .{kernel_filename},
        );
        const install_path = std.fmt.comptimePrint(
            "../kernel/{s}.o",
            .{kernel_filename},
        );
        const kernel_obj = b.addObject(.{
            .name = obj_name,
            .target = target,
            .optimize = kernel_optimize,
        });
        kernel_obj.bundle_compiler_rt = false;
        kernel_obj.bundle_ubsan_rt = false;
        kernel_obj.addIncludePath(b.path("."));
        kernel_obj.addCSourceFile(.{
            .file = b.path(path),
            .flags = user_flags,
        });
        const install_obj = b.addInstallFile(
            kernel_obj.getEmittedBin(),
            install_path,
        );
        kernel_objs.append(kernel_obj) catch |err| {
            std.debug.print("An error has occurred: {}\n", .{err});
            std.process.exit(1);
        };
        b.getInstallStep().dependOn(&install_obj.step);
    }

    const kernel_obj = b.addExecutable(.{
        .name = "kernel",
        .target = target,
        .optimize = kernel_optimize,
    });
    kernel_obj.bundle_compiler_rt = false;
    kernel_obj.bundle_ubsan_rt = false;
    kernel_obj.addIncludePath(b.path("."));
    const install_kernel = b.addInstallArtifact(kernel_obj, .{
        .dest_dir = .{ .override = .{ .custom = "../kernel" } },
    });
    kernel_obj.setLinkerScript(b.path("kernel/kernel.ld"));
    kernel_obj.entry = .disabled;
    kernel_obj.link_z_max_page_size = 4096;
    kernel_obj.pie = false;

    for (kernel_objs.items) |object| {
        kernel_obj.addObject(object);
    }
    kernel_obj.addObject(start_zig);
    kernel_obj.addObject(main_zig);
    // kernel_obj.addObject(exec_zig);
    b.getInstallStep().dependOn(&install_kernel.step);

    const ULIB = b.addModule("ULIB", .{});

    const perl_script_step = b.addSystemCommand(&[_][]const u8{
        "sh",                                          "-c",
        b.fmt("perl user/usys.pl > user/usys.S", .{}),
    });

    const script_step = b.step("script", "Run the Perl script");
    script_step.dependOn(&perl_script_step.step);

    const usys_obj = b.addObject(.{
        .name = "usys",
        .target = target,
        .optimize = optimize,
    });
    usys_obj.addIncludePath(b.path("."));

    usys_obj.addCSourceFile(.{
        .file = b.path("user/usys.S"),
        .flags = user_flags,
    });

    const usys_install_obj = b.addInstallFile(
        usys_obj.getEmittedBin(),
        "../user/usys.o",
    );
    usys_install_obj.step.dependOn(&perl_script_step.step);
    ULIB.addObject(usys_obj);
    b.getInstallStep().dependOn(&usys_install_obj.step);

    const user_libs = comptime [_][]const u8{
        "ulib", "printf", "umalloc",
    };

    inline for (user_libs) |user_lib| {
        const obj_name = std.fmt.comptimePrint(
            "{s}",
            .{user_lib},
        );
        const path = std.fmt.comptimePrint(
            "user/{s}.c",
            .{user_lib},
        );
        const install_path = std.fmt.comptimePrint(
            "../user/{s}.o",
            .{user_lib},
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
        install_obj.step.dependOn(&perl_script_step.step);
        b.getInstallStep().dependOn(&install_obj.step);
        ULIB.addObject(user_obj);
    }

    const forktest_obj = b.addExecutable(.{
        .name = "_forktest",
        .target = target,
        .optimize = optimize,
    });
    forktest_obj.addIncludePath(b.path("."));
    forktest_obj.addCSourceFile(.{
        .file = b.path("user/forktest.c"),
        .flags = user_flags,
    });
    const install_forktest = b.addInstallArtifact(forktest_obj, .{
        .dest_dir = .{ .override = .{ .custom = "../user" } },
    });

    forktest_obj.setLinkerScript(b.path("user/forktest.ld"));
    forktest_obj.link_z_max_page_size = 4096;
    forktest_obj.pie = false;
    forktest_obj.entry = .{ .symbol_name = "main" };

    const objects = ULIB.link_objects.items;
    forktest_obj.addObject(objects[0].other_step);
    forktest_obj.addObject(objects[1].other_step);
    b.getInstallStep().dependOn(&install_forktest.step);

    const user_programs = comptime [_][]const u8{
        "cat",
        "echo",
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

        const user_obj = b.addExecutable(.{
            .name = obj_name,
            .target = target,
            .optimize = optimize,
        });
        user_obj.addIncludePath(b.path("."));
        user_obj.addCSourceFile(.{
            .file = b.path(path),
            .flags = user_flags,
        });
        const instal_artifact = b.addInstallArtifact(user_obj, .{
            .dest_dir = .{ .override = .{ .custom = "../user" } },
        });
        user_obj.setLinkerScript(b.path("user/user.ld"));
        user_obj.link_z_max_page_size = 4096;
        user_obj.pie = false;
        user_obj.entry = .{ .symbol_name = "start" };

        for (ULIB.link_objects.items) |object| {
            user_obj.addObject(object.other_step);
        }
        b.getInstallStep().dependOn(&instal_artifact.step);
    }

    const mkfs = b.addExecutable(.{
        .name = "mkfs",
        .target = b.graph.host,
        .optimize = .Debug,
    });

    mkfs.addCSourceFile(.{
        .file = b.path("mkfs/mkfs.c"),
        .flags = &[_][]const u8{ "-Wall", "-Werror" },
    });
    mkfs.addIncludePath(b.path("."));
    mkfs.linkLibC();
    mkfs.pie = true;
    const install_mkfs = b.addInstallArtifact(mkfs, .{
        .dest_dir = .{ .override = .{ .custom = "../mkfs" } },
    });
    b.getInstallStep().dependOn(&install_mkfs.step);

    const fs_img_path = "fs.img";
    const fs_img_exists = blk: {
        std.fs.cwd().access(fs_img_path, .{}) catch break :blk false;
        break :blk true;
    };

    if (!fs_img_exists) {
        const mkfs_step = b.addSystemCommand(&[_][]const u8{
            "mkfs/mkfs",       "fs.img",      "README.md",
            "user/_cat",       "user/_echo",  "user/_forktest",
            "user/_grep",      "user/_init",  "user/_kill",
            "user/_ln",        "user/_ls",    "user/_mkdir",
            "user/_rm",        "user/_sh",    "user/_stressfs",
            "user/_usertests", "user/_grind", "user/_wc",
            "user/_zombie",
        });

        for (b.getInstallStep().dependencies.items) |dependencie| {
            mkfs_step.step.dependOn(dependencie);
        }
        b.getInstallStep().dependOn(&mkfs_step.step);
    }

    const qemu_step = b.addSystemCommand(&[_][]const u8{
        "qemu-system-riscv64",
        "-machine",
        "virt",
        "-bios",
        "none",
        "-kernel",
        "kernel/kernel",
        "-m",
        "128M",
        "-smp",
        "3",
        "-nographic",
        "-global",
        "virtio-mmio.force-legacy=false",
        "-drive",
        "file=fs.img,if=none,format=raw,id=x0",
        "-device",
        "virtio-blk-device,drive=x0,bus=virtio-mmio-bus.0",
    });

    qemu_step.step.dependOn(b.getInstallStep());
    b.step("qemu", "run qemu").dependOn(&qemu_step.step);

    const msg = b.addSystemCommand(&[_][]const u8{
        "echo",
        "Now run 'gdb' in another window.",
    });

    const qemu_gdb = b.addSystemCommand(&[_][]const u8{
        "qemu-system-riscv64", "-machine",
        "virt",                "-bios",
        "none",                "-kernel",
        "kernel/kernel",       "-m",
        "128M",                "-smp",
        // "3",                   "-nographic",
        "1",                   "-nographic",
        "-global",             "virtio-mmio.force-legacy=false",
        "-drive",              "file=fs.img,if=none,format=raw,id=x0",
        "-device",             "virtio-blk-device,drive=x0,bus=virtio-mmio-bus.0",
        "-S",                  "-gdb",
        "tcp::26000",
    });
    qemu_gdb.step.dependOn(b.getInstallStep());
    qemu_gdb.step.dependOn(&msg.step);

    b.step("qemu-gdb", "Run QEMU waiting for GDB").dependOn(&qemu_gdb.step);

    const clean_cmd = b.addSystemCommand(&[_][]const u8{
        "sh", "-c",
        \\rm -rf *.tex *.dvi *.idx *.aux *.log *.ind *.ilg \
        \\*/*.o */*.d */*.asm */*.sym \
        \\user/initcode user/initcode.out kernel/kernel fs.img mkfs/mkfs \
        \\user/usys.S \
        \\user/_cat user/_echo user/_forktest user/_grep user/_init user/_kill \
        \\user/_ln user/_ls user/_mkdir user/_rm user/_sh user/_stressfs \
        \\user/_usertests user/_grind user/_wc user/_zombie \
        \\.zig-cache
    });

    b.step("clean", "delete created files").dependOn(&clean_cmd.step);
}
