//
// Support functions for system calls that involve file descriptors.
//

const param = @import("param.zig");
const riscv = @import("riscv.zig");
const fs = @import("fs.zig");
const spinlock = @import("spinlock.zig");
const sleeplock = @import("sleeplock.zig");
const pipe = @import("pipe.zig");
const printf = @import("printf.zig");
const log = @import("log.zig");
const stat = @import("stat.zig");
const vm = @import("vm.zig");
const proc = @import("proc.zig");
const std = @import("std");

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

// optional: only registered devices (e.g. CONSOLE) have functions, the rest are null
const devsw_t = extern struct {
    read: ?*const fn (c_int, u64, c_int) callconv(.c) c_int,
    write: ?*const fn (c_int, u64, c_int) callconv(.c) c_int,
};

pub const CONSOLE = 1;

pub var devsw: [param.NDEV]devsw_t = std.mem.zeroes([param.NDEV]devsw_t);

const Ftable = extern struct {
    lock: spinlock.spinlock,
    file: [param.NFILE]file,
};

export var ftable: Ftable = std.mem.zeroes(Ftable);

pub fn fileinit() void {
    spinlock.initlock(&ftable.lock, "ftable");
}

// Allocate a file structure.
pub export fn filealloc() ?*file {
    spinlock.acquire(&ftable.lock);
    for (&ftable.file) |*f| {
        if (f.ref == 0) {
            f.ref = 1;
            spinlock.release(&ftable.lock);
            return f;
        }
    }
    spinlock.release(&ftable.lock);
    return null;
}

// Increment ref count for file f.
pub export fn filedup(f: *file) *file {
    spinlock.acquire(&ftable.lock);
    if (f.ref < 1) {
        printf.panic("filedup");
    }
    f.ref += 1;
    spinlock.release(&ftable.lock);
    return f;
}

// Close file f.  (Decrement ref count, close when reaches 0.)
pub export fn fileclose(f: *file) void {
    spinlock.acquire(&ftable.lock);
    if (f.ref < 1) {
        printf.panic("fileclose");
    }

    if (f.ref > 1) {
        f.ref -= 1;
        spinlock.release(&ftable.lock);
        return;
    }
    const ff = f.*;
    f.ref = 0;
    f.type = .FD_NONE;
    spinlock.release(&ftable.lock);

    if (ff.type == .FD_PIPE) {
        pipe.pipeclose(ff.pipe, ff.writable);
    } else if (ff.type == .FD_INODE or ff.type == .FD_DEVICE) {
        log.begin_op();
        fs.iput(ff.ip);
        log.end_op();
    }
}

// Get metadata about file f.
// addr is a user virtual address, pointing to a struct stat.
pub export fn filestat(f: *file, addr: u64) c_int {
    const p = proc.myproc().?;
    var st: stat.stat = undefined;

    if (f.type == .FD_INODE or f.type == .FD_DEVICE) {
        fs.ilock(f.ip);
        fs.stati(f.ip, &st);
        fs.iunlock(f.ip);
        if (vm.copyout(p.pagetable.?, addr, @ptrCast(&st), @sizeOf(@TypeOf(st))) < 0) {
            return -1;
        }
        return 0;
    }
    return -1;
}

// Read from file f.
// addr is a user virtual address.
pub export fn fileread(f: *file, addr: u64, n: c_int) c_int {
    var r: c_int = 0;

    if (f.readable == 0) {
        return -1;
    }

    if (f.type == .FD_PIPE) {
        r = pipe.piperead(f.pipe, addr, n);
    } else if (f.type == .FD_DEVICE) {
        if (f.major < 0 or f.major >= param.NDEV) {
            return -1;
        }
        const read_fn = devsw[@intCast(f.major)].read orelse return -1;
        r = read_fn(1, addr, n);
    } else if (f.type == .FD_INODE) {
        fs.ilock(f.ip);
        r = fs.readi(f.ip, 1, addr, f.off, @bitCast(n));
        if (r > 0) {
            f.off += @intCast(r);
        }
        fs.iunlock(f.ip);
    } else {
        printf.panic("fileread");
    }

    return r;
}

// Write to file f.
// addr is a user virtual address.
pub export fn filewrite(f: *file, addr: u64, n: c_int) c_int {
    var r: c_int = 0;
    var ret: c_int = 0;

    if (f.writable == 0) {
        return -1;
    }

    if (f.type == .FD_PIPE) {
        ret = pipe.pipewrite(f.pipe, addr, n);
    } else if (f.type == .FD_DEVICE) {
        if (f.major < 0 or f.major >= param.NDEV) {
            return -1;
        }
        const write_fn = devsw[@intCast(f.major)].write orelse return -1;
        ret = write_fn(1, addr, n);
    } else if (f.type == .FD_INODE) {
        // write a few blocks at a time to avoid exceeding
        // the maximum log transaction size, including
        // i-node, indirect block, allocation blocks,
        // and 2 blocks of slop for non-aligned writes.
        // this really belongs lower down, since writei()
        // might be writing a device like the console.
        const max: c_int = ((param.MAXOPBLOCKS - 1 - 1 - 2) / 2) * fs.BSIZE;
        var i: c_int = 0;
        while (i < n) {
            var n1 = n - i;
            if (n1 > max) {
                n1 = max;
            }

            log.begin_op();
            fs.ilock(f.ip);
            const iu64: u64 = @intCast(i);
            r = fs.writei(f.ip, 1, addr + iu64, f.off, @intCast(n1));
            if (r > 0) {
                f.off += @intCast(r);
            }
            fs.iunlock(f.ip);
            log.end_op();

            if (r != n1) {
                // error from writei
                break;
            }
            i += r;
        }
        ret = if (i == n) n else -1;
    } else {
        printf.panic("filewrite");
    }

    return ret;
}
