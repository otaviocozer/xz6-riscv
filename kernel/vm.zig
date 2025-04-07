const riscv = @import("riscv.zig");
const kalloc = @import("kalloc.zig");
const memlayout = @import("memlayout.zig");
const proc = @import("proc.zig");

//the kernel's page table.
extern var kernel_pagetable: riscv.pagetable_t;

var etext = @extern([*]u8, .{ .name = "etext" }); // kernel.ld sets this to end of kernel code.

var trampoline = @extern([*]u8, .{ .name = "trampoline" }); // trampoline.S

// extern fn kvmmake() riscv.pagetable_t;
// Make a direct-map page table for the kernel.
fn kvmmake() riscv.pagetable_t {
    var kpgtbl: riscv.pagetable_t = undefined;

    kpgtbl = @alignCast(@ptrCast(kalloc.kalloc()));
    @memset(kpgtbl[0 .. riscv.PGSIZE / 8], 0);

    // uart registers
    kvmmap(
        kpgtbl,
        memlayout.UART0,
        memlayout.UART0,
        riscv.PGSIZE,
        riscv.PTE_R | riscv.PTE_W,
    );

    const etextu64 = @intFromPtr(etext);
    const trampolineu64 = @intFromPtr(trampoline);

    // virtio mmio disk interface
    kvmmap(kpgtbl, memlayout.VIRTIO0, memlayout.VIRTIO0, riscv.PGSIZE, riscv.PTE_R | riscv.PTE_W);

    // PLIC
    kvmmap(kpgtbl, memlayout.PLIC, memlayout.PLIC, 0x4000000, riscv.PTE_R | riscv.PTE_W);

    // map kernel text executable and read-only.
    kvmmap(kpgtbl, memlayout.KERNBASE, memlayout.KERNBASE, etextu64 - memlayout.KERNBASE, riscv.PTE_R | riscv.PTE_X);
    //
    // map kernel data and the physical RAM we'll make use of.
    kvmmap(kpgtbl, etextu64, etextu64, memlayout.PHYSTOP - etextu64, riscv.PTE_R | riscv.PTE_W);

    // map the trampoline for trap entry/exit to
    // the highest virtual address in the kernel.
    kvmmap(kpgtbl, memlayout.TRAMPOLINE, trampolineu64, riscv.PGSIZE, riscv.PTE_R | riscv.PTE_X);

    // allocate and map a kernel stack for each process.
    proc.proc_mapstacks(kpgtbl);

    return kpgtbl;
}

// Initialize the one kernel_pagetable
pub fn kvminit() void {
    kernel_pagetable = kvmmake();
}

// add a mapping to the kernel page table.
// only used when booting.
// does not flush TLB or enable paging.
extern fn kvmmap(kpgtbl: riscv.pagetable_t, va: u64, pa: u64, sz: u64, perm: c_int) void;
