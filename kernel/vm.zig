const riscv = @import("riscv.zig");

//the kernel's page table.
extern var kernel_pagetable: riscv.pagetable_t;

extern fn kvmmake() riscv.pagetable_t;

// Initialize the one kernel_pagetable
pub fn kvminit() void {
    kernel_pagetable = kvmmake();
}
