const spinlock = @import("spinlock.zig");
const memlayout = @import("memlayout.zig");
const riscv = @import("riscv.zig");
const std = @import("std");

var end = @extern([*]u8, .{ .name = "end" }); // first address after kernel.
// defined by kernel.ld.

const run = struct {
    next: *run,
};

extern var kmem: extern struct {
    lock: spinlock.spinlock,
    freelist: *run,
};

// extern fn freerange(pa_start: *anyopaque, pa_end: *anyopaque) void;

pub fn kinit() void {
    spinlock.initlock(&kmem.lock, "kmem");
    freerange(@ptrCast(end), @ptrFromInt(memlayout.PHYSTOP));
}

fn freerange(pa_start: *anyopaque, pa_end: *anyopaque) void {
    var p = (riscv.PGROUNDUP(@intFromPtr(pa_start)));
    while (p + riscv.PGSIZE <= @intFromPtr(pa_end)) : (p += riscv.PGSIZE) {
        kfree(@ptrFromInt(p));
    }
}

// Free the page of physical memory pointed at by pa,
// which normally should have been returned by a
// call to kalloc().  (The exception is when
// initializing the allocator; see kinit above.)
extern fn kfree(pa: *anyopaque) void;
