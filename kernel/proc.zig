const riscv = @import("riscv.zig");
const spinlock = @import("spinlock.zig");
const defs = @import("defs.zig");
const param = @import("param.zig");
const file = @import("file.zig");
const memlayout = @import("memlayout.zig");
const vm = @import("vm.zig");
const string = @import("string.zig");
const fs = @import("fs.zig");
const kalloc = @import("kalloc.zig");
const printf = @import("printf.zig");
const log = @import("log.zig");
const trap = @import("trap.zig");

// Saved registers for kernel context switches.
pub const context = extern struct {
    ra: u64 = 0, // return address
    sp: u64 = 0, // stack pointer

    // callee-saved
    s0: u64 = 0,
    s1: u64 = 0,
    s2: u64 = 0,
    s3: u64 = 0,
    s4: u64 = 0,
    s5: u64 = 0,
    s6: u64 = 0,
    s7: u64 = 0,
    s8: u64 = 0,
    s9: u64 = 0,
    s10: u64 = 0,
    s11: u64 = 0,
};

// Per-CPU state.
pub const cpu = extern struct {
    proc: ?*proc_t,
    context: context,
    noff: c_int,
    intena: c_int,
};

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
    pagetable: ?riscv.pagetable_t, // User page table
    trapframe: ?*trapframe, // data page for trampoline.S
    context: context, // swtch() here to run process
    ofile: [param.NOFILE]?*file.file, // Open files
    cwd: ?*file.inode, // Current directory
    name: defs.ncstring(15), // Process name (debugging)
};

extern var cpus: [param.NCPU]cpu;
// extern var cpus: [*]cpu;

extern var proc: [param.NPROC]proc_t;
// extern var proc: [*]proc_t;

extern var initproc: *proc_t;

var nextpid: c_int = 1;

extern var pid_lock: spinlock.spinlock;

var trampoline = @extern([*]u8, .{ .name = "trampoline" }); // trampoline.S

// helps ensure that wakeups of wait()ing
// parents are not lost. helps obey the
// memory model when using p->parent.
// must be acquired before any p->lock.
extern var wait_lock: spinlock.spinlock;

// Allocate a page for each process's kernel stack.
// Map it high in memory, followed by an invalid
// guard page.
pub fn proc_mapstacks(kpgtbl: riscv.pagetable_t) void {
    for (0..param.NPROC) |i| {
        const pa = kalloc.kalloc() orelse printf.panic("kalloc");
        const va = memlayout.KSTACK(i);
        vm.kvmmap(kpgtbl, va, @intFromPtr(pa), riscv.PGSIZE, riscv.PTE_R | riscv.PTE_W);
    }
}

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

// Return this CPU's cpu struct.
// Interrupts must be disabled.
pub fn mycpu() *cpu {
    const id = cpuid();
    const c = &cpus[id];
    return c;
}

// Return the current struct proc *, or zero if none.
pub fn myproc() ?*proc_t {
    spinlock.push_off();
    const c = mycpu();
    const p = c.proc;
    spinlock.pop_off();
    return p;
}

pub fn allocpid() c_int {
    spinlock.acquire(&pid_lock);
    const pid = nextpid;
    nextpid = nextpid + 1;
    spinlock.release(&pid_lock);

    return pid;
}

// Look in the process table for an UNUSED proc.
// If found, initialize state required to run in the kernel,
// and return with p->lock held.
// If there are no free procs, or a memory allocation fails, return 0.
// extern fn allocproc() *proc_t;
fn allocproc() ?*proc_t {
    const p = p: {
        for (proc[0..param.NPROC]) |*pi| {
            spinlock.acquire(&pi.lock);
            if (pi.state == .UNUSED) {
                break :p pi;
            }
            spinlock.release(&pi.lock);
        }

        return null;
    };

    p.pid = allocpid();
    p.state = .USED;

    // Allocate a trapframe page.
    if (kalloc.kalloc()) |var_trapframe| {
        p.trapframe = @alignCast(@ptrCast(var_trapframe));
    } else {
        freeproc(p);
        spinlock.release(&p.lock);
        return null;
    }

    // An empty user page table.
    if (proc_pagetable(p)) |var_pagetable| {
        p.pagetable = var_pagetable;
    } else {
        freeproc(p);
        spinlock.release(&p.lock);
        return null;
    }

    // Set up new context to start executing at forkret,
    // which returns to user space.

    p.context = .{};
    p.context.ra = @intFromPtr(&forkret);
    p.context.sp = p.kstack + riscv.PGSIZE;

    return p;
}

// free a proc structure and the data hanging from it,
// including user pages.
// p->lock must be held.
fn freeproc(p: *proc_t) void {
    if (p.trapframe) |var_trapframe| {
        kalloc.kfree(@alignCast(@ptrCast(var_trapframe)));
    }
    p.trapframe = null;
    if (p.pagetable) |var_pagetable| {
        proc_freepagetable(var_pagetable, p.sz);
    }
    p.pagetable = null;
    p.sz = 0;
    p.pid = 0;
    p.parent = null;
    p.name[0] = 0;
    p.chan = null;
    p.killed = 0;
    p.xstate = 0;
    p.state = .UNUSED;
}

// Create a user page table for a given process, with no user memory,
// but with trampoline and trapframe pages.
// extern fn proc_pagetable(p: *proc_t) ?riscv.pagetable_t;
fn proc_pagetable(p: *proc_t) ?riscv.pagetable_t {
    // An empty page table.
    const pagetable = vm.uvmcreate() orelse return null;

    // map the trampoline code (for system call return)
    // at the highest user virtual address.
    // only the supervisor uses it, on the way
    // to/from user space, so not PTE_U.
    if (vm.mappages(pagetable, memlayout.TRAMPOLINE, riscv.PGSIZE, @intFromPtr(trampoline), riscv.PTE_R | riscv.PTE_X) < 0) {
        vm.uvmfree(pagetable, 0);
        return null;
    }

    // map the trapframe page just below the trampoline page, for
    // trampoline.S.
    if (vm.mappages(pagetable, memlayout.TRAPFRAME, riscv.PGSIZE, @intFromPtr(p.trapframe), riscv.PTE_R | riscv.PTE_W) < 0) {
        vm.uvmunmap(pagetable, memlayout.TRAMPOLINE, 1, 0);
        vm.uvmfree(pagetable, 0);
        return null;
    }

    return pagetable;
}

// Free a process's page table, and free the
// physical memory it refers to.
fn proc_freepagetable(pagetable: riscv.pagetable_t, sz: u64) void {
    vm.uvmunmap(pagetable, memlayout.TRAMPOLINE, 1, 0);
    vm.uvmunmap(pagetable, memlayout.TRAPFRAME, 1, 0);
    vm.uvmfree(pagetable, sz);
}

// a user program that calls exec("/init")
// assembled from ../user/initcode.S
// od -t xC ../user/initcode
const initcode = [_]u8{ 0x17, 0x05, 0x00, 0x00, 0x13, 0x05, 0x45, 0x02, 0x97, 0x05, 0x00, 0x00, 0x93, 0x85, 0x35, 0x02, 0x93, 0x08, 0x70, 0x00, 0x73, 0x00, 0x00, 0x00, 0x93, 0x08, 0x20, 0x00, 0x73, 0x00, 0x00, 0x00, 0xef, 0xf0, 0x9f, 0xff, 0x2f, 0x69, 0x6e, 0x69, 0x74, 0x00, 0x00, 0x24, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };

// Set up first user process.
pub fn userinit() void {
    const p = allocproc().?;
    initproc = p;

    // allocate one user page and copy initcode's instructions
    // and data into it.
    vm.uvmfirst(p.pagetable.?, &initcode, @sizeOf(@TypeOf(initcode)));
    p.sz = riscv.PGSIZE;

    // prepare for the very first "return" from kernel to user.
    p.trapframe.?.*.epc = 0; // user program counter
    p.trapframe.?.*.sp = riscv.PGSIZE; // user stack pointer

    _ = string.safestrcpy(&p.name, "initcode", p.name.len);
    p.cwd = fs.namei("/");

    p.state = .RUNNABLE;

    spinlock.release(&p.lock);
}

// Grow or shrink user memory by n bytes.
// Return 0 on success, -1 on failure.
fn growproc(n: c_int) c_int {
    const p = myproc().?;

    var sz = p.sz;
    if (n > 0) {
        if (vm.uvmalloc(p.pagetable, sz, sz + n, riscv.PTE_W)) |new_sz| {
            sz = new_sz;
        } else {
            return -1;
        }
    } else if (n < 0) {
        sz = vm.uvmdealloc(p.pagetable, sz, sz + n);
    }
    p.sz = sz;
    return 0;
}
// Create a new process, copying the parent.
// Sets up child kernel stack to return as if from fork() system call.
fn fork() c_int {
    const p = myproc().?;

    // Allocate process.
    const np = allocproc() orelse return -1;

    // Copy user memory from parent to child.
    if (vm.uvmcopy(p.pagetable, np.pagetable, p.sz) < 0) {
        freeproc(np);
        spinlock.release(&np.lock);
        return -1;
    }
    np.sz = p.sz;

    // copy saved user registers.
    np.trapframe.?.* = p.trapframe.?.*;

    // Cause fork to return 0 in the child.
    np.trapframe.?.a0 = 0;

    // increment reference counts on open file descriptors.
    for (0..param.NOFILE) |i| {
        if (p.ofile[i]) {
            np.ofile[i] = file.filedup(p.ofile[i]);
        }
    }
    np.cwd = fs.idup(p.cwd);
    string.safestrcpy(np.name, p.name, p.name.len);

    const pid = np.pid;
    spinlock.release(&np.lock);

    spinlock.acquire(&wait_lock);
    np.parent = p;
    spinlock.release(&wait_lock);

    spinlock.acquire(&np.lock);
    np.state = .RUNNABLE;
    spinlock.release(&np.lock);

    return pid;
}

// Pass p's abandoned children to init.
// Caller must hold wait_lock.
// extern fn reparent(p: *proc) void ;
fn reparent(p: *proc) void {
    for (proc[0..param.NPROC]) |*pp| {
        if (pp.parent == p) {
            pp.parent = initproc;
            wakeup(initproc);
        }
    }
}

// Exit the current process.  Does not return.
// An exited process remains in the zombie state
// until its parent calls wait().
// extern fn exit(status: c_int) void;
fn exit(status: c_int) noreturn {
    const p = myproc().?;

    if (p == initproc) {
        printf.panic("init exiting");
    }

    // Close all open files.
    for (0..param.NOFILE) |fd| {
        if (p.ofile[fd]) |f| {
            file.fileclose(f);
            p.ofile[fd] = null;
        }
    }

    log.begin_op();
    fs.iput(p.cwd.?);
    log.end_op();
    p.cwd = null;

    spinlock.acquire(&wait_lock);

    // Give any children to init.
    reparent(p);

    // Parent might be sleeping in wait().
    wakeup(p.parent);

    spinlock.acquire(&p.lock);

    p.xstate = status;
    p.state = .ZOMBIE;

    spinlock.release(&wait_lock);

    // Jump into the scheduler, never to return.
    sched();
    printf.panic("zombie exit");
}

// Wait for a child process to exit and return its pid.
// Return -1 if this process has no children.
// extern fn wait(addr: u64) c_int;
fn wait(addr: u64) c_int {
    var havekids = false;
    var pid: c_int = undefined;
    const p = myproc().?;

    spinlock.acquire(&wait_lock);

    while (true) {
        // Scan through table looking for exited children.
        havekids = false;
        for (proc[0..param.NPROC]) |*pp| {
            if (pp.parent == p) {
                // make sure the child isn't still in exit() or swtch().
                spinlock.acquire(pp.lock);

                havekids = true;
                if (pp.state == .ZOMBIE) {
                    // Found one.
                    pid = pp.pid;
                    if (addr != 0 and vm.copyout(p.pagetable.?, addr, @alignCast(@ptrCast(&pp.xstate)), @sizeOf(pp.xstate)) < 0) {
                        spinlock.release(&pp.lock);
                        spinlock.release(&wait_lock);
                        return -1;
                    }
                    freeproc(pp);
                    spinlock.release(&pp.lock);
                    spinlock.release(&wait_lock);
                    return pid;
                }
                spinlock.release(&pp.lock);
            }
        }

        // No point waiting if we don't have any children.
        if (!havekids or killed(p) == 1) {
            spinlock.release(&wait_lock);
            return -1;
        }

        // Wait for a child to exit.
        sleep(p, &wait_lock); //DOC: wait-sleep
    }
}

// Per-CPU process scheduler.
// Each CPU calls scheduler() after setting itself up.
// Scheduler never returns.  It loops, doing:
//  - choose a process to run.
//  - swtch to start running that process.
//  - eventually that process transfers control
//    via swtch back to the scheduler.
pub fn scheduler() void {
    const c = mycpu();

    c.proc = null;

    while (true) {
        // The most recent process to run may have had interrupts
        // turned off; enable them to avoid a deadlock if all
        // processes are waiting.
        riscv.intr_on();

        var found = false;
        for (proc[0..param.NPROC]) |*p| {
            spinlock.acquire(&p.lock);
            if (p.state == .RUNNABLE) {
                // Switch to chosen process.  It is the process's job
                // to release its lock and then reacquire it
                // before jumping back to us.
                p.state = .RUNNING;
                c.proc = p;
                swtch(&c.context, &p.context);

                // Process is done running for now.
                // It should have changed its p->state before coming back.
                c.proc = null;
                found = true;
            }
            spinlock.release(&p.lock);
        }
        if (!found) {
            // nothing to run; stop running on this core until an interrupt.
            riscv.intr_on();
            asm volatile ("wfi");
        }
    }
}

// Switch to scheduler.  Must hold only p->lock
// and have changed proc->state. Saves and restores
// intena because intena is a property of this
// kernel thread, not this CPU. It should
// be proc->intena and proc->noff, but that would
// break in the few places where a lock is held but
// there's no process.
// extern fn sched() void;
fn sched() void {
    const p = myproc().?;

    if (spinlock.holding(&p.lock) == 1)
        printf.panic("sched p->lock");
    if (mycpu().noff != 1)
        printf.panic("sched locks");
    if (p.state == .RUNNING)
        printf.panic("sched running");
    if (riscv.intr_get())
        printf.panic("sched interruptible");

    const intena = mycpu().intena;
    swtch(&p.context, &mycpu().context);
    mycpu().intena = intena;
}

// Give up the CPU for one scheduling round.
// extern fn yield() void;
fn yield() void {
    const p = myproc().?;
    spinlock.acquire(&p.lock);
    p.state = .RUNNABLE;
    sched();
    spinlock.release(&p.lock);
}

// A fork child's very first scheduling by scheduler()
// will swtch to forkret.
// extern fn forkret() void;
var first = true;
fn forkret() void {

    // Still holding p->lock from scheduler.
    spinlock.release(&myproc().?.lock);

    if (first) {
        // File system initialization must be run in the context of a
        // regular process (e.g., because it calls sleep), and thus cannot
        // be run from main().
        fs.fsinit(param.ROOTDEV);

        // ensure other cores see first=0.
        @atomicStore(bool, &first, false, .seq_cst);
    }

    trap.usertrapret();
}

// Atomically release lock and sleep on chan.
// Reacquires lock when awakened.
// extern fn sleep(chan: *anyopaque, lk: *spinlock.spinlock) void;
fn sleep(chan: *anyopaque, lk: *spinlock.spinlock) void {
    const p = myproc().?;

    // Must acquire p->lock in order to
    // change p->state and then call sched.
    // Once we hold p->lock, we can be
    // guaranteed that we won't miss any wakeup
    // (wakeup locks p->lock),
    // so it's okay to release lk.

    spinlock.acquire(&p.lock); //DOC: sleeplock1
    spinlock.release(lk);

    // Go to sleep.
    p.chan = chan;
    p.state = .SLEEPING;

    sched();

    // Tidy up.
    p.chan = 0;

    // Reacquire original lock.
    spinlock.release(&p.lock);
    spinlock.acquire(lk);
}

// Wake up all processes sleeping on chan.
// Must be called without any p->lock.
// extern fn wakeup(chan: *anyopaque) void;
fn wakeup(chan: *anyopaque) void {
    for (proc[0..param.NPROC]) |*p| {
        if (p != myproc()) {
            spinlock.acquire(&p.lock);
            if (p.state == .SLEEPING and p.chan == chan) {
                p.state = .RUNNABLE;
            }
            spinlock.release(&p.lock);
        }
    }
}

// Kill the process with the given pid.
// The victim won't exit until it tries to return
// to user space (see usertrap() in trap.c).
// extern fn kill(pid: c_int) c_int;
fn kill(pid: c_int) c_int {
    for (proc[0..param.NPROC]) |*p| {
        spinlock.acquire(&p.lock);
        if (p.pid == pid) {
            p.killed = 1;
            if (p.state == .SLEEPING) {
                // Wake process from sleep().
                p.state = .RUNNABLE;
            }
            spinlock.release(&p.lock);
            return 0;
        }
        spinlock.release(&p.lock);
    }
    return -1;
}

// extern fn setkilled(p: *proc) void;
fn setkilled(p: *proc) void {
    spinlock.acquire(&p.lock);
    p.killed = 1;
    spinlock.release(&p.lock);
}

// extern fn killed(p: *proc) c_int;
fn killed(p: *proc) c_int {
    spinlock.acquire(&p.lock);
    const k = p.killed;
    spinlock.release(&p.lock);
    return k;
}

// Copy to either a user address, or kernel address,
// depending on usr_dst.
// Returns 0 on success, -1 on error.
// extern fn either_copyout(user_dst: c_int, dst: u64, src: *anyopaque, len: u64) c_int;
fn either_copyout(user_dst: c_int, dst: u64, src: *anyopaque, len: u64) c_int {
    const p = myproc().?;
    if (user_dst) {
        return vm.copyout(p.pagetable, dst, src, len);
    } else {
        string.memmove(@ptrFromInt(dst), src, len);
        return 0;
    }
}

// Copy from either a user address, or kernel address,
// depending on usr_src.
// Returns 0 on success, -1 on error.
// extern fn either_copyin(dst: *anyopaque, user_src: c_int, src: u64, len: u64) c_int;
fn either_copyin(dst: *anyopaque, user_src: c_int, src: u64, len: u64) c_int {
    const p = myproc().?;
    if (user_src) {
        return vm.copyin(p.pagetable, dst, src, len);
    } else {
        string.memmove(dst, @ptrFromInt(src), len);
        return 0;
    }
}

// Print a process listing to console.  For debugging.
// Runs when user types ^P on console.
// No lock to avoid wedging a stuck machine further.
// extern fn procdump() void;
fn procdump() void {
    const states = [_][]const u8{ "unused", "used", "sleep ", "runble", "run", "zombie" };

    var state: []const u8 = undefined;
    printf.printf("\n");
    for (proc[0..param.NPROC]) |*p| {
        switch (p.state) {
            .UNUSED => continue,
            .USED, .SLEEPING, .RUNNABLE, .RUNNING, .ZOMBIE => state = states[@intFromPtr(p.state)],
            else => state = "???",
        }
        printf.printf("%d %s %s", p.pid, state, p.name);
        printf.printf("\n");
    }
}

// swtch.S
extern fn swtch(*context, *context) void;
