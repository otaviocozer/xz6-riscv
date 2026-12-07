const spinlock = @import("spinlock.zig");
const proc = @import("proc.zig");

// Long-term locks for processes
pub const sleeplock = extern struct {
    locked: c_uint, // Is the lock held?
    lk: spinlock.spinlock, // spinlock protecting this sleep lock

    // For debugging:
    name: [*:0]const u8, // Name of lock.
    pid: c_int, // Process holding lock
};

pub export fn initsleeplock(lk: *sleeplock, name: [*:0]const u8) void {
    spinlock.initlock(&lk.lk, "sleep lock");
    lk.name = name;
    lk.locked = 0;
    lk.pid = 0;
}

pub export fn acquiresleep(lk: *sleeplock) void {
    spinlock.acquire(&lk.lk);
    while (lk.locked != 0) {
        proc.sleep(lk, &lk.lk);
    }
    lk.locked = 1;
    lk.pid = proc.myproc().?.pid;
    spinlock.release(&lk.lk);
}

pub export fn releasesleep(lk: *sleeplock) void {
    spinlock.acquire(&lk.lk);
    lk.locked = 0;
    lk.pid = 0;
    proc.wakeup(lk);
    spinlock.release(&lk.lk);
}

pub export fn holdingsleep(lk: *sleeplock) bool {
    spinlock.acquire(&lk.lk);
    const r = lk.locked != 0 and (lk.pid == proc.myproc().?.pid);
    spinlock.release(&lk.lk);
    return r;
}
