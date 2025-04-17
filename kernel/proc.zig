const riscv = @import("riscv.zig");
const spinlock = @import("spinlock.zig");
const defs = @import("defs.zig");
const param = @import("param.zig");
const file = @import("file.zig");
const memlayout = @import("memlayout.zig");

// Saved registers for kernel context switches.
pub const context = extern struct {
    ra: u64, // return address
    sp: u64, // stack pointer

    // callee-saved
    s0: u64,
    s1: u64,
    s2: u64,
    s3: u64,
    s4: u64,
    s5: u64,
    s6: u64,
    s7: u64,
    s8: u64,
    s9: u64,
    s10: u64,
    s11: u64,
};

// Per-CPU state.
pub const cpu = struct {
    proc: *proc_t,
    context: context,
    noff: c_int,
    intena: c_int,
};

extern var cpus: cpu[param.NCPU];

// per-process data for the trap handling code in trampoline.S.
// sits in a page by itself just under the trampoline page in the
// user page table. not specially mapped in the kernel page table.
// uservec in trampoline.S saves user registers in the trapframe,
// then initializes registers from the trapframe's
// kernel_sp, kernel_hartid, kernel_satp, and jumps to kernel_trap.
// usertrapret() and userret in trampoline.S set up
// the trapframe's kernel_*, restore user registers from the
// trapframe, switch to the user page table, and enter user space.
// the trapframe includes callee-saved user registers like s0-s11 because the
// return-to-user path via usertrapret() doesn't return through
// the entire kernel call stack.
pub const trapframe = struct {
    kernel_satp: u64, //  0: kernel page table
    kernel_sp: u64, //  8: top of process's kernel stack
    kernel_trap: u64, // 16: usertrap()
    epc: u64, // 24: saved user program counter
    kernel_hartid: u64, // 32: saved kernel tp
    ra: u64, // 40
    sp: u64, // 48
    gp: u64, // 56
    tp: u64, // 64
    t0: u64, // 72
    t1: u64, // 80
    t2: u64, // 88
    s0: u64, // 96
    s1: u64, // 104
    a0: u64, // 112
    a1: u64, // 120
    a2: u64, // 128
    a3: u64, // 136
    a4: u64, // 144
    a5: u64, // 152
    a6: u64, // 160
    a7: u64, // 168
    s2: u64, // 176
    s3: u64, // 184
    s4: u64, // 192
    s5: u64, // 200
    s6: u64, // 208
    s7: u64, // 216
    s8: u64, // 224
    s9: u64, // 232
    s10: u64, // 240
    s11: u64, // 248
    t3: u64, // 256
    t4: u64, // 264
    t5: u64, // 272
    t6: u64, // 280
};

const procstate = enum(c_int) { UNUSED, USED, SLEEPING, RUNNABLE, RUNNING, ZOMBIE };

// Per-process state
const proc_t = extern struct {
    lock: spinlock.spinlock,

    // p->lock must be held when using these:
    state: procstate, // Process state
    chan: ?*anyopaque, // If non-zero, sleeping on chan
    killed: c_int, // If non-zero, have been killed
    xstate: c_int, // Exit status to be returned to parent's wait
    pid: c_int, // Process ID

    // wait_lock must be held when using this:
    parent: ?*proc_t, // Parent process

    // these are private to the process, so p->lock need not be held.
    kstack: u64, // Virtual address of kernel stack
    sz: u64, // Size of process memory (bytes)
    pagetable: riscv.pagetable_t, // User page table
    trapframe: ?*trapframe, // data page for trampoline.S
    context: context, // swtch() here to run process
    ofile: [param.NOFILE]?*file.file, // Open files
    cwd: ?*file.inode, // Current directory
    name: defs.ncstring(15), // Process name (debugging)
};

extern var proc: [param.NPROC]proc_t;

var nextpid: c_int = 1;

extern var pid_lock: spinlock.spinlock;

// helps ensure that wakeups of wait()ing
// parents are not lost. helps obey the
// memory model when using p->parent.
// must be acquired before any p->lock.
extern var wait_lock: spinlock.spinlock;

// Allocate a page for each process's kernel stack.
// Map it high in memory, followed by an invalid
// guard page.
pub extern fn proc_mapstacks(kpgtbl: riscv.pagetable_t) void;

// initialize the proc table.
pub fn procinit() void {
    spinlock.initlock(&pid_lock, "nextpid");
    spinlock.initlock(&wait_lock, "wait_lock");
    var i: u8 = 0;
    while (i < param.NPROC) : (i += 1) {
        var p = &proc[i];
        spinlock.initlock(&p.lock, "proc");
        p.state = .UNUSED;
        p.kstack = memlayout.KSTACK(i);
    }
    return;
}

// Must be called with interrupts disabled,
// to prevent race with process being moved
// to a different CPU.
pub fn cpuid() u64 {
    const id = riscv.r_tp();
    return id;
}
