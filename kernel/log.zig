const riscv = @import("riscv.zig");
const param = @import("param.zig");
const spinlock = @import("spinlock.zig");
const sleeplock = @import("sleeplock.zig");
const fs = @import("fs.zig");
const buf = @import("buf.zig");
const printf = @import("printf.zig");
const bio = @import("bio.zig");
const string = @import("string.zig");
const proc = @import("proc.zig");
const std = @import("std");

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
    lock: spinlock.spinlock,
    start: c_int,
    size: c_int,
    outstanding: c_int, // how many FS sys calls are executing.
    committing: c_int, // in commit(), please wait.
    dev: c_int,
    lh: logheader,
};

var log: log_t = std.mem.zeroes(log_t);

pub export fn initlog(dev: c_int, sb: *fs.superblock) void {
    if (@sizeOf(logheader) >= fs.BSIZE) {
        printf.panic("initlog: too big logheader");
    }

    spinlock.initlock(&log.lock, "log");
    log.start = @intCast(sb.logstart);
    log.size = @intCast(sb.nlog);
    log.dev = dev;
    recover_from_log();
}

// Copy committed blocks from log to their home location
fn install_trans(recovering: c_int) void {
    for (0..@intCast(log.lh.n)) |tail| {
        const c_int_tail: c_int = @intCast(tail);
        const lbuf = bio.bread(@intCast(log.dev), @intCast(log.start + c_int_tail + 1)); // read log block
        const dbuf = bio.bread(@intCast(log.dev), @intCast(log.lh.block[tail])); // read dst
        _ = string.memmove(@alignCast(@ptrCast(&dbuf.data)), @alignCast(@ptrCast(&lbuf.data)), fs.BSIZE); // copy block to dst
        bio.bwrite(dbuf); // write dst to disk
        if (recovering == 0) {
            bio.bunpin(dbuf);
        }
        bio.brelse(lbuf);
        bio.brelse(dbuf);
    }
}

// Read the log header from disk into the in-memory log header
fn read_head() void {
    const buff = bio.bread(@intCast(log.dev), @intCast(log.start));
    const lh: *logheader = @alignCast(@ptrCast(&buff.data));
    log.lh.n = lh.n;
    for (0..@intCast(log.lh.n)) |i| {
        log.lh.block[i] = lh.block[i];
    }
    bio.brelse(buff);
}

// Write in-memory log header to disk.
// This is the true point at which the
// current transaction commits.
fn write_head() void {
    const buff = bio.bread(@intCast(log.dev), @intCast(log.start));
    const hb: *logheader = @alignCast(@ptrCast(&buff.data));
    hb.n = log.lh.n;
    for (0..@intCast(log.lh.n)) |i| {
        hb.block[i] = log.lh.block[i];
    }
    bio.bwrite(buff);
    bio.brelse(buff);
}

fn recover_from_log() void {
    read_head();
    install_trans(1); // if committed, copy from log to disk
    log.lh.n = 0;
    write_head(); // clear the log
}

// called at the start of each FS system call.
pub export fn begin_op() void {
    spinlock.acquire(&log.lock);
    while (true) {
        if (log.committing != 0) {
            proc.sleep(&log, &log.lock);
        } else if (log.lh.n + (log.outstanding + 1) * param.MAXOPBLOCKS > param.LOGSIZE) {
            // this op might exhaust log space; wait for commit.
            proc.sleep(&log, &log.lock);
        } else {
            log.outstanding += 1;
            spinlock.release(&log.lock);
            break;
        }
    }
}

// called at the end of each FS system call.
// commits if this was the last outstanding operation.
pub export fn end_op() void {
    var do_commit = false;

    spinlock.acquire(&log.lock);
    log.outstanding -= 1;
    if (log.committing != 0) {
        printf.panic("log.committing");
    }
    if (log.outstanding == 0) {
        do_commit = true;
        log.committing = 1;
    } else {
        // begin_op() may be waiting for log space,
        // and decrementing log.outstanding has decreased
        // the amount of reserved space.
        proc.wakeup(&log);
    }
    spinlock.release(&log.lock);

    if (do_commit) {
        // call commit w/o holding locks, since not allowed
        // to sleep with locks.
        commit();
        spinlock.acquire(&log.lock);
        log.committing = 0;
        proc.wakeup(&log);
        spinlock.release(&log.lock);
    }
}

// Copy modified blocks from cache to log.
fn write_log() void {
    for (0..@intCast(log.lh.n)) |tail| {
        const cint_tail: c_int = @intCast(tail);
        const to = bio.bread(@intCast(log.dev), @intCast(log.start + cint_tail + 1)); // log block
        const from = bio.bread(@intCast(log.dev), @intCast(log.lh.block[tail])); // cache block
        _ = string.memmove(@alignCast(@ptrCast(&to.data)), @alignCast(@ptrCast(&from.data)), fs.BSIZE);
        bio.bwrite(to); // write the log
        bio.brelse(from);
        bio.brelse(to);
    }
}

fn commit() void {
    if (log.lh.n > 0) {
        write_log(); // Write modified blocks from cache to log
        write_head(); // Write header to disk -- the real commit
        install_trans(0); // Now install writes to home locations
        log.lh.n = 0;
        write_head(); // Erase the transaction from the log
    }
}

// Caller has modified b->data and is done with the buffer.
// Record the block number and pin in the cache by increasing refcnt.
// commit()/write_log() will do the disk write.
//
// log_write() replaces bwrite(); a typical use is:
//   bp = bread(...)
//   modify bp->data[]
//   log_write(bp)
//   brelse(bp)
pub export fn log_write(b: *buf.buf) void {
    spinlock.acquire(&log.lock);
    if (log.lh.n >= param.LOGSIZE or log.lh.n >= log.size - 1) {
        printf.panic("too big a transaction");
    }
    if (log.outstanding < 1) {
        printf.panic("log_write outside of trans");
    }

    // Index of b's existing entry (log absorption), or n to append.
    const n: usize = @intCast(log.lh.n);
    const i = for (0..n) |j| {
        if (log.lh.block[j] == b.blockno) break j;
    } else n;
    log.lh.block[i] = @intCast(b.blockno);
    if (i == n) { // Add new block to log?
        bio.bpin(b);
        log.lh.n += 1;
    }
    spinlock.release(&log.lock);
}
