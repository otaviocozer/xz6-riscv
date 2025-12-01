const printf = @import("printf.zig");
const param = @import("param.zig");
const memlayout = @import("memlayout.zig");
const riscv = @import("riscv.zig");
const spinlock = @import("spinlock.zig");
const proc = @import("proc.zig");

extern var tickslock: spinlock.spinlock;
extern var ticks: c_uint;
//TODO: THIS ONE LATER

var trampoline = @extern([*]u8, .{ .name = "trampoline" }); // trampoline.S
// extern var uservec: [*]u8;
// extern var userret: [*]u8;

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

//
// handle an interrupt, exception, or system call from user space.
// called from trampoline.S
//
extern fn usertrap() void;

//
// return to user space
//
pub extern fn usertrapret() void;

// interrupts and exceptions from kernel code go here via kernelvec,
// on whatever the current kernel stack is.
extern fn kerneltrap() void;

extern fn clockintr() void;

// check if it's an external interrupt or software interrupt,
// and handle it.
// returns 2 if timer interrupt,
// 1 if other device,
// 0 if not recognized.
extern fn devintr() c_int;
