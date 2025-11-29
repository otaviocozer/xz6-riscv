// Physical memory allocator, for user processes,
// kernel stacks, page-table pages,
// and pipe buffers. Allocates whole 4096-byte pages.

const std = @import("std");
const spinlock = @import("spinlock.zig");
const memlayout = @import("memlayout.zig");
const riscv = @import("riscv.zig");
const printf = @import("printf.zig");

// first address after kernel. defined by kernel.ld.
var end = @extern([*]u8, .{ .name = "end" });

const run = struct {
    next: ?*run,
};

var kmem: extern struct {
    lock: spinlock.spinlock,
    freelist: ?*run,
} = undefined;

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
pub export fn kfree(pa: *anyopaque) void {
    var r: *run = undefined;

    if ((@intFromPtr(pa) % riscv.PGSIZE) != 0 or
        @intFromPtr(pa) < @intFromPtr(end) or
        @intFromPtr(pa) >= memlayout.PHYSTOP)
    {
        printf.panic("kfree");
    }

    // Fill with junk to catch dangling refs.
    const slice: [*]u8 = @alignCast(@ptrCast(pa));
    @memset(slice[0..riscv.PGSIZE], 1);

    r = @alignCast(@ptrCast(pa));

    spinlock.acquire(&kmem.lock);
    r.next = kmem.freelist;
    kmem.freelist = r;
    spinlock.release(&kmem.lock);
}

// Allocate one 4096-byte page of physical memory.
// Returns a pointer that the kernel can use.
// Returns 0 if the memory cannot be allocated.
pub export fn kalloc() ?*anyopaque {
    var r: ?*run = undefined;

    spinlock.acquire(&kmem.lock);
    r = kmem.freelist;
    if (r != null) {
        kmem.freelist = r.?.next;
    }
    spinlock.release(&kmem.lock);

    if (r != null) {
        const slice: [*]u8 = @alignCast(@ptrCast(r));
        @memset(slice[0..riscv.PGSIZE], 5); // fill with junk
    }
    return @ptrCast(r);
}
