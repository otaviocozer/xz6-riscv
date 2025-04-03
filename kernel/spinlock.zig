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
