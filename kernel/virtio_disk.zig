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
const printf = @import("printf.zig");
const kalloc = @import("kalloc.zig");

// the address of virtio mmio register r.
pub inline fn R(r: u32) *volatile u32 {
    return @ptrFromInt(memlayout.VIRTIO0 + r);
}

pub inline fn R64(r: u32) *volatile u64 {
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
    ops: [virtio.NUM]virtio.virtio_blk_req,

    vdisk_lock: spinlock.spinlock,
};

pub fn virtio_disk_init() void {
    var status: u32 = 0;

    spinlock.initlock(&disk.vdisk_lock, "virtio_disk");

    if (R(virtio.VIRTIO_MMIO_MAGIC_VALUE).* != 0x74726976 or
        R(virtio.VIRTIO_MMIO_VERSION).* != 2 or
        R(virtio.VIRTIO_MMIO_DEVICE_ID).* != 2 or
        R(virtio.VIRTIO_MMIO_VENDOR_ID).* != 0x554d4551)
    {
        printf.panic("could not find virtio disk");
    }

    // reset device
    R(virtio.VIRTIO_MMIO_STATUS).* = status;

    // set ACKNOWLEDGE status bit
    status |= virtio.VIRTIO_CONFIG_S_ACKNOWLEDGE;
    R(virtio.VIRTIO_MMIO_STATUS).* = status;

    // set DRIVER status bit
    status |= virtio.VIRTIO_CONFIG_S_DRIVER;
    R(virtio.VIRTIO_MMIO_STATUS).* = status;

    //TODO: MAYBE SWITCH BACK FEATURES TO U64
    // negotiate features
    var features: u32 = R(virtio.VIRTIO_MMIO_DEVICE_FEATURES).*;
    const one: u32 = 1;
    features &= ~(one << virtio.VIRTIO_BLK_F_RO);
    features &= ~(one << virtio.VIRTIO_BLK_F_SCSI);
    features &= ~(one << virtio.VIRTIO_BLK_F_CONFIG_WCE);
    features &= ~(one << virtio.VIRTIO_BLK_F_MQ);
    features &= ~(one << virtio.VIRTIO_F_ANY_LAYOUT);
    features &= ~(one << virtio.VIRTIO_RING_F_EVENT_IDX);
    features &= ~(one << virtio.VIRTIO_RING_F_INDIRECT_DESC);
    R(virtio.VIRTIO_MMIO_DRIVER_FEATURES).* = features;

    // tell device that feature negotiation is complete.
    status |= virtio.VIRTIO_CONFIG_S_FEATURES_OK;
    R(virtio.VIRTIO_MMIO_STATUS).* = status;

    // re-read status to ensure FEATURES_OK is set.
    status = R(virtio.VIRTIO_MMIO_STATUS).*;
    if ((status & virtio.VIRTIO_CONFIG_S_FEATURES_OK) != 0) {
        printf.panic("virtio disk FEATURES_OK unset");
    }

    // initialize queue 0.
    R(virtio.VIRTIO_MMIO_QUEUE_SEL).* = 0;

    // ensure queue 0 is not in use.
    if (R(virtio.VIRTIO_MMIO_QUEUE_READY).* != 0) {
        printf.panic("virtio disk should not be ready");
    }

    //TODO: MAYBE SWITCH BACK MAX TO U64
    // check maximum queue size.
    const max = R(virtio.VIRTIO_MMIO_QUEUE_NUM_MAX).*;
    if (max == 0) {
        printf.panic("virtio disk has no queue 0");
    }
    if (max < virtio.NUM) {
        printf.panic("virtio disk max queue too short");
    }

    // allocate and zero queue memory.
    const desc_ptr = kalloc.kalloc() orelse {
        printf.panic("virtio disk kalloc desc");
        return;
    };
    const avail_ptr = kalloc.kalloc() orelse {
        printf.panic("virtio disk kalloc avail");
        return;
    };
    const used_ptr = kalloc.kalloc() orelse {
        printf.panic("virtio disk kalloc used");
        return;
    };

    // Cast to appropriate types
    disk.desc = @ptrCast(@alignCast(desc_ptr));
    disk.avail = @ptrCast(@alignCast(avail_ptr));
    disk.used = @ptrCast(@alignCast(used_ptr));

    // Zero the memory
    const desc_bytes: [*]u8 = @ptrCast(disk.desc.?);
    const avail_bytes: [*]u8 = @ptrCast(disk.avail.?);
    const used_bytes: [*]u8 = @ptrCast(disk.used.?);

    @memset(desc_bytes[0..riscv.PGSIZE], 0);
    @memset(avail_bytes[0..riscv.PGSIZE], 0);
    @memset(used_bytes[0..riscv.PGSIZE], 0);

    // set queue size.
    R(virtio.VIRTIO_MMIO_QUEUE_NUM).* = virtio.NUM;

    // write physical addresses.
    var addr: u32 = 0;
    const _32: u32 = 0;
    R(virtio.VIRTIO_MMIO_QUEUE_DESC_LOW).* = @intCast(@intFromPtr(disk.desc));
    addr = @intCast(@intFromPtr(disk.desc));
    R(virtio.VIRTIO_MMIO_QUEUE_DESC_HIGH).* = (addr >> _32);

    R(virtio.VIRTIO_MMIO_DRIVER_DESC_LOW).* = @intCast(@intFromPtr(disk.avail));
    addr = @intCast(@intFromPtr(disk.avail));
    R(virtio.VIRTIO_MMIO_DRIVER_DESC_HIGH).* = (addr >> _32);

    R(virtio.VIRTIO_MMIO_DEVICE_DESC_LOW).* = @intCast(@intFromPtr(disk.used));
    addr = @intCast(@intFromPtr(disk.used));
    R(virtio.VIRTIO_MMIO_DEVICE_DESC_HIGH).* = (addr >> _32);

    // queue is ready.
    R(virtio.VIRTIO_MMIO_QUEUE_READY).* = 0x1;

    // all NUM descriptors start out unused.
    for (&disk.free) |*free| {
        free.* = 1;
    }

    // tell device we're completely ready.
    status |= virtio.VIRTIO_CONFIG_S_DRIVER_OK;
    R(virtio.VIRTIO_MMIO_STATUS).* = status;

    // plic.c and trap.c arrange for interrupts from VIRTIO0_IRQ.
}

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
