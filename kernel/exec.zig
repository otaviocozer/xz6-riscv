const riscv = @import("riscv.zig");
const file = @import("file.zig");
const vm = @import("vm.zig");
const printf = @import("printf.zig");
const fs = @import("fs.zig");
const log = @import("log.zig");
const proc = @import("proc.zig");
const elf_module = @import("elf.zig");
const param = @import("param.zig");
const string = @import("string.zig");

pub fn flags2perm(flags: c_int) c_int {
    var perm: c_int = 0;
    if (flags & 0x1 != 0) {
        perm = riscv.PTE_X;
    }
    if (flags & 0x2 != 0) {
        perm |= riscv.PTE_W;
    }
    return perm;
}

// Execute a program
pub export fn exec(path: [*:0]u8, argv: [*]?[*:0]u8) c_int {
    var sz: u64 = 0;
    var sp: u64 = 0;
    var stackbase: u64 = 0;
    var ustack: [param.MAXARG]u64 = undefined;
    var elf: elf_module.elfhdr = undefined;
    var ph: elf_module.proghdr = undefined;
    var oldpagetable: ?riscv.pagetable_t = null;
    var pagetable: ?riscv.pagetable_t = null;
    var p = proc.myproc().?;
    var ip: ?*file.inode = null;
    _ = bad: {
        log.begin_op();

        ip = fs.namei(path) orelse {
            log.end_op();
            return -1;
        };
        fs.ilock(ip);

        // Check ELF header
        const size_elf = @sizeOf(@TypeOf(elf));
        if (fs.readi(ip.?, 0, @intFromPtr(&elf), 0, size_elf) != size_elf) {
            break :bad;
        }

        if (elf.magic != elf_module.ELF_MAGIC) {
            break :bad;
        }

        pagetable = proc.proc_pagetable(p) orelse break :bad;

        // Load program into memory.
        var i: c_ushort = 0;
        var off: c_uint = @intCast(elf.phoff);
        const off_inc = @sizeOf(@TypeOf(ph));
        while (i < elf.phnum) : ({
            i += 1;
            off += off_inc;
        }) {
            const ph_size = @sizeOf(@TypeOf(ph));
            if (fs.readi(ip.?, 0, @intFromPtr(&ph), off, ph_size) != ph_size) {
                break :bad;
            }
            if (ph.type != elf_module.ELF_PROG_LOAD) {
                continue;
            }
            if (ph.memsz < ph.filesz) {
                break :bad;
            }
            if (ph.vaddr + ph.memsz < ph.vaddr) {
                break :bad;
            }
            if (ph.vaddr % riscv.PGSIZE != 0) {
                break :bad;
            }
            // keep sz intact on failure so the bad path frees what was already mapped
            const seg_sz = vm.uvmalloc(pagetable.?, sz, ph.vaddr + ph.memsz, flags2perm(@intCast(ph.flags)));
            if (seg_sz == 0) {
                break :bad;
            }
            sz = seg_sz;

            if (loadseg(pagetable.?, ph.vaddr, ip.?, @intCast(ph.off), @intCast(ph.filesz)) < 0) {
                break :bad;
            }
        }

        fs.iunlockput(ip);
        log.end_op();
        ip = null;

        p = proc.myproc().?;
        const oldsz = p.sz;

        // Allocate some pages at the next page boundary.
        // Make the first inaccessible as a stack guard.
        // Use the rest as the user stack.
        sz = riscv.PGROUNDUP(sz);
        const sz1 = vm.uvmalloc(pagetable.?, sz, sz + (param.USERSTACK + 1) * riscv.PGSIZE, riscv.PTE_W);
        if (sz1 == 0) {
            break :bad;
        }

        sz = sz1;
        vm.uvmclear(pagetable.?, sz - (param.USERSTACK + 1) * riscv.PGSIZE);
        sp = sz;
        stackbase = sp - param.USERSTACK * riscv.PGSIZE;

        // Push argument strings, prepare rest of stack in ustack.
        var argc: usize = 0;
        while (argv[argc] != null) : (argc += 1) {
            if (argc >= param.MAXARG) {
                break :bad;
            }
            sp -= @intCast(string.strlen(argv[argc].?) + 1);
            sp -= sp % 16; // riscv sp must be 16-byte aligned
            if (sp < stackbase) {
                break :bad;
            }
            if (vm.copyout(pagetable.?, sp, argv[argc].?, @intCast(string.strlen(argv[argc].?) + 1)) < 0) {
                break :bad;
            }
            ustack[argc] = sp;
        }
        ustack[argc] = 0;

        // push the array of argv[] pointers.
        sp -= (argc + 1) * @sizeOf(u64);
        sp -= sp % 16;
        if (sp < stackbase) {
            break :bad;
        }
        if (vm.copyout(pagetable.?, sp, @ptrCast(&ustack), (argc + 1) * @sizeOf(u64)) < 0) {
            break :bad;
        }

        // arguments to user main(argc, argv)
        // argc is returned via the system call return
        // value, which goes in a0.
        p.trapframe.?.a1 = sp;

        // Save program name for debugging.
        var last = path;
        var s = path;
        while (s[0] != 0) : (s += 1) {
            if (s[0] == '/') {
                last = s + 1;
            }
        }
        _ = string.safestrcpy(&p.name, last, p.name.len);

        // Commit to the user image.
        oldpagetable = p.pagetable;
        p.pagetable = pagetable.?;
        p.sz = sz;
        p.trapframe.?.epc = elf.entry; // initial program counter = main
        p.trapframe.?.sp = sp; // initial stack pointer
        proc.proc_freepagetable(oldpagetable.?, oldsz);

        return @intCast(argc); // this ends up in a0, the first argument to main(argc, argv)

    };
    if (pagetable != null) {
        proc.proc_freepagetable(pagetable.?, sz);
    }
    if (ip != null) {
        fs.iunlockput(ip.?);
        log.end_op();
    }
    return -1;
}

// Static function declaration (would be internal to this module)
fn loadseg(pagetable: riscv.pagetable_t, va: u64, ip: *file.inode, offset: c_uint, sz: c_uint) c_int {
    var i: c_uint = 0;
    var n: c_uint = 0;
    while (i < sz) : (i += riscv.PGSIZE) {
        const pa = vm.walkaddr(pagetable, va + i);
        if (pa == 0) {
            printf.panic("loadseg: address should exist");
        }
        if (sz - i < riscv.PGSIZE) {
            n = sz - i;
        } else {
            n = riscv.PGSIZE;
        }
        if (fs.readi(ip, 0, pa, offset + i, n) != n)
            return -1;
    }

    return 0;
}
