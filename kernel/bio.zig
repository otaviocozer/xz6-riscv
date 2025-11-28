// Buffer cache.
//
// The buffer cache is a linked list of buf structures holding
// cached copies of disk block contents.  Caching disk blocks
// in memory reduces the number of disk reads and also provides
// a synchronization point for disk blocks used by multiple processes.
//
// Interface:
// * To get a buffer for a particular disk block, call bread.
// * After changing buffer data, call bwrite to write it to disk.
// * When done with the buffer, call brelse.
// * Do not use the buffer after calling brelse.
// * Only one process at a time can use a buffer,
//     so do not keep them longer than necessary.

const spinlock = @import("spinlock.zig");
const sleeplock = @import("sleeplock.zig");
const fs = @import("fs.zig");
const param = @import("param.zig");
const buf = @import("buf.zig");
const printf = @import("printf.zig");
const virtio_disk = @import("virtio_disk.zig");

export var bcache: extern struct {
    lock: spinlock.spinlock,
    buf: [param.NBUF]buf.buf,

    // Linked list of all buffers, through prev/next.
    // Sorted by how recently the buffer was used.
    // head.next is most recent, head.prev is least.
    head: buf.buf,
} = undefined;

pub fn binit() void {
    spinlock.initlock(&bcache.lock, "bcache");

    // Create linked list of buffers
    bcache.head.prev = &bcache.head;
    bcache.head.next = &bcache.head;

    for (&bcache.buf) |*b| {
        b.next = bcache.head.next;
        b.prev = &bcache.head;
        sleeplock.initsleeplock(&b.lock, "buffer");
        bcache.head.next.prev = b;
        bcache.head.next = b;
    }
}

// Look through buffer cache for block on device dev.
// If not found, allocate a buffer.
// In either case, return locked buffer.
fn bget(dev: c_uint, blockno: c_uint) *buf.buf {
    spinlock.acquire(&bcache.lock);

    // Is the block already cached?
    var b = bcache.head.next;
    while (b != &bcache.head) : (b = b.next) {
        if (b.dev == dev and b.blockno == blockno) {
            b.refcnt += 1;
            spinlock.release(&bcache.lock);
            sleeplock.acquiresleep(&b.lock);
            return b;
        }
    }

    // // Not cached.
    // // Recycle the least recently used (LRU) unused buffer.
    b = bcache.head.prev;
    while (b != &bcache.head) : (b = b.prev) {
        if (b.refcnt == 0) {
            b.dev = dev;
            b.blockno = blockno;
            b.valid = 0;
            b.refcnt = 1;
            spinlock.release(&bcache.lock);
            sleeplock.acquiresleep(&b.lock);
            return b;
        }
    }

    printf.panic("bget: no buffers");
}

// Return a locked buf with the contents of the indicated block.
pub export fn bread(dev: c_uint, blockno: c_uint) *buf.buf {
    var b = bget(dev, blockno);
    if (b.valid == 0) {
        virtio_disk.virtio_disk_rw(b, 0);
        b.valid = 1;
    }
    return b;
}

// Write b's contents to disk.  Must be locked.
pub export fn bwrite(b: *buf.buf) void {
    if (!sleeplock.holdingsleep(&b.lock)) {
        printf.panic("bwrite");
    }
    virtio_disk.virtio_disk_rw(b, 1);
}

// Release a locked buffer.
// Move to the head of the most-recently-used list.
pub export fn brelse(b: *buf.buf) void {
    if (!sleeplock.holdingsleep(&b.lock)) {
        printf.panic("brelse");
    }

    sleeplock.releasesleep(&b.lock);

    spinlock.acquire(&bcache.lock);
    b.refcnt -= 1;
    if (b.refcnt == 0) {
        // no one is waiting for it.
        b.next.prev = b.prev;
        b.prev.next = b.next;
        b.next = bcache.head.next;
        b.prev = &bcache.head;
        bcache.head.next.prev = b;
        bcache.head.next = b;
    }

    spinlock.release(&bcache.lock);
}

pub export fn bpin(b: *buf.buf) void {
    spinlock.acquire(&bcache.lock);
    b.refcnt += 1;
    spinlock.release(&bcache.lock);
}

pub export fn bunpin(b: *buf.buf) void {
    spinlock.acquire(&bcache.lock);
    b.refcnt -= 1;
    spinlock.release(&bcache.lock);
}
