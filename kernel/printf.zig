const std = @import("std");
const defs = @import("defs.zig");
const spinlock = @import("spinlock.zig");
const console = @import("console.zig");
// lock to avoid interleaving concurrent printf's.
extern var pr: extern struct {
    lock: spinlock.spinlock,
    locking: c_int,
};

extern fn printint(xx: i64, base: c_int, sign: c_int) void;
extern fn printptr(x: u64) void;

// Print to the console.
pub fn printf(comptime fmt: []const u8, args: anytype) i32 {
    const ArgsType = @TypeOf(args);
    const args_type_info = @typeInfo(ArgsType);

    if (args_type_info != .@"struct") {
        @compileError("Expected tuple or struct argument, found " ++ @typeName(ArgsType));
    }
    const fields_info = args_type_info.@"struct".fields;

    const locking = pr.locking;
    if (locking == 1) {
        spinlock.acquire(&pr.lock);
    }
    defer if (locking == 1) {
        spinlock.release(&pr.lock);
    };

    comptime var arg_index: usize = 0;
    comptime var i: usize = 0;

    inline while (i < fmt.len) {
        const cx = fmt[i];
        if (cx != '%') {
            console.consputc(cx);
            i += 1;
            continue;
        }

        i += 1;
        if (i >= fmt.len) break;

        const c0 = fmt[i];
        var c1: u8 = 0;
        var c2: u8 = 0;

        if (i + 1 < fmt.len) c1 = fmt[i + 1];
        if (i + 2 < fmt.len) c2 = fmt[i + 2];

        switch (c0) {
            'd' => {
                if (arg_index < fields_info.len) {
                    const arg = @field(args, fields_info[arg_index].name);
                    printint(@intCast(arg), 10, 1);
                    arg_index += 1;
                }
            },
            'u' => {
                if (arg_index < fields_info.len) {
                    const arg = @field(args, fields_info[arg_index].name);
                    printint(@intCast(arg), 10, 0);
                    arg_index += 1;
                }
            },
            'x' => {
                if (arg_index < fields_info.len) {
                    const arg = @field(args, fields_info[arg_index].name);
                    printint(@intCast(arg), 16, 0);
                    arg_index += 1;
                }
            },
            'p' => {
                if (arg_index < fields_info.len) {
                    const arg = @field(args, fields_info[arg_index].name);
                    printptr(@intCast(arg));
                    arg_index += 1;
                }
            },
            's' => {
                if (arg_index < fields_info.len) {
                    const arg = @field(args, fields_info[arg_index].name);
                    const s = if (@TypeOf(arg) == [*:0]const u8 or @TypeOf(arg) == [*:0]u8)
                        std.mem.span(arg)
                    else if (@TypeOf(arg) == []const u8 or @TypeOf(arg) == []u8)
                        arg
                    else
                        @compileError("Expected string type");

                    for (s) |char| {
                        console.consputc(char);
                    }
                    arg_index += 1;
                }
            },
            '%' => {
                console.consputc('%');
            },
            'l' => {
                if (c1 == 'd') {
                    if (arg_index < fields_info.len) {
                        const arg = @field(args, fields_info[arg_index].name);
                        printint(@intCast(arg), 10, true);
                        arg_index += 1;
                    }
                    i += 1;
                } else if (c1 == 'u') {
                    if (arg_index < fields_info.len) {
                        const arg = @field(args, fields_info[arg_index].name);
                        printint(@intCast(arg), 10, false);
                        arg_index += 1;
                    }
                    i += 1;
                } else if (c1 == 'x') {
                    if (arg_index < fields_info.len) {
                        const arg = @field(args, fields_info[arg_index].name);
                        printint(@intCast(arg), 16, false);
                        arg_index += 1;
                    }
                    i += 1;
                } else if (c1 == 'l' and c2 == 'd') {
                    if (arg_index < fields_info.len) {
                        const arg = @field(args, fields_info[arg_index].name);
                        printint(@intCast(arg), 10, true);
                        arg_index += 1;
                    }
                    i += 2;
                } else if (c1 == 'l' and c2 == 'u') {
                    if (arg_index < fields_info.len) {
                        const arg = @field(args, fields_info[arg_index].name);
                        printint(@intCast(arg), 10, false);
                        arg_index += 1;
                    }
                    i += 2;
                } else if (c1 == 'l' and c2 == 'x') {
                    if (arg_index < fields_info.len) {
                        const arg = @field(args, fields_info[arg_index].name);
                        printint(@intCast(arg), 16, false);
                        arg_index += 1;
                    }
                    i += 2;
                }
            },
            0 => break,
            else => {
                // Print unknown % sequence to draw attention
                console.consputc('%');
                console.consputc(c0);
            },
        }

        i += 1;
    }

    return 0;
}

pub fn printfinit() void {
    spinlock.initlock(&pr.lock, "pr");
    pr.locking = 1;
}
