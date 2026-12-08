//
// driver for qemu's virtio disk device.
// uses qemu's mmio interface to virtio.
//
// qemu ... -drive file=fs.img,if=none,format=raw,id=x0 -device virtio-blk-device,drive=x0,bus=virtio-mmio-bus.0
//

const std = @import("std");
const riscv = @import("riscv.zig");
const param = @import("param.zig");
const memlayout = @import("memlayout.zig");
const spinlock = @import("spinlock.zig");
const sleeplock = @import("sleeplock.zig");
const fs = @import("fs.zig");
const virtio = @import("virtio.zig");
const buf = @import("buf.zig");
const printf = @import("printf.zig");
const kalloc = @import("kalloc.zig");
const proc = @import("proc.zig");

// the address of virtio mmio register r.
pub inline fn R(r: u64) *volatile u32 {
    return @ptrFromInt(memlayout.VIRTIO0 + r);
}

const Disk = extern struct {
    // a set (not a ring) of DMA descriptors, with which the
    // driver tells the device where to read and write individual
    // disk operations. there are NUM descriptors.
    // most commands consist of a "chain" (a linked list) of a couple of
    // these descriptors.
    desc: ?[*]virtio.virtq_desc,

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

var disk = std.mem.zeroes(Disk);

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
    if ((status & virtio.VIRTIO_CONFIG_S_FEATURES_OK) == 0) {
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
    var addr: u64 = 0;

    addr = @intCast(@intFromPtr(disk.desc));
    R(virtio.VIRTIO_MMIO_QUEUE_DESC_LOW).* = @truncate(addr);
    R(virtio.VIRTIO_MMIO_QUEUE_DESC_HIGH).* = @truncate(addr >> 32);

    addr = @intCast(@intFromPtr(disk.avail));
    R(virtio.VIRTIO_MMIO_DRIVER_DESC_LOW).* = @truncate(addr);
    R(virtio.VIRTIO_MMIO_DRIVER_DESC_HIGH).* = @truncate(addr >> 32);

    addr = @intCast(@intFromPtr(disk.used));
    R(virtio.VIRTIO_MMIO_DEVICE_DESC_LOW).* = @truncate(addr);
    R(virtio.VIRTIO_MMIO_DEVICE_DESC_HIGH).* = @truncate(addr >> 32);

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
fn alloc_desc() c_int {
    for (0..virtio.NUM) |i| {
        if (disk.free[i] != 0) {
            disk.free[i] = 0;
            return @intCast(i);
        }
    }
    return -1;
}

// mark a descriptor as free.
fn free_desc(i_param: c_int) void {
    const i: usize = @intCast(i_param);
    if (i >= virtio.NUM) {
        printf.panic("free_desc 1");
    }
    if (disk.free[i] != 0) {
        printf.panic("free_desc 2");
    }
    disk.desc.?[i].addr = 0;
    disk.desc.?[i].len = 0;
    disk.desc.?[i].flags = 0;
    disk.desc.?[i].next = 0;
    disk.free[i] = 1;
    proc.wakeup(@ptrCast(&disk.free[0]));
}

// free a chain of descriptors.
fn free_chain(i_param: c_int) void {
    var i: u16 = @intCast(i_param);
    while (true) {
        const idx: usize = @intCast(i);
        const flag = disk.desc.?[idx].flags;
        const nxt = disk.desc.?[idx].next;
        free_desc(@intCast(i));
        if ((flag & virtio.VRING_DESC_F_NEXT) != 0) {
            i = nxt;
        } else {
            break;
        }
    }
}

// allocate three descriptors (they need not be contiguous).
// disk transfers always use three descriptors.
fn alloc3_desc(idx: [*]c_int) c_int {
    for (0..3) |i| {
        idx[i] = alloc_desc();
        if (idx[i] < 0) {
            for (0..i) |j| {
                free_desc(idx[j]);
            }
            return -1;
        }
    }
    return 0;
}

pub fn virtio_disk_rw(b: *buf.buf, write: c_int) void {
    const sector: u64 = b.blockno * (fs.BSIZE / 512);

    spinlock.acquire(&disk.vdisk_lock);

    // the spec's Section 5.2 says that legacy block operations use
    // three descriptors: one for type/reserved/sector, one for the
    // data, one for a 1-byte status result.

    // allocate the three descriptors.
    var idx: [3]c_int = .{0} ** 3;
    while (true) {
        if (alloc3_desc(&idx) == 0) {
            break;
        }
        proc.sleep(@ptrCast(&disk.free[0]), &disk.vdisk_lock);
    }

    // format the three descriptors.
    // qemu's virtio-blk.c reads them.

    const idx0: usize = @intCast(idx[0]);
    var buf0 = &disk.ops[idx0];

    if (write != 0) {
        buf0.type = virtio.VIRTIO_BLK_T_OUT; // write the disk
    } else {
        buf0.type = virtio.VIRTIO_BLK_T_IN; // read the disk
    }
    buf0.reserved = 0;
    buf0.sector = sector;

    disk.desc.?[idx0].addr = @intFromPtr(buf0);
    disk.desc.?[idx0].len = @sizeOf(virtio.virtio_blk_req);
    disk.desc.?[idx0].flags = virtio.VRING_DESC_F_NEXT;
    disk.desc.?[idx0].next = @intCast(idx[1]);

    const idx1: usize = @intCast(idx[1]);
    disk.desc.?[idx1].addr = @intFromPtr(&b.data);
    disk.desc.?[idx1].len = fs.BSIZE;
    if (write != 0) {
        disk.desc.?[idx1].flags = 0; // device reads b->data
    } else {
        disk.desc.?[idx1].flags = virtio.VRING_DESC_F_WRITE; // device writes b->data
    }
    disk.desc.?[idx1].flags |= virtio.VRING_DESC_F_NEXT;
    disk.desc.?[idx1].next = @intCast(idx[2]);

    const idx2: usize = @intCast(idx[2]);
    disk.info[idx0].status = 0xff; // device writes 0 on success
    disk.desc.?[idx2].addr = @intFromPtr(&disk.info[idx0].status);
    disk.desc.?[idx2].len = 1;
    disk.desc.?[idx2].flags = virtio.VRING_DESC_F_WRITE; // device writes the status
    disk.desc.?[idx2].next = 0;

    // record struct buf for virtio_disk_intr().
    b.disk = 1;
    disk.info[idx0].b = b;

    // tell the device the first index in our chain of descriptors.
    disk.avail.?.ring[disk.avail.?.idx % virtio.NUM] = @intCast(idx[0]);

    fullBarrier();

    // tell the device another avail ring entry is available.
    disk.avail.?.idx +%= 1; // not % NUM ...

    fullBarrier();

    R(virtio.VIRTIO_MMIO_QUEUE_NOTIFY).* = 0; // value is queue number

    // Wait for virtio_disk_intr() to say request has finished.
    while (b.disk == 1) {
        proc.sleep(@ptrCast(b), &disk.vdisk_lock);
    }

    disk.info[idx0].b = null;
    free_chain(idx[0]);

    spinlock.release(&disk.vdisk_lock);
}

pub fn virtio_disk_intr() void {
    spinlock.acquire(&disk.vdisk_lock);

    // the device won't raise another interrupt until we tell it
    // we've seen this interrupt, which the following line does.
    // this may race with the device writing new entries to
    // the "used" ring, in which case we may process the new
    // completion entries in this interrupt, and have nothing to do
    // in the next interrupt, which is harmless.
    R(virtio.VIRTIO_MMIO_INTERRUPT_ACK).* = R(virtio.VIRTIO_MMIO_INTERRUPT_STATUS).* & 0x3;

    fullBarrier();

    // the device increments disk.used->idx when it
    // adds an entry to the used ring.

    while (disk.used_idx != disk.used.?.idx) {
        fullBarrier();
        const id = disk.used.?.ring[disk.used_idx % virtio.NUM].id;

        if (disk.info[id].status != 0) {
            printf.panic("virtio_disk_intr status");
        }

        const b = disk.info[id].b.?;
        b.disk = 0; // disk is done with buf
        proc.wakeup(@ptrCast(b));

        disk.used_idx +%= 1;
    }

    spinlock.release(&disk.vdisk_lock);
}

pub inline fn fullBarrier() void {
    //will this work in place of __sync_synchronize
    asm volatile ("fence rw, rw" ::: "memory");
}
