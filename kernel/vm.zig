const riscv = @import("riscv.zig");
const kalloc = @import("kalloc.zig");
const memlayout = @import("memlayout.zig");
const proc = @import("proc.zig");
const string = @import("string.zig");
const printf = @import("printf.zig");
const std = @import("std");

//the kernel's page table.
extern var kernel_pagetable: riscv.pagetable_t;

var etext = @extern([*]u8, .{ .name = "etext" }); // kernel.ld sets this to end of kernel code.

var trampoline = @extern([*]u8, .{ .name = "trampoline" }); // trampoline.S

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

// Switch h/w page table register to the kernel's page table,
// and enable paging.
pub fn kvminithart() void {
    // wait for any previous writes to the page table memory to finish.
    riscv.sfence_vma();

    riscv.w_satp(riscv.MAKE_SATP(kernel_pagetable));

    // flush stale entries from the TLB.
    riscv.sfence_vma();
}

// Return the address of the PTE in page table pagetable
// that corresponds to virtual address va.  If alloc!=0,
// create any required page-table pages.
//
// The risc-v Sv39 scheme has three levels of page-table
// pages. A page-table page contains 512 64-bit PTEs.
// A 64-bit virtual address is split into five fields:
//   39..63 -- must be zero.
//   30..38 -- 9 bits of level-2 index.
//   21..29 -- 9 bits of level-1 index.
//   12..20 -- 9 bits of level-0 index.
//    0..11 -- 12 bits of byte offset within the page.
fn walk(pagetable_param: riscv.pagetable_t, va: u64, alloc: c_int) ?*riscv.pte_t {
    var pagetable = pagetable_param;

    if (va >= riscv.MAXVA) {
        printf.panic("walk");
    }

    const levels = [_]u64{ 2, 1 };
    for (levels) |level| {
        const pte = &pagetable[riscv.PX(level, va)];
        if ((pte.* & riscv.PTE_V) != 0) {
            pagetable = @ptrFromInt(riscv.PTE2PA(pte.*));
        } else {
            const alloc_return = kalloc.kalloc();
            if (alloc == 0 or alloc_return == null) {
                return null;
            }
            pagetable = @alignCast(@ptrCast(alloc_return.?));
            _ = string.memset(@ptrCast(pagetable), 0, riscv.PGSIZE);
            pte.* = riscv.PA2PTE(pagetable) | riscv.PTE_V;
        }
    }
    return &pagetable[riscv.PX(0, va)];
}

// Look up a virtual address, return the physical address,
// or 0 if not mapped.
// Can only be used to look up user pages.
fn walkaddr(pagetable: riscv.pagetable_t, va: u64) u64 {
    if (va >= riscv.MAXVA) {
        return 0;
    }

    const pte = walk(pagetable, va, 0) orelse return 0;
    if ((pte.* & riscv.PTE_V) == 0) {
        return 0;
    }
    if ((pte.* & riscv.PTE_U) == 0) {
        return 0;
    }
    return riscv.PTE2PA(pte.*);
}

// add a mapping to the kernel page table.
// only used when booting.
// does not flush TLB or enable paging.
pub fn kvmmap(kpgtbl: riscv.pagetable_t, va: u64, pa: u64, sz: u64, perm: u64) void {
    if (mappages(kpgtbl, va, sz, pa, perm) != 0) {
        printf.panic("kvmmap");
    }
}

// Create PTEs for virtual addresses starting at va that refer to
// physical addresses starting at pa.
// va and size MUST be page-aligned.
// Returns 0 on success, -1 if walk() couldn't
// allocate a needed page-table page.
pub fn mappages(pagetable: riscv.pagetable_t, va: u64, size: u64, pa: u64, perm: u64) c_int {
    var pa_var = pa;

    if ((va % riscv.PGSIZE) != 0) {
        printf.panic("mappages: va not aligned");
    }

    if ((size % riscv.PGSIZE) != 0) {
        printf.panic("mappages: size not aligned");
    }

    if (size == 0) {
        printf.panic("mappages: size");
    }

    var a = va;
    const last = va + size - riscv.PGSIZE;
    while (true) {
        const pte = walk(pagetable, a, 1) orelse return -1;

        if (pte.* & riscv.PTE_V != 0) {
            printf.panic("mappages: remap");
        }
        pte.* = riscv.PA2PTE(pa_var) | perm | riscv.PTE_V;
        if (a == last) {
            break;
        }
        a += riscv.PGSIZE;
        pa_var += riscv.PGSIZE;
    }
    return 0;
}

// Remove npages of mappings starting from va. va must be
// page-aligned. The mappings must exist.
// Optionally free the physical memory.
pub fn uvmunmap(pagetable: riscv.pagetable_t, va: u64, npages: u64, do_free: c_int) void {
    if ((va % riscv.PGSIZE) != 0) {
        printf.panic("uvmunmap: not aligned");
    }

    var a = va;
    while (a < va + npages * riscv.PGSIZE) : (a += riscv.PGSIZE) {
        const pte = walk(pagetable, a, 0) orelse {
            printf.panic("uvmunmap: walk");
        };

        if ((pte.* & riscv.PTE_V) == 0) {
            printf.panic("uvmunmap: not mapped");
        }
        if (riscv.PTE_FLAGS(pte.*) == riscv.PTE_V) {
            printf.panic("uvmunmap: not a leaf");
        }
        if (do_free != 0) {
            const pa = riscv.PTE2PA(pte.*);
            kalloc.kfree(@ptrFromInt(pa));
        }
        pte.* = 0;
    }
}

// create an empty user page table.
// returns 0 if out of memory.
pub fn uvmcreate() ?riscv.pagetable_t {
    const raw_ptr = kalloc.kalloc() orelse return null;
    _ = string.memset(raw_ptr, 0, @intCast(riscv.PGSIZE));
    return @alignCast(@ptrCast(raw_ptr));
}

// Load the user initcode into address 0 of pagetable,
// for the very first process.
// sz must be less than a page.
pub fn uvmfirst(pagetable: riscv.pagetable_t, src: [*]const u8, sz: c_uint) void {
    if (sz >= riscv.PGSIZE) {
        printf.panic("uvmfirst: more than a page");
    }
    const mem = kalloc.kalloc().?;
    _ = string.memset(mem, 0, riscv.PGSIZE);
    _ = mappages(
        pagetable,
        0,
        riscv.PGSIZE,
        @intFromPtr(mem),
        riscv.PTE_W | riscv.PTE_R | riscv.PTE_X | riscv.PTE_U,
    );
    _ = string.memmove(mem, @ptrCast(src), sz);
}

// Allocate PTEs and physical memory to grow process from oldsz to
// newsz, which need not be page aligned.  Returns new size or 0 on error.
fn uvmalloc(pagetable: riscv.pagetable_t, oldsz: u64, newsz: u64, xperm: c_int) u64 {
    // char *mem;
    // uint64 a;

    if (newsz < oldsz) {
        return oldsz;
    }

    const oldsz_rounded = riscv.PGROUNDUP(oldsz);
    var a = oldsz;
    while (a < newsz) : (a += riscv.PGSIZE) {
        const mem = kalloc.kalloc() orelse {
            uvmdealloc(pagetable, a, oldsz_rounded);
            return 0;
        };
        _ = string.memset(mem, 0, riscv.PGSIZE);
        if (mappages(
            pagetable,
            a,
            riscv.PGSIZE,
            @alignCast(@ptrCast(mem)),
            riscv.PTE_R | riscv.PTE_U | xperm,
        ) != 0) {
            kalloc.kfree(mem);
            _ = uvmdealloc(pagetable, a, oldsz_rounded);
            return 0;
        }
    }
    return newsz;
}

// Deallocate user pages to bring the process size from oldsz to
// newsz.  oldsz and newsz need not be page-aligned, nor does newsz
// need to be less than oldsz.  oldsz can be larger than the actual
// process size.  Returns the new process size.
extern fn uvmdealloc(pagetable: riscv.pagetable_t, oldsz: u64, newsz: u64) u64;

// Recursively free page-table pages.
// All leaf mappings must already have been removed.
extern fn freewalk(pagetable: riscv.pagetable_t) void;

// Free user memory pages,
// then free page-table pages.
pub extern fn uvmfree(pagetable: riscv.pagetable_t, sz: u64) void;

// Given a parent process's page table, copy
// its memory into a child's page table.
// Copies both the page table and the
// physical memory.
// returns 0 on success, -1 on failure.
// frees any allocated pages on failure.
extern fn uvmcopy(old: riscv.pagetable_t, new: riscv.pagetable_t, sz: u64) c_int;

// mark a PTE invalid for user access.
// used by exec for the user stack guard page.
extern fn uvmclear(pagetable: riscv.pagetable_t, va: u64) void;

// Copy from kernel to user.
// Copy len bytes from src to virtual address dstva in a given page table.
// Return 0 on success, -1 on error.
pub extern fn copyout(pagetable: riscv.pagetable_t, dstva: u64, src: [*]u8, len: u64) c_int;

// Copy from user to kernel.
// Copy len bytes to dst from virtual address srcva in a given page table.
// Return 0 on success, -1 on error.
extern fn copyin(pagetable: riscv.pagetable_t, dst: [*]u8, srcva: u64, len: u64) c_int;

// Copy a null-terminated string from user to kernel.
// Copy bytes to dst from virtual address srcva in a given page table,
// until a '\0', or max.
// Return 0 on success, -1 on error.
extern fn copyinstr(pagetable: riscv.pagetable_t, dst: [*]u8, srcva: u64, max: u64) c_int;
