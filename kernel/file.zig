const param = @import("param.zig");
const riscv = @import("riscv.zig");
const fs = @import("fs.zig");
const spinlock = @import("spinlock.zig");
const pipe = @import("pipe.zig");

pub const file = extern struct {
    type: enum(u8) { FD_NONE, FD_PIPE, FD_INODE, FD_DEVICE },
    ref: c_int, // reference count
    readable: u8,
    writable: u8,
    pipe: *pipe.pipe, // FD_PIPE
    ip: *inode, // FD_INODE and FD_DEVICE
    off: c_uint, // FD_INODE
    major: c_short, // FD_DEVICE
};

inline fn major(dev: u32) u32 {
    return (dev >> 16) & 0xFFFF;
}

inline fn minor(dev: u32) u32 {
    return dev & 0xFFFF;
}

inline fn mkdev(m: u32, n: u32) u32 {
    return (m << 16) | (n & 0xFFFF);
}

// in-memory copy of an inode
pub const inode = extern struct {
    dev: u32, // Device number
    inum: u32, // Inode number
    ref: i32, // Reference count
    lock: spinlock.spinlock, // protects everything below here
    valid: i32, // inode has been read from disk?
    type: i16, // copy of disk inode
    major: i16,
    minor: i16,
    nlink: i16,
    size: u32,
    addrs: [fs.NDIRECT + 1]u32,
};

const devsw_t = extern struct {
    read: *const fn (c_int, u64, c_int) callconv(.c) c_int,
    write: *const fn (c_int, u64, c_int) callconv(.c) c_int,
};

pub extern var devsw: [param.NDEV]devsw_t;

pub const CONSOLE = 1;
