const std = @import("std");
const spinlock = @import("spinlock.zig");
const console = @import("console.zig");

var panicked: u8 = 0;

// lock to avoid interleaving concurrent printf's.
// var pr: struct {
//     lock: spinlock.spinlock,
//     locking: bool,
// } = undefined;
extern var pr: extern struct {
    lock: spinlock.spinlock,
    locking: bool,
};

const digits = "0123456789abcdef";

// Like C's va_arg: signed values are sign-extended, unsigned values
// zero-extended, and the result is the raw 64-bit pattern.
fn bits(arg: anytype) u64 {
    const T = @TypeOf(arg);
    return switch (@typeInfo(T)) {
        .comptime_int => if (arg < 0) @bitCast(@as(i64, arg)) else @as(u64, arg),
        .int => |info| if (info.signedness == .signed)
            @bitCast(@as(i64, arg)) // widening to i64 sign-extends
        else
            @as(u64, arg),
        else => @compileError("printf: expected integer, got " ++ @typeName(T)),
    };
}

fn printint(xx: u64, base: u64, sign: bool) void {
    var buf: [21]u8 = undefined; // 20 digits for u64 in base 10, plus '-'
    var i: usize = 0;

    const neg = sign and @as(i64, @bitCast(xx)) < 0;
    var x: u64 = if (neg) 0 -% xx else xx; // wrapping negate, safe for minInt(i64)

    while (true) {
        buf[i] = digits[x % base];
        i += 1;
        x /= base;

        if (x == 0) break;
    }

    if (neg) {
        buf[i] = '-';
        i += 1;
    }

    while (i > 0) {
        i -= 1;
        console.consputc(buf[i]);
    }
}
fn printptr(x: u64) void {
    console.consputc('0');
    console.consputc('x');
    var xi = x;
    for (0..(@sizeOf(u64) * 2)) |_| {
        console.consputc(digits[xi >> (@sizeOf(u64) * 8 - 4)]);
        xi <<= 4;
    }
}

// Print to the console.
pub fn printf(comptime fmt: []const u8, args: anytype) i32 {
    const ArgsType = @TypeOf(args);
    const args_type_info = @typeInfo(ArgsType);

    if (args_type_info != .@"struct") {
        @compileError("Expected tuple or struct argument, found " ++ @typeName(ArgsType));
    }
    const fields_info = args_type_info.@"struct".fields;

    const locking = pr.locking;
    if (locking) {
        spinlock.acquire(&pr.lock);
    }
    defer if (locking) {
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
        const c1: u8 = if (i + 1 < fmt.len) fmt[i + 1] else 0;
        const c2: u8 = if (i + 2 < fmt.len) fmt[i + 2] else 0;

        switch (c0) {
            'd' => {
                if (arg_index < fields_info.len) {
                    const arg = @field(args, fields_info[arg_index].name);
                    const t = @TypeOf(arg);
                    _ = t;
                    printint(bits(arg), 10, true);
                    arg_index += 1;
                }
            },
            'u' => {
                if (arg_index < fields_info.len) {
                    const arg = @field(args, fields_info[arg_index].name);
                    printint(bits(arg), 10, false);
                    arg_index += 1;
                }
            },
            'x' => {
                if (arg_index < fields_info.len) {
                    const arg = @field(args, fields_info[arg_index].name);
                    printint(bits(arg), 16, false);
                    arg_index += 1;
                }
            },
            'p' => {
                if (arg_index < fields_info.len) {
                    const arg = @field(args, fields_info[arg_index].name);
                    printptr(@intFromPtr(arg));
                    arg_index += 1;
                }
            },
            's' => {
                if (arg_index < fields_info.len) {
                    const arg = @field(args, fields_info[arg_index].name);
                    const ti = @typeInfo(@TypeOf(arg));
                    const s = if (@TypeOf(arg) == [*:0]const u8 or @TypeOf(arg) == [*:0]u8)
                        std.mem.span(arg)
                    else if (ti == .array and ti.array.sentinel() == 0)
                        arg
                    else if (ti == .pointer)
                        arg[0..arg.len]
                    else if (@TypeOf(arg) == []const u8 or @TypeOf(arg) == []u8)
                        arg
                    else
                        @compileError("Expected string type " ++ fields_info[arg_index].name);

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
                        printint(bits(arg), 10, true);
                        arg_index += 1;
                    }
                    i += 1;
                } else if (c1 == 'u') {
                    if (arg_index < fields_info.len) {
                        const arg = @field(args, fields_info[arg_index].name);
                        printint(bits(arg), 10, false);
                        arg_index += 1;
                    }
                    i += 1;
                } else if (c1 == 'x') {
                    if (arg_index < fields_info.len) {
                        const arg = @field(args, fields_info[arg_index].name);
                        printint(bits(arg), 16, false);
                        arg_index += 1;
                    }
                    i += 1;
                } else if (c1 == 'l' and c2 == 'd') {
                    if (arg_index < fields_info.len) {
                        const arg = @field(args, fields_info[arg_index].name);
                        printint(bits(arg), 10, true);
                        arg_index += 1;
                    }
                    i += 2;
                } else if (c1 == 'l' and c2 == 'u') {
                    if (arg_index < fields_info.len) {
                        const arg = @field(args, fields_info[arg_index].name);
                        printint(bits(arg), 10, false);
                        arg_index += 1;
                    }
                    i += 2;
                } else if (c1 == 'l' and c2 == 'x') {
                    if (arg_index < fields_info.len) {
                        const arg = @field(args, fields_info[arg_index].name);
                        printint(bits(arg), 16, false);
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

pub fn panic(s: [*:0]const u8) noreturn {
    pr.locking = true;
    _ = printf("panic: ", .{});
    _ = printf("%s\n", .{s});
    @atomicStore(u8, &panicked, 1, .seq_cst); // freeze uart output from other CPUs
    while (true) {}
}

pub fn printfinit() void {
    spinlock.initlock(&pr.lock, "pr");
    pr.locking = true;
}
