//
// Console input and output, to the uart.
// Reads are line at a time.
// Implements special input characters:
//   newline -- end of line
//   control-h -- backspace
//   control-u -- kill line
//   control-d -- end of file
//   control-p -- print process list
//

const defs = @import("defs.zig");
const spinlock = @import("spinlock.zig");
const file = @import("file.zig");
const uart = @import("uart.zig");
const proc = @import("proc.zig");
const sleeplock = @import("sleeplock.zig");

const BACKSPACE = 0x100;
inline fn C(x: c_int) c_int { // Control-x
    return x - '@';
}

//
// send one character to the uart.
// called by printf(), and to echo input characters,
// but not from write().
//
pub export fn consputc(c: c_int) void {
    {
        if (c == BACKSPACE) {
            // if the user typed backspace, overwrite with a space.
            uart.uartputc_sync('\x08');
            uart.uartputc_sync(' ');
            uart.uartputc_sync('\x08');
        } else {
            uart.uartputc_sync(c);
        }
    }
}

const INPUT_BUF_SIZE = 128;
pub var cons: extern struct {
    lock: spinlock.spinlock,

    // input
    buf: [INPUT_BUF_SIZE:0]c_int,
    r: defs.uint, // Read index
    w: defs.uint, // Write index
    e: defs.uint, // Edit index
} = undefined;

//
// user write()s to the console go here.
//
pub export fn consolewrite(user_src: c_int, src: u64, n: c_int) c_int {
    var i: c_int = 0;

    while (i < n) : (i += 1) {
        var c: c_int = 0;
        const i_u64: u64 = @intCast(i);
        if (proc.either_copyin(@alignCast(@ptrCast(&c)), user_src, src + i_u64, 1) == -1) {
            return i;
        }
        uart.uartputc(c);
    }
    return n;
}

//
// user read()s from the console go here.
// copy (up to) a whole input line to dst.
// user_dist indicates whether dst is a user
// or kernel address.
//
pub export fn consoleread(user_dst: c_int, dst_param: u64, n_param: c_int) c_int {
    var target: c_uint = 0;
    var c: c_int = 0;
    var cbuf: u8 = 0;
    var dst = dst_param;
    var n = n_param;

    target = @intCast(n);
    spinlock.acquire(&cons.lock);

    while (n > 0) {
        // wait until interrupt handler has put some
        // input into cons.buffer.
        while (cons.r == cons.w) {
            if (proc.killed(proc.myproc().?) != 0) {
                spinlock.release(&cons.lock);
                return -1;
            }
            proc.sleep(@alignCast(@ptrCast(&cons.r)), &cons.lock);
        }

        c = cons.buf[cons.r % INPUT_BUF_SIZE];
        cons.r += 1;

        if (c == C('D')) { // end-of-file
            if (n < target) {
                // Save ^D for next time, to make sure
                // caller gets a 0-byte result.
                cons.r -= 1;
            }
            break;
        }

        // copy the input byte to the user-space buffer.
        cbuf = @intCast(c);
        if (proc.either_copyout(user_dst, dst, @alignCast(@ptrCast(&cbuf)), 1) == -1)
            break;

        dst += 1;
        n -= 1;

        if (c == '\n') {
            // a whole line has arrived, return to
            // the user-level read().
            break;
        }
    }

    spinlock.release(&cons.lock);

    const target_cint: c_int = @intCast(target);
    return target_cint - n;
}

//
// the console input interrupt handler.
// uartintr() calls this for input character.
// do erase/kill processing, append to cons.buf,
// wake up consoleread() if a whole line has arrived.
//
pub export fn consoleintr(c_param: c_int) void {
    var c = c_param;
    spinlock.acquire(&cons.lock);

    switch (c) {
        C('P') => {
            // Print process list.
            proc.procdump();
        },
        C('U') => {
            // Kill line.
            while (cons.e != cons.w and
                cons.buf[(cons.e - 1) % INPUT_BUF_SIZE] != '\n')
            {
                cons.e -= 1;
                consputc(BACKSPACE);
            }
        },
        C('H'), '\x7f' => {
            // Backspace / Delete key
            if (cons.e != cons.w) {
                cons.e -= 1;
                consputc(BACKSPACE);
            }
        },
        else => {
            if (c != 0 and cons.e - cons.r < INPUT_BUF_SIZE) {
                c = if (c == '\r') '\n' else c;

                // echo back to the user.
                consputc(c);

                // store for consumption by consoleread().
                cons.buf[cons.e % INPUT_BUF_SIZE] = c;
                cons.e += 1;

                if (c == '\n' or c == C('D') or cons.e - cons.r == INPUT_BUF_SIZE) {
                    // wake up consoleread() if a whole line (or end-of-file)
                    // has arrived.
                    cons.w = cons.e;
                    proc.wakeup(@alignCast(@ptrCast(&cons.r)));
                }
            }
        },
    }
    spinlock.release(&cons.lock);
}

pub fn consoleinit() void {
    spinlock.initlock(&cons.lock, "cons");

    uart.uartinit();

    // connect read and write system calls
    // to consoleread and consolewrite.
    file.devsw[file.CONSOLE].read = consoleread;
    file.devsw[file.CONSOLE].write = consolewrite;
}
