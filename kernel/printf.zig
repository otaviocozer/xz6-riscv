const spinlock = @import("spinlock.zig");
// lock to avoid interleaving concurrent printf's.
extern var pr: extern struct {
    lock: spinlock.spinlock,
    locking: c_int,
};

pub fn printfinit() void {
    spinlock.initlock(&pr.lock, "pr");
    pr.locking = 1;
}
