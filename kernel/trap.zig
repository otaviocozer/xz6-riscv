const spinlock = @import("spinlock.zig");
const riscv = @import("riscv.zig");

extern var tickslock: spinlock.spinlock;

// in kernelvec.S, calls kerneltrap().
extern const kernelvec: u64;

pub fn trapinit() void {
    spinlock.initlock(&tickslock, "time");
}

// set up to take exceptions and traps while in the kernel.
pub fn trapinithart() void {
    riscv.w_stvec(kernelvec);
}
