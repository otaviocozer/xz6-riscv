const defs = @import("defs.zig");
const spinlock = @import("spinlock.zig");
const file = @import("file.zig");

const INPUT_BUF_SIZE = 128;

//
// user write()s to the console go here.
//
extern fn consolewrite(c_int, u64, c_int) c_int;
//
// user read()s from the console go here.
// copy (up to) a whole input line to dst.
// user_dist indicates whether dst is a user
// or kernel address.
//
extern fn consoleread(c_int, u64, c_int) c_int;

//
// send one character to the uart.
// called by printf(), and to echo input characters,
// but not from write().
//
pub extern fn consputc(c: c_int) void;
extern var cons: extern struct {
    lock: spinlock.spinlock,

    // input
    buf: [INPUT_BUF_SIZE:0]u8,
    r: defs.uint, // Read index
    w: defs.uint, // Write index
    e: defs.uint, // Edit index
};

pub fn consoleinit() void {
    spinlock.initlock(&cons.lock, "cons");

    defs.uartinit();

    // connect read and write system calls
    // to consoleread and consolewrite.
    file.devsw[file.CONSOLE].read = consoleread;
    file.devsw[file.CONSOLE].write = consolewrite;
}
