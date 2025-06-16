// Mutual exclusion spin locks.
const defs = @import("defs.zig");
const proc = @import("proc.zig");
const riscv = @import("riscv.zig");
const printf = @import("printf.zig");
const std = @import("std");

// Mutual exclusion lock.
pub const spinlock = extern struct {
    locked: c_uint, // Is the lock held?

    // For debugging:
    name: defs.cstring, // Name of lock.
    cpu: ?*proc.cpu, // The cpu holding the lock.
};

pub fn initlock(lk: *spinlock, name: defs.cstring) void {
    lk.name = name;
    lk.locked = 0;
    lk.cpu = null;
}

// Acquire the lock.
// Loops (spins) until the lock is acquired.
pub fn acquire(lk: *spinlock) void {
    push_off(); // disable interrupts to avoid deadlock.
    if (holding(lk) == 1) {
        printf.panic("acquire");
    }

    while (@atomicRmw(c_uint, &lk.locked, .Xchg, 1, .seq_cst) != 0) {
        // Spin wait - could add a hint for better performance
        std.atomic.spinLoopHint();
    }

    //TODO:: How to resolve in zig?
    // __sync_synchronize();

    // Record info about lock acquisition for holding() and debugging.
    lk.cpu = proc.mycpu();
}

// Release the lock.
pub extern fn release(lk: *spinlock) void;
pub fn release_new(lk: *spinlock) void {
    if (holding(lk) == 0) {
        printf.panic("release");
    }

    lk.cpu = null;

    //TODO: HOW TO RESOLVE IN ZIG
    // Tell the C compiler and the CPU to not move loads or stores
    // past this point, to ensure that all the stores in the critical
    // section are visible to other CPUs before the lock is released,
    // and that loads in the critical section occur strictly before
    // the lock is released.
    // On RISC-V, this emits a fence instruction.
    // __sync_synchronize();

    // Release the lock, equivalent to lk->locked = 0.
    @atomicStore(c_uint, &lk.locked, 0, .seq_cst);

    pop_off();
}

// Check whether this cpu is holding the lock.
// Interrupts must be off.
pub fn holding(lk: *spinlock) c_int {
    const r = lk.locked != 0 and lk.cpu == proc.mycpu();
    return if (r) 1 else 0;
}

// push_off/pop_off are like intr_off()/intr_on() except that they are matched:
// it takes two pop_off()s to undo two push_off()s.  Also, if interrupts
// are initially off, then push_off, pop_off leaves them off.
pub fn push_off() void {
    const old: c_int = if (riscv.intr_get()) 1 else 0;

    riscv.intr_off();
    if (proc.mycpu().noff == 0) {
        proc.mycpu().intena = old;
    }
    proc.mycpu().noff += 1;
}

pub fn pop_off() void {
    const c = proc.mycpu();
    if (riscv.intr_get()) {
        printf.panic("pop_off - interruptible");
    }
    if (c.noff < 1) {
        printf.panic("pop_off");
    }
    c.noff -= 1;
    if (c.noff == 0 and c.intena != 0) {
        riscv.intr_on();
    }
}
