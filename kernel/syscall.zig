const proc = @import("proc.zig");
const vm = @import("vm.zig");
const string = @import("string.zig");
const printf = @import("printf.zig");
const std = @import("std");
const sysfile = @import("sysfile.zig");
const sysproc = @import("sysproc.zig");

// System call numbers
const SYS_fork = 1;
const SYS_exit = 2;
const SYS_wait = 3;
const SYS_pipe = 4;
const SYS_read = 5;
const SYS_kill = 6;
const SYS_exec = 7;
const SYS_fstat = 8;
const SYS_chdir = 9;
const SYS_dup = 10;
const SYS_getpid = 11;
const SYS_sbrk = 12;
const SYS_sleep = 13;
const SYS_uptime = 14;
const SYS_open = 15;
const SYS_write = 16;
const SYS_mknod = 17;
const SYS_unlink = 18;
const SYS_link = 19;
const SYS_mkdir = 20;
const SYS_close = 21;

// Fetch the uint64 at addr from the current process.
pub export fn fetchaddr(addr: u64, ip: *u64) c_int {
    const p = proc.myproc().?;
    if (addr >= p.sz or addr + @sizeOf(u64) > p.sz) // both tests needed, in case of overflow {
        return -1;
    // }
    if (vm.copyin(p.pagetable.?, @ptrCast(ip), addr, @sizeOf(@TypeOf(ip.*))) != 0) {
        return -1;
    }
    return 0;
}

// Fetch the nul-terminated string at addr from the current process.
// Returns length of string, not including nul, or -1 for error.
pub export fn fetchstr(addr: u64, buf: [*]u8, max: c_int) c_int {
    const p = proc.myproc().?;
    if (vm.copyinstr(p.pagetable.?, buf, addr, @intCast(max)) < 0) {
        return -1;
    }
    return string.strlen(buf);
}

fn argraw(n: c_int) u64 {
    const p = proc.myproc().?;
    return switch (n) {
        0 => p.trapframe.?.a0,
        1 => p.trapframe.?.a1,
        2 => p.trapframe.?.a2,
        3 => p.trapframe.?.a3,
        4 => p.trapframe.?.a4,
        5 => p.trapframe.?.a5,
        else => {
            printf.panic("argraw");
            return -1; // this line is unreachable, but added for clarity
        },
    };
}

// Fetch the nth 32-bit system call argument.
pub export fn argint(n: c_int, ip: *c_int) void {
    ip.* = @truncate(@as(i64, @bitCast(argraw(n))));
}

// Retrieve an argument as a pointer.
// Doesn't check for legality, since
// copyin/copyout will do that.
pub export fn argaddr(n: c_int, ip: *u64) void {
    ip.* = argraw(n);
}

// Fetch the nth word-sized system call argument as a null-terminated string.
// Copies into buf, at most max.
// Returns string length if OK (including nul), -1 if error.
pub export fn argstr(n: c_int, buf: [*]u8, max: c_int) c_int {
    var addr: u64 = 0;
    argaddr(n, &addr);
    return fetchstr(addr, buf, max);
}

// Prototypes for the functions that handle system calls.
extern fn sys_fork() u64;
extern fn sys_exit() u64;
extern fn sys_wait() u64;
extern fn sys_pipe() u64;
extern fn sys_read() u64;
extern fn sys_kill() u64;
extern fn sys_exec() u64;
extern fn sys_fstat() u64;
extern fn sys_chdir() u64;
extern fn sys_dup() u64;
extern fn sys_getpid() u64;
extern fn sys_sbrk() u64;
extern fn sys_sleep() u64;
extern fn sys_uptime() u64;
extern fn sys_open() u64;
extern fn sys_write() u64;
extern fn sys_mknod() u64;
extern fn sys_unlink() u64;
extern fn sys_link() u64;
extern fn sys_mkdir() u64;
extern fn sys_close() u64;

fn sys_stub() callconv(.c) noreturn {
    _ = printf.panic("panic: sys_stub\n");
}

const syscalls = [_]*const fn () callconv(.c) u64{
    &sys_stub, //NOTE: needed because C code uses designted initializer starting on one
    &sysproc.sys_fork, // SYS_fork
    &sysproc.sys_exit, // SYS_exit
    &sysproc.sys_wait, // SYS_wait
    &sys_pipe, // SYS_pipe
    &sys_read, // SYS_read
    &sysproc.sys_kill, // SYS_kill
    &sysfile.sys_exec, // SYS_exec
    &sys_fstat, // SYS_fstat
    &sys_chdir, // SYS_chdir
    &sys_dup, // SYS_dup
    &sysproc.sys_getpid, // SYS_getpid
    &sysproc.sys_sbrk, // SYS_sbrk
    &sysproc.sys_sleep, // SYS_sleep
    &sysproc.sys_uptime, // SYS_uptime
    &sys_open, // SYS_open
    &sys_write, // SYS_write
    &sys_mknod, // SYS_mknod
    &sys_unlink, // SYS_unlink
    &sys_link, // SYS_link
    &sys_mkdir, // SYS_mkdir
    &sys_close, // SYS_close
};

// Main syscall handler function
pub fn syscall() void {
    const p = proc.myproc().?;
    const num = p.trapframe.?.a7;
    if (num > 0 and num < syscalls.len) {
        // Use num to lookup the system call function for num, call it,
        // and store its return value in p->trapframe->a0
        p.trapframe.?.a0 = syscalls[num]();
    } else {
        _ = printf.printf("%d %s: unknown sys call %d\n", .{ p.pid, p.name, num });
        p.trapframe.?.a0 = std.math.maxInt(u64);
    }
}
