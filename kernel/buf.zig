const sleeplock = @import("sleeplock.zig");
const fs = @import("fs.zig");

pub const buf = extern struct {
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
