const spinlock = @import("spinlock.zig");

const PIPESIZE = 512;

pub const pipe = extern struct {
    lock: spinlock.spinlock,
    data: [PIPESIZE]u8, // char array becomes u8 array in Zig
    nread: u32, // number of bytes read
    nwrite: u32, // number of bytes written
    readopen: i32, // read fd is still open
    writeopen: i32, // write fd is still open
};
