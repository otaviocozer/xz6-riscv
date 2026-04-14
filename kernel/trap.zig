const printf = @import("printf.zig");
const param = @import("param.zig");
const memlayout = @import("memlayout.zig");
const riscv = @import("riscv.zig");
const spinlock = @import("spinlock.zig");
const proc = @import("proc.zig");
const syscall = @import("syscall.zig");
const plic = @import("plic.zig");
const uart = @import("uart.zig");
const virtio_disk = @import("virtio_disk.zig");

extern var tickslock: spinlock.spinlock;
extern var ticks: c_uint;

var trampoline = @extern([*]u8, .{ .name = "trampoline" }); // trampoline.S
var uservec = @extern([*]u8, .{ .name = "uservec" }); // trampoline.S
var userret = @extern([*]u8, .{ .name = "userret" }); // trampoline.S

// in kernelvec.S, calls kerneltrap().
extern fn kernelvec() void;

pub fn trapinit() void {
    spinlock.initlock(&tickslock, "time");
}

// set up to take exceptions and traps while in the kernel.
pub fn trapinithart() void {
    const kernelvec_addr: u64 = @intFromPtr(&kernelvec);
    riscv.w_stvec(kernelvec_addr);
}

//
// handle an interrupt, exception, or system call from user space.
// called from trampoline.S
//
fn usertrap() void {
    var which_dev: c_int = 0;

    if ((riscv.r_sstatus() & riscv.SSTATUS_SPP) != 0) {
        printf.panic("usertrap: not from user mode");
    }

    // send interrupts and exceptions to kerneltrap(),
    // since we're now in the kernel.
    const kernelvec_addr: u64 = @intFromPtr(&kernelvec);
    riscv.w_stvec(kernelvec_addr);

    const p = proc.myproc().?;

    // save user program counter.
    p.trapframe.?.epc = riscv.r_sepc();

    if (riscv.r_scause() == 8) {
        // system call

        if (proc.killed(p) != 0) {
            proc.exit(-1);
        }

        // sepc points to the ecall instruction,
        // but we want to return to the next instruction.
        p.trapframe.?.epc += 4;

        // an interrupt will change sepc, scause, and sstatus,
        // so enable only now that we're done with those registers.
        riscv.intr_on();

        syscall.syscall();
        // } else if((which_dev = devintr()) != 0){
    } else {
        which_dev = devintr();
        if (which_dev != 0) {
            // ok
        } else {
            _ = printf.printf("usertrap(): unexpected scause 0x%lx pid=%d\n", .{ riscv.r_scause(), p.pid });
            _ = printf.printf("            sepc=0x%lx stval=0x%lx\n", .{ riscv.r_sepc(), riscv.r_stval() });
            proc.setkilled(p);
        }
    }

    if (proc.killed(p) != 0) {
        proc.exit(-1);
    }

    // give up the CPU if this is a timer interrupt.
    if (which_dev == 2) {
        proc.yield();
    }

    usertrapret();
}

//
// return to user space
//
// pub extern fn usertrapret() void;
pub fn usertrapret() void {
    const p = proc.myproc().?;

    // we're about to switch the destination of traps from
    // kerneltrap() to usertrap(), so turn off interrupts until
    // we're back in user space, where usertrap() is correct.
    riscv.intr_off();

    // send syscalls, interrupts, and exceptions to uservec in trampoline.S
    const trampoline_u64: u64 = @intFromPtr(trampoline);
    const uservec_u64: u64 = @intFromPtr(uservec);
    const userret_u64: u64 = @intFromPtr(userret);
    const trampoline_uservec = memlayout.TRAMPOLINE + (uservec_u64 - trampoline_u64);
    riscv.w_stvec(trampoline_uservec);

    // set up trapframe values that uservec will need when
    // the process next traps into the kernel.
    const usertrap_u64: u64 = @intFromPtr(&usertrap);
    p.trapframe.?.kernel_satp = riscv.r_satp(); // kernel page table
    p.trapframe.?.kernel_sp = p.kstack + riscv.PGSIZE; // process's kernel stack
    p.trapframe.?.kernel_trap = usertrap_u64;
    p.trapframe.?.kernel_hartid = riscv.r_tp(); // hartid for cpuid()

    // set up the registers that trampoline.S's sret will use
    // to get to user space.

    // set S Previous Privilege mode to User.
    var x = riscv.r_sstatus();
    x &= ~riscv.SSTATUS_SPP; // clear SPP to 0 for user mode
    x |= riscv.SSTATUS_SPIE; // enable interrupts in user mode
    riscv.w_sstatus(x);

    // set S Exception Program Counter to the saved user pc.
    riscv.w_sepc(p.trapframe.?.epc);

    // tell trampoline.S the user page table to switch to.
    const satp = riscv.MAKE_SATP(p.pagetable.?);

    // jump to userret in trampoline.S at the top of memory, which
    // switches to the user page table, restores user registers,
    // and switches to user mode with sret.
    const trampoline_userret = memlayout.TRAMPOLINE + (userret_u64 - trampoline_u64);
    const trampoline_userret_func: *const fn (u64) callconv(.C) void = @ptrFromInt(trampoline_userret);
    trampoline_userret_func(satp);
}

// interrupts and exceptions from kernel code go here via kernelvec,
// on whatever the current kernel stack is.
fn kerneltrap() void {
    var which_dev: c_int = 0;
    const sepc = riscv.r_sepc();
    const sstatus = riscv.r_sstatus();
    const scause = riscv.r_scause();

    if ((sstatus & riscv.SSTATUS_SPP) == 0) {
        printf.panic("kerneltrap: not from supervisor mode");
    }
    if (riscv.intr_get() != 0) {
        printf.panic("kerneltrap: interrupts enabled");
    }

    which_dev = devintr();
    if (which_dev == 0) {
        // interrupt or trap from an unknown source
        _ = printf.printf("scause=0x%lx sepc=0x%lx stval=0x%lx\n", .{ scause, riscv.r_sepc(), riscv.r_stval() });
        printf.panic("kerneltrap");
    }

    // give up the CPU if this is a timer interrupt.
    if (which_dev == 2 and proc.myproc() != null) {
        proc.yield();
    }

    // the yield() may have caused some traps to occur,
    // so restore trap registers for use by kernelvec.S's sepc instruction.
    riscv.w_sepc(sepc);
    riscv.w_sstatus(sstatus);
}

fn clockintr() void {
    if (proc.cpuid() == 0) {
        spinlock.acquire(&tickslock);
        ticks += 1;
        proc.wakeup(&ticks);
        spinlock.release(&tickslock);
    }

    // ask for the next timer interrupt. this also clears
    // the interrupt request. 1000000 is about a tenth
    // of a second.
    riscv.w_stimecmp(riscv.r_time() + 1000000);
}

// check if it's an external interrupt or software interrupt,
// and handle it.
// returns 2 if timer interrupt,
// 1 if other device,
// 0 if not recognized.
fn devintr() c_int {
    const scause = riscv.r_scause();

    if (scause == 0x8000000000000009) {
        // this is a supervisor external interrupt, via PLIC.

        // irq indicates which device interrupted.
        const irq = plic.plic_claim();

        if (irq == memlayout.UART0_IRQ) {
            uart.uartintr();
        } else if (irq == memlayout.VIRTIO0_IRQ) {
            virtio_disk.virtio_disk_intr();
        } else if (irq != 0) {
            _ = printf.printf("unexpected interrupt irq=%d\n", .{irq});
        }

        // the PLIC allows each device to raise at most one
        // interrupt at a time; tell the PLIC the device is
        // now allowed to interrupt again.
        if (irq != 0) {
            plic.plic_complete(irq);
        }

        return 1;
    } else if (scause == 0x8000000000000005) {
        // timer interrupt.
        clockintr();
        return 2;
    } else {
        return 0;
    }
}
