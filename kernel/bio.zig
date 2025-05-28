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

const buf = extern struct {
    valid: c_int, // has data been read from disk?
    disk: c_int, // does disk "own" buf?
    dev: c_uint,
    blockno: c_uint,
    lock: sleeplock.sleeplock,
    refcnt: c_uint,
    prev: *buf, // LRU cache list
    next: *buf,
    data: [fs.BSIZE]c_char,
};

extern var bcache: extern struct {
    lock: spinlock.spinlock,
    buf: [param.NBUF]buf,

    // Linked list of all buffers, through prev/next.
    // Sorted by how recently the buffer was used.
    // head.next is most recent, head.prev is least.
    head: buf,
};

pub fn binit() void {
    spinlock.initlock(&bcache.lock, "bcache");

    // Create linked list of buffers
    bcache.head.prev = &bcache.head;
    bcache.head.next = &bcache.head;

    // var b: *buf = bcache.buf;
    // while (b < bcache.buf + param.NBUF) : (b += 1) {
    //     b.next = bcache.head.next;
    //     b.prev = &bcache.head;
    //     sleeplock.initsleeplock(&b.lock, "buffer");
    //     bcache.head.next.prev = b;
    //     bcache.head.next = b;
    // }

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
extern fn bget(dev: c_uint, blockno: c_uint) *buf;

// Return a locked buf with the contents of the indicated block.
extern fn bread(dev: c_uint, blockno: c_uint) *buf;

// Write b's contents to disk.  Must be locked.
extern fn bwrite(b: *buf) void;

// Release a locked buffer.
// Move to the head of the most-recently-used list.
extern fn brelse(b: *buf) void;

extern fn bpin(b: *buf) void;

extern fn bunpin(b: *buf) void;
