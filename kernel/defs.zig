const std = @import("std");
const riscv = @import("riscv.zig");

// Forward declarations of extern structs
pub const buf = extern struct {};
pub const context = extern struct {};
pub const file = extern struct {};
pub const inode = extern struct {};
pub const pipe = extern struct {};
pub const proc = extern struct {};
pub const spinlock = extern struct {};
pub const sleeplock = extern struct {};
pub const stat = extern struct {};
pub const superblock = extern struct {};

// Common C types
pub const uint = c_uint;
pub const uint64 = u64;
pub const pagetable_t = riscv.pagetable_t;
pub const uchar = u8;
pub const cstring = [*:0]const u8;
pub fn ncstring(n: comptime_int) type {
    return [n:0]u8;
}

// bio.c
pub extern fn binit() void;
pub extern fn bread(dev: uint, blockno: uint) ?*buf;
pub extern fn brelse(b: *buf) void;
pub extern fn bwrite(b: *buf) void;
pub extern fn bpin(b: *buf) void;
pub extern fn bunpin(b: *buf) void;

// console.c
pub extern fn consoleinit() void;
pub extern fn consoleintr(c: c_int) void;
pub extern fn consputc(c: c_int) void;

// exec.c
pub extern fn exec(path: [*:0]u8, argv: [*][*:0]u8) c_int;

// file.c
pub extern fn filealloc() ?*file;
pub extern fn fileclose(f: *file) void;
pub extern fn filedup(f: *file) ?*file;
pub extern fn fileinit() void;
pub extern fn fileread(f: *file, addr: uint64, n: c_int) c_int;
pub extern fn filestat(f: *file, addr: uint64) c_int;
pub extern fn filewrite(f: *file, addr: uint64, n: c_int) c_int;

// fs.c
pub extern fn fsinit(dev: c_int) void;
pub extern fn dirlink(dp: *inode, name: [*:0]u8, inum: uint) c_int;
pub extern fn dirlookup(dp: *inode, name: [*:0]u8, poff: ?*uint) ?*inode;
pub extern fn ialloc(dev: uint, type: c_short) ?*inode;
pub extern fn idup(ip: *inode) ?*inode;
pub extern fn iinit() void;
pub extern fn ilock(ip: *inode) void;
pub extern fn iput(ip: *inode) void;
pub extern fn iunlock(ip: *inode) void;
pub extern fn iunlockput(ip: *inode) void;
pub extern fn iupdate(ip: *inode) void;
pub extern fn namecmp(s: [*:0]const u8, t: [*:0]const u8) c_int;
pub extern fn namei(path: [*:0]u8) ?*inode;
pub extern fn nameiparent(path: [*:0]u8, name: [*:0]u8) ?*inode;
pub extern fn readi(ip: *inode, user_dst: c_int, dst: uint64, off: uint, n: uint) c_int;
pub extern fn stati(ip: *inode, st: *stat) void;
pub extern fn writei(ip: *inode, user_src: c_int, src: uint64, off: uint, n: uint) c_int;
pub extern fn itrunc(ip: *inode) void;

// ramdisk.c
pub extern fn ramdiskinit() void;
pub extern fn ramdiskintr() void;
pub extern fn ramdiskrw(b: *buf) void;

// kalloc.c
pub extern fn kalloc() ?*anyopaque;
pub extern fn kfree(pa: *anyopaque) void;
pub extern fn kinit() void;

// log.c
pub extern fn initlog(dev: c_int, sb: *superblock) void;
pub extern fn log_write(b: *buf) void;
pub extern fn begin_op() void;
pub extern fn end_op() void;

// pipe.c
pub extern fn pipealloc(f0: *?*file, f1: *?*file) c_int;
pub extern fn pipeclose(pi: *pipe, writable: c_int) void;
pub extern fn piperead(pi: *pipe, addr: uint64, n: c_int) c_int;
pub extern fn pipewrite(pi: *pipe, addr: uint64, n: c_int) c_int;

// printf.c
pub extern fn printf(fmt: [*:0]const u8, ...) c_int;
pub extern fn panic(s: [*:0]const u8) noreturn;
pub extern fn printfinit() void;

// proc.c
pub extern fn cpuid() c_int;
pub extern fn exit(status: c_int) void;
pub extern fn fork() c_int;
pub extern fn growproc(n: c_int) c_int;
pub extern fn proc_mapstacks(kpgtbl: pagetable_t) void;
pub extern fn proc_pagetable(p: *proc) pagetable_t;
pub extern fn proc_freepagetable(pagetable: pagetable_t, sz: uint64) void;
pub extern fn kill(pid: c_int) c_int;
pub extern fn killed(p: *proc) c_int;
pub extern fn setkilled(p: *proc) void;
pub extern fn mycpu() *cpu;
pub extern fn getmycpu() *cpu;
pub extern fn myproc() ?*proc;
pub extern fn procinit() void;
pub extern fn scheduler() noreturn;
pub extern fn sched() void;
pub extern fn sleep(chan: *anyopaque, lk: *spinlock) void;
pub extern fn userinit() void;
pub extern fn wait(addr: uint64) c_int;
pub extern fn wakeup(chan: *anyopaque) void;
pub extern fn yield() void;
pub extern fn either_copyout(user_dst: c_int, dst: uint64, src: *anyopaque, len: uint64) c_int;
pub extern fn either_copyin(dst: *anyopaque, user_src: c_int, src: uint64, len: uint64) c_int;
pub extern fn procdump() void;

// swtch.S
pub extern fn swtch(old: *context, new: *context) void;

// spinlock.c
pub extern fn acquire(lk: *spinlock) void;
pub extern fn holding(lk: *spinlock) c_int;
pub extern fn initlock(lk: *spinlock, name: [*:0]u8) void;
pub extern fn release(lk: *spinlock) void;
pub extern fn push_off() void;
pub extern fn pop_off() void;

// sleeplock.c
pub extern fn acquiresleep(lk: *sleeplock) void;
pub extern fn releasesleep(lk: *sleeplock) void;
pub extern fn holdingsleep(lk: *sleeplock) c_int;
pub extern fn initsleeplock(lk: *sleeplock, name: [*:0]u8) void;

// string.c
pub extern fn memcmp(s1: *const anyopaque, s2: *const anyopaque, n: uint) c_int;
pub extern fn memmove(dst: *anyopaque, src: *const anyopaque, n: uint) ?*anyopaque;
pub extern fn memset(dst: *anyopaque, c: c_int, n: uint) ?*anyopaque;
pub extern fn safestrcpy(s: [*:0]u8, t: [*:0]const u8, n: c_int) [*:0]u8;
pub extern fn strlen(s: [*:0]const u8) c_int;
pub extern fn strncmp(p: [*:0]const u8, q: [*:0]const u8, n: uint) c_int;
pub extern fn strncpy(s: [*:0]u8, t: [*:0]const u8, n: c_int) [*:0]u8;

// syscall.c
pub extern fn argint(n: c_int, ip: *c_int) void;
pub extern fn argstr(n: c_int, buf: [*:0]u8, max: c_int) c_int;
pub extern fn argaddr(n: c_int, ip: *uint64) void;
pub extern fn fetchstr(addr: uint64, buf: [*:0]u8, max: c_int) c_int;
pub extern fn fetchaddr(addr: uint64, ip: *uint64) c_int;
pub extern fn syscall() void;

// trap.c
pub extern var ticks: uint;
pub extern fn trapinit() void;
pub extern fn trapinithart() void;
pub extern var tickslock: spinlock;
pub extern fn usertrapret() void;

// uart.c
pub extern fn uartinit() void;
pub extern fn uartintr() void;
pub extern fn uartputc(c: c_int) void;
pub extern fn uartputc_sync(c: c_int) void;
pub extern fn uartgetc() c_int;

// vm.c
pub extern fn kvminit() void;
pub extern fn kvminithart() void;
pub extern fn kvmmap(kpgtbl: pagetable_t, va: uint64, pa: uint64, sz: uint64, perm: c_int) void;
pub extern fn mappages(pagetable: pagetable_t, va: uint64, size: uint64, pa: uint64, perm: c_int) c_int;
pub extern fn uvmcreate() pagetable_t;
pub extern fn uvmfirst(pagetable: pagetable_t, src: [*]uchar, sz: uint) void;
pub extern fn uvmalloc(pagetable: pagetable_t, oldsz: uint64, newsz: uint64, xperm: c_int) uint64;
pub extern fn uvmdealloc(pagetable: pagetable_t, oldsz: uint64, newsz: uint64) uint64;
pub extern fn uvmcopy(old: pagetable_t, new: pagetable_t, sz: uint64) c_int;
pub extern fn uvmfree(pagetable: pagetable_t, sz: uint64) void;
pub extern fn uvmunmap(pagetable: pagetable_t, va: uint64, npages: uint64, do_free: c_int) void;
pub extern fn uvmclear(pagetable: pagetable_t, va: uint64) void;
pub extern fn walk(pagetable: pagetable_t, va: uint64, alloc: c_int) ?*riscv.pte_t;
pub extern fn walkaddr(pagetable: pagetable_t, va: uint64) uint64;
pub extern fn copyout(pagetable: pagetable_t, dstva: uint64, src: [*]u8, len: uint64) c_int;
pub extern fn copyin(pagetable: pagetable_t, dst: [*]u8, srcva: uint64, len: uint64) c_int;
pub extern fn copyinstr(pagetable: pagetable_t, dst: [*]u8, srcva: uint64, max: uint64) c_int;

// plic.c
pub extern fn plicinit() void;
pub extern fn plicinithart() void;
pub extern fn plic_claim() c_int;
pub extern fn plic_complete(irq: c_int) void;

// virtio_disk.c
pub extern fn virtio_disk_init() void;
pub extern fn virtio_disk_rw(b: *buf, write: c_int) void;
pub extern fn virtio_disk_intr() void;

// Added necessary type for cpu
pub const cpu = extern struct {};

// Helper macro conversion
pub inline fn NELEM(x: anytype) usize {
    return @sizeOf(@TypeOf(x)) / @sizeOf(std.meta.Elem(@TypeOf(x)));
}
