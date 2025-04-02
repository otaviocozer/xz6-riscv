const param = @import("param.zig");
const devsw_t = extern struct {
    read: *const fn (c_int, u64, c_int) callconv(.c) c_int,
    write: *const fn (c_int, u64, c_int) callconv(.c) c_int,
};

pub extern var devsw: [param.NDEV]devsw_t;

pub const CONSOLE = 1;
