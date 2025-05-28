// Mutual exclusion spin locks.
const defs = @import("defs.zig");
const proc = @import("proc.zig");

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
pub extern fn acquire(lk: *spinlock) void;

// Release the lock.
pub extern fn release(lk: *spinlock) void;

// Check whether this cpu is holding the lock.
// Interrupts must be off.
pub extern fn holding(lk: *spinlock) c_int;

// push_off/pop_off are like intr_off()/intr_on() except that they are matched:
// it takes two pop_off()s to undo two push_off()s.  Also, if interrupts
// are initially off, then push_off, pop_off leaves them off.
pub extern fn push_off() void;

pub extern fn pop_off() void;
