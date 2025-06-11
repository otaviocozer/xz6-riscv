const spinlock = @import("spinlock.zig");
const riscv = @import("riscv.zig");
const printf = @import("printf.zig");

extern var tickslock: spinlock.spinlock;

// in kernelvec.S, calls kerneltrap().
extern fn kernelvec() void;

pub fn trapinit() void {
    spinlock.initlock(&tickslock, "time");
}

// set up to take exceptions and traps while in the kernel.
pub fn trapinithart() void {
    const kernelvec_addr: u64 = @intFromPtr(&kernelvec);
    riscv.w_stvec(kernelvec_addr);
}
