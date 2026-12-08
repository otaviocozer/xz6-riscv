const riscv = @import("riscv.zig");
const defs = @import("defs.zig");
const param = @import("param.zig");
const memlayout = @import("memlayout.zig");
const spinlock = @import("spinlock.zig");
const proc = @import("proc.zig");
const syscall = @import("syscall.zig");
const trap = @import("trap.zig");
const printf = @import("printf.zig");

pub export fn sys_exit() u64 {
    var n: c_int = 0;
    syscall.argint(0, &n);
    proc.exit(n);
    return 0; // not reached
}

pub export fn sys_getpid() u64 {
    return @bitCast(@as(i64, proc.myproc().?.pid));
}

pub export fn sys_fork() u64 {
    return @bitCast(@as(i64, proc.fork()));
}

pub export fn sys_wait() u64 {
    var p: u64 = 0;
    syscall.argaddr(0, &p);
    return @bitCast(@as(i64, proc.wait(p)));
}

pub export fn sys_sbrk() u64 {
    var addr: u64 = 0;
    var n: c_int = 0;

    syscall.argint(0, &n);
    addr = proc.myproc().?.sz;
    if (proc.growproc(n) < 0) {
        return @bitCast(@as(i64, -1));
    }
    return addr;
}

pub export fn sys_sleep() u64 {
    var n: c_int = 0;
    var ticks0: c_uint = 0;

    syscall.argint(0, &n);
    if (n < 0) {
        n = 0;
    }
    spinlock.acquire(&trap.tickslock);
    ticks0 = trap.ticks;
    while (trap.ticks - ticks0 < n) {
        if (proc.killed(proc.myproc().?) != 0) {
            spinlock.release(&trap.tickslock);
            return @bitCast(@as(i64, -1));
        }
        proc.sleep(&trap.ticks, &trap.tickslock);
    }
    spinlock.release(&trap.tickslock);
    return 0;
}

pub export fn sys_kill() u64 {
    var pid: c_int = 0;

    syscall.argint(0, &pid);
    return @bitCast(@as(i64, proc.kill(pid)));
}

// return how many clock tick interrupts have occurred
// since start.
pub export fn sys_uptime() u64 {
    var xticks: c_uint = 0;

    spinlock.acquire(&trap.tickslock);
    xticks = trap.ticks;
    spinlock.release(&trap.tickslock);
    return xticks;
}
