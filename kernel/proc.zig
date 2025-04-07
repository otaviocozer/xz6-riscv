const riscv = @import("riscv.zig");

// Saved registers for kernel context switches.
const context = struct {
    ra: u64,
    sp: u64,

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

const proc = extern struct {};
// Per-CPU state.
pub const cpu = struct {
    proc: *proc,
    context: context,
    noff: c_int,
    intena: c_int,
};

// Allocate a page for each process's kernel stack.
// Map it high in memory, followed by an invalid
// guard page.
pub extern fn proc_mapstacks(kpgtbl: riscv.pagetable_t) void;

// Must be called with interrupts disabled,
// to prevent race with process being moved
// to a different CPU.
pub fn cpuid() u64 {
    const id = riscv.r_tp();
    return id;
}
