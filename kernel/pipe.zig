const spinlock = @import("spinlock.zig");
const file = @import("file.zig");
const kalloc = @import("kalloc.zig");
const proc = @import("proc.zig");
const vm = @import("vm.zig");
const string = @import("string.zig");

const PIPESIZE = 512;

pub const pipe = extern struct {
    lock: spinlock.spinlock,
    data: [PIPESIZE]u8, // char array becomes u8 array in Zig
    nread: u32, // number of bytes read
    nwrite: u32, // number of bytes written
    readopen: i32, // read fd is still open
    writeopen: i32, // write fd is still open
};

pub export fn pipealloc(f0: *?*file.file, f1: *?*file.file) c_int {
    // struct pipe *pi;
    var maybe_pi: ?*pipe = null;

    f0.* = null;
    f1.* = null;
    _ = bad: {
        f0.* = file.filealloc();
        f1.* = file.filealloc();
        if (f0.* == null or f1.* == null) {
            break :bad;
        }

        if (kalloc.kalloc()) |var_kalloc| {
            maybe_pi = @alignCast(@ptrCast(var_kalloc));
        } else {
            break :bad;
        }

        const pi = maybe_pi.?;

        pi.readopen = 1;
        pi.writeopen = 1;
        pi.nwrite = 0;
        pi.nread = 0;
        spinlock.initlock(&pi.lock, "pipe");
        f0.*.?.type = .FD_PIPE;
        f0.*.?.readable = 1;
        f0.*.?.writable = 0;
        f0.*.?.pipe = pi;
        f1.*.?.type = .FD_PIPE;
        f1.*.?.readable = 0;
        f1.*.?.writable = 1;
        f1.*.?.pipe = pi;
        return 0;
    };

    if (maybe_pi != null) {
        kalloc.kfree(@alignCast(@ptrCast(maybe_pi.?)));
    }
    if (f0.* != null) {
        file.fileclose(f0.*.?);
    }
    if (f1.* != null) {
        file.fileclose(f1.*.?);
    }
    return -1;
}

pub export fn pipeclose(pi: *pipe, writable: c_int) void {
    spinlock.acquire(&pi.lock);
    if (writable != 0) {
        pi.writeopen = 0;
        proc.wakeup(&pi.nread);
    } else {
        pi.readopen = 0;
        proc.wakeup(&pi.nwrite);
    }
    if (pi.readopen == 0 and pi.writeopen == 0) {
        spinlock.release(&pi.lock);
        kalloc.kfree(@alignCast(@ptrCast(pi)));
    } else spinlock.release(&pi.lock);
}

pub export fn pipewrite(pi: *pipe, addr: u64, n: c_int) c_int {
    var i: u64 = 0;
    const pr = proc.myproc().?;

    spinlock.acquire(&pi.lock);
    while (i < n) {
        if (pi.readopen == 0 or proc.killed(pr) != 0) {
            spinlock.release(&pi.lock);
            return -1;
        }
        if (pi.nwrite == pi.nread + PIPESIZE) { //DOC: pipewrite-full
            proc.wakeup(&pi.nread);
            proc.sleep(&pi.nwrite, &pi.lock);
        } else {
            var ch: u8 = undefined;
            if (vm.copyin(pr.pagetable.?, @alignCast(@ptrCast(&ch)), addr + i, 1) == -1) {
                break;
            }
            pi.data[pi.nwrite % PIPESIZE] = ch;
            pi.nwrite += 1;
            i += 1;
        }
    }
    proc.wakeup(&pi.nread);
    spinlock.release(&pi.lock);

    return @intCast(i);
}

pub export fn piperead(pi: *pipe, addr: u64, n: c_int) c_int {
    var i: u64 = 0;
    const pr = proc.myproc().?;
    var ch: u8 = 0;

    spinlock.acquire(&pi.lock);
    while (pi.nread == pi.nwrite and pi.writeopen != 0) { //DOC: pipe-empty
        if (proc.killed(pr) != 0) {
            spinlock.release(&pi.lock);
            return -1;
        }
        proc.sleep(&pi.nread, &pi.lock); //DOC: piperead-sleep
    }
    while (i < n) {
        if (pi.nread == pi.nwrite) {
            break;
        }
        ch = pi.data[pi.nread % PIPESIZE];
        pi.nread += 1;
        if (vm.copyout(pr.pagetable.?, addr + i, @alignCast(@ptrCast(&ch)), 1) == -1) {
            break;
        }
        i += 1;
    }
    proc.wakeup(&pi.nwrite); //DOC: piperead-wakeup
    spinlock.release(&pi.lock);
    return @intCast(i);
}
