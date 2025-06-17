//
// Support functions for system calls that involve file descriptors.
//

const param = @import("param.zig");
const riscv = @import("riscv.zig");
const fs = @import("fs.zig");
const spinlock = @import("spinlock.zig");
const sleeplock = @import("sleeplock.zig");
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
    lock: sleeplock.sleeplock, // protects everything below here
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

pub const CONSOLE = 1;

pub extern var devsw: [param.NDEV]devsw_t;

extern var ftable: extern struct {
    lock: spinlock.spinlock,
    file: [param.NFILE]file,
};

pub fn fileinit() void {
    spinlock.initlock(&ftable.lock, "ftable");
}

// Allocate a file structure.
extern fn filealloc() ?*file;

// Increment ref count for file f.
pub extern fn filedup(f: *file) *file;

// Close file f.  (Decrement ref count, close when reaches 0.)
pub extern fn fileclose(f: *file) void;

// Get metadata about file f.
// addr is a user virtual address, pointing to a struct stat.
extern fn filestat(f: *file, addr: u64) c_int;

// Read from file f.
// addr is a user virtual address.
extern fn fileread(f: *file, addr: u64, n: c_int) c_int;

// Write to file f.
// addr is a user virtual address.
extern fn filewrite(f: *file, addr: u64, n: c_int) c_int;
