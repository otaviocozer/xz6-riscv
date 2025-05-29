//
// driver for qemu's virtio disk device.
// uses qemu's mmio interface to virtio.
//
// qemu ... -drive file=fs.img,if=none,format=raw,id=x0 -device virtio-blk-device,drive=x0,bus=virtio-mmio-bus.0
//

const riscv = @import("riscv.zig");
const defs = @import("defs.zig");
const param = @import("param.zig");
const memlayout = @import("memlayout.zig");
const spinlock = @import("spinlock.zig");
const sleeplock = @import("sleeplock.zig");
const fs = @import("fs.zig");
const virtio = @import("virtio.zig");
const buf = @import("buf.zig");

// the address of virtio mmio register r.
pub inline fn R(r: u32) *volatile u32 {
    return @ptrFromInt(memlayout.VIRTIO0 + r);
}

extern var disk: extern struct {
    // a set (not a ring) of DMA descriptors, with which the
    // driver tells the device where to read and write individual
    // disk operations. there are NUM descriptors.
    // most commands consist of a "chain" (a linked list) of a couple of
    // these descriptors.
    desc: ?*virtio.virtq_desc,

    // a ring in which the driver writes descriptor numbers
    // that the driver would like the device to process.  it only
    // includes the head descriptor of each chain. the ring has
    // NUM elements.
    avail: ?*virtio.virtq_avail,

    // a ring in which the device writes descriptor numbers that
    // the device has finished processing (just the head of each chain).
    // there are NUM used ring entries.
    used: ?*virtio.virtq_used,

    // our own book-keeping.
    free: [virtio.NUM]u8, // is a descriptor free?
    used_idx: u16, // we've looked this far in used[2..NUM].

    // track info about in-flight operations,
    // for use when completion interrupt arrives.
    // indexed by first descriptor index of chain.
    info: [virtio.NUM]extern struct {
        b: ?*buf.buf,
        status: u8,
    },

    // disk command headers.
    // one-for-one with descriptors, for convenience.
    ops: [param.NUM]virtio.virtio_blk_req,

    vdisk_lock: spinlock.spinlock,
};

pub extern fn virtio_disk_init() void;

// find a free descriptor, mark it non-free, return its index.
extern fn alloc_desc() c_int;

// mark a descriptor as free.
extern fn free_desc(i: c_int) void;

// free a chain of descriptors.
extern fn free_chain(i: c_int) void;

// allocate three descriptors (they need not be contiguous).
// disk transfers always use three descriptors.
extern fn alloc3_desc(idx: *c_int) c_int;

pub extern fn virtio_disk_rw(b: *buf.buf, write: c_int) void;

pub extern fn virtio_disk_intr() void;
