const memlayout = @import("memlayout.zig");
const riscv = @import("riscv.zig");
const proc = @import("proc.zig");
const param = @import("param.zig");

//
// the riscv Platform Level Interrupt Controller (PLIC).
//

pub fn plicinit() void {
    // set desired IRQ priorities non-zero (otherwise disabled).
    const uart_priority: *u32 = @ptrFromInt(memlayout.PLIC + memlayout.UART0_IRQ * 4);
    uart_priority.* = 1;

    const virtio_priority: *u32 = @ptrFromInt(memlayout.PLIC + memlayout.VIRTIO0_IRQ * 4);
    virtio_priority.* = 1;
}

pub fn plicinithart() void {
    const hart = proc.cpuid();

    // set enable bits for this hart's S-mode
    // for the uart and virtio disk.
    const plic_senable: *u32 = @ptrFromInt(memlayout.PLIC_SENABLE(hart));
    plic_senable.* = (1 << memlayout.UART0_IRQ) | (1 << memlayout.VIRTIO0_IRQ);

    // set this hart's S-mode priority threshold to 0.
    const plic_spriority: *u32 = @ptrFromInt(memlayout.PLIC_SPRIORITY(hart));
    plic_spriority.* = 0;
}

// ask the PLIC what interrupt we should serve.
pub fn plic_claim() u32 {
    const hart = proc.cpuid();
    const plic_sclaim: *u32 = @ptrFromInt(memlayout.PLIC_SCLAIM(hart));
    const irq = plic_sclaim.*;
    return irq;
}

// tell the PLIC we've served this IRQ.
pub fn plic_complete(irq: u32) void {
    const hart = proc.cpuid();
    const plic_sclaim: *u32 = @ptrFromInt(memlayout.PLIC_SCLAIM(hart));
    plic_sclaim.* = irq;
}
