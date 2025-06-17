const types = @import("types.zig");
const riscv = @import("riscv.zig");
const defs = @import("defs.zig");
const param = @import("param.zig");
const spinlock = @import("spinlock.zig");
const sleeplock = @import("sleeplock.zig");
const fs = @import("fs.zig");
const buf = @import("buf.zig");

// Simple logging that allows concurrent FS system calls.
//
// A log transaction contains the updates of multiple FS system
// calls. The logging system only commits when there are
// no FS system calls active. Thus there is never
// any reasoning required about whether a commit might
// write an uncommitted system call's updates to disk.
//
// A system call should call begin_op()/end_op() to mark
// its start and end. Usually begin_op() just increments
// the count of in-progress FS system calls and returns.
// But if it thinks the log is close to running out, it
// sleeps until the last outstanding end_op() commits.
//
// The log is a physical re-do log containing disk blocks.
// The on-disk log format:
//   header block, containing block #s for block A, B, C, ...
//   block A
//   block B
//   block C
//   ...
// Log appends are synchronous.

// Contents of the header block, used for both the on-disk header block
// and to keep track in memory of logged block# before commit.
const logheader = extern struct {
    n: c_int,
    block: [param.LOGSIZE]c_int,
};

const log_t = extern struct {
    lock: spinlock.SpinLock,
    start: c_int,
    size: c_int,
    outstanding: c_int, // how many FS sys calls are executing.
    committing: c_int, // in commit(), please wait.
    dev: c_int,
    lh: logheader,
};

extern var log: log_t;

extern fn initlog(dev: i32, sb: *fs.SuperBlock) void;

// Copy committed blocks from log to their home location
extern fn install_trans(recovering: i32) void;

// Read the log header from disk into the in-memory log header
extern fn read_head() void;

// Write in-memory log header to disk.
// This is the true point at which the
// current transaction commits.
extern fn write_head() void;

extern fn recover_from_log() void;

// called at the start of each FS system call.
pub extern fn begin_op() void;

// called at the end of each FS system call.
// commits if this was the last outstanding operation.
pub extern fn end_op() void;

// Copy modified blocks from cache to log.
extern fn write_log() void;

extern fn commit() void;

// Caller has modified b->data and is done with the buffer.
// Record the block number and pin in the cache by increasing refcnt.
// commit()/write_log() will do the disk write.
//
// log_write() replaces bwrite(); a typical use is:
//   bp = bread(...)
//   modify bp->data[]
//   log_write(bp)
//   brelse(bp)
extern fn log_write(b: *buf.Buf) void;
