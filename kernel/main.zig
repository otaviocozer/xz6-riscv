const std = @import("std");
const riscv = @import("riscv.zig");
const defs = @import("defs.zig");
const proc = @import("proc.zig");
const console = @import("console.zig");
const printf = @import("printf.zig");
const kalloc = @import("kalloc.zig");
const vm = @import("vm.zig");
const trap = @import("trap.zig");
const plic = @import("plic.zig");
const bio = @import("bio.zig");
const fs = @import("fs.zig");
const file = @import("file.zig");

var started: bool = false;

// start() jumps here in supervisor mode on all CPUs.
export fn main() void {
    if (proc.cpuid() == 0) {
        console.consoleinit();
        printf.printfinit();
        _ = printf.printf("\n", .{});
        _ = printf.printf("xz6 kernel is booting\n", .{});
        _ = printf.printf("\n", .{});
        kalloc.kinit(); // physical page allocator
        vm.kvminit(); // create kernel page table
        vm.kvminithart(); // turn on paging
        proc.procinit(); // process table
        trap.trapinit(); // trap vectors
        trap.trapinithart(); // install kernel trap vector
        plic.plicinit(); // set up interrupt controller
        plic.plicinithart(); // ask PLIC for device interrupts
        // defs.binit(); // buffer cache
        bio.binit(); // buffer cache
        defs.iinit(); // inode table
        fs.iinit(); // inode table
        file.fileinit(); // file table
        defs.virtio_disk_init(); // emulated hard disk
        defs.userinit(); // first user process
        @atomicStore(bool, &started, true, .seq_cst);
    } else {
        while (!@atomicLoad(bool, &started, .seq_cst)) {}
        _ = printf.printf("hart %d starting\n", .{proc.cpuid()});
        defs.kvminithart(); // turn on paging
        defs.trapinithart(); // install kernel trap vector
        defs.plicinithart(); // ask PLIC for device interrupts
    }

    defs.scheduler();
}
