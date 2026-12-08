//
// File-system system calls.
// Mostly argument checking, since we don't trust
// user code, and calls into file.c and fs.c.
//

const std = @import("std");
const file = @import("file.zig");
const syscall = @import("syscall.zig");
const param = @import("param.zig");
const proc = @import("proc.zig");
const fs = @import("fs.zig");
const log = @import("log.zig");
const stat = @import("stat.zig");
const printf = @import("printf.zig");
const string = @import("string.zig");
const fcntl = @import("fcntl.zig");
const exec = @import("exec.zig");
const defs = @import("defs.zig");
const kalloc = @import("kalloc.zig");
const riscv = @import("riscv.zig");
const vm = @import("vm.zig");
const pipe = @import("pipe.zig");

// syscalls return u64; C returns -1 as 0xffff...ffff
const ERR: u64 = std.math.maxInt(u64);

// Sign-extend a C int result into the u64 syscall return value, like C does.
inline fn sext(r: c_int) u64 {
    return @bitCast(@as(i64, r));
}

// Fetch the nth word-sized system call argument as a file descriptor
// and return both the descriptor and the corresponding struct file.
fn argfd(n: c_int, pfd: ?*c_int, pf: ?**file.file) c_int {
    var fd: c_int = 0;

    syscall.argint(n, &fd);
    if (fd < 0 or fd >= param.NOFILE) {
        return -1;
    }

    const f = proc.myproc().?.ofile[@intCast(fd)] orelse return -1;

    if (pfd) |p| {
        p.* = fd;
    }
    if (pf) |p| {
        p.* = f;
    }
    return 0;
}

// Allocate a file descriptor for the given file.
// Takes over file reference from caller on success.
fn fdalloc(f: *file.file) c_int {
    const p = proc.myproc().?;

    for (0..param.NOFILE) |fd| {
        if (p.ofile[fd] == null) {
            p.ofile[fd] = f;
            return @intCast(fd);
        }
    }
    return -1;
}

pub fn sys_dup() callconv(.c) u64 {
    var f: *file.file = undefined;

    if (argfd(0, null, &f) < 0) {
        return ERR;
    }
    const fd = fdalloc(f);
    if (fd < 0) {
        return ERR;
    }
    _ = file.filedup(f);
    return sext(fd);
}

pub fn sys_read() callconv(.c) u64 {
    var f: *file.file = undefined;
    var n: c_int = 0;
    var p: u64 = 0;

    syscall.argaddr(1, &p);
    syscall.argint(2, &n);
    if (argfd(0, null, &f) < 0) {
        return ERR;
    }
    return sext(file.fileread(f, p, n));
}

pub fn sys_write() callconv(.c) u64 {
    var f: *file.file = undefined;
    var n: c_int = 0;
    var p: u64 = 0;

    syscall.argaddr(1, &p);
    syscall.argint(2, &n);
    if (argfd(0, null, &f) < 0) {
        return ERR;
    }

    return sext(file.filewrite(f, p, n));
}

pub fn sys_close() callconv(.c) u64 {
    var f: *file.file = undefined;
    var fd: c_int = 0;

    if (argfd(0, &fd, &f) < 0) {
        return ERR;
    }
    proc.myproc().?.ofile[@intCast(fd)] = null;
    file.fileclose(f);
    return 0;
}

pub fn sys_fstat() callconv(.c) u64 {
    var f: *file.file = undefined;
    var st: u64 = 0; // user pointer to struct stat

    syscall.argaddr(1, &st);
    if (argfd(0, null, &f) < 0) {
        return ERR;
    }
    return sext(file.filestat(f, st));
}

// Create the path new as a link to the same inode as old.
pub fn sys_link() callconv(.c) u64 {
    var name: [fs.DIRSIZ:0]u8 = .{0} ** fs.DIRSIZ;
    var new: [param.MAXPATH:0]u8 = undefined;
    var old: [param.MAXPATH:0]u8 = undefined;

    if (syscall.argstr(0, &old, param.MAXPATH) < 0 or syscall.argstr(1, &new, param.MAXPATH) < 0) {
        return ERR;
    }

    log.begin_op();
    const ip = fs.namei(&old) orelse {
        log.end_op();
        return ERR;
    };

    fs.ilock(ip);
    if (ip.type == stat.T_DIR) {
        fs.iunlockput(ip);
        log.end_op();
        return ERR;
    }

    ip.nlink += 1;
    fs.iupdate(ip);
    fs.iunlock(ip);

    bad: {
        const dp = fs.nameiparent(&new, &name) orelse break :bad;

        fs.ilock(dp);
        if (dp.dev != ip.dev or fs.dirlink(dp, &name, ip.inum) < 0) {
            fs.iunlockput(dp);
            break :bad;
        }
        fs.iunlockput(dp);
        fs.iput(ip);

        log.end_op();

        return 0;
    }

    fs.ilock(ip);
    ip.nlink -= 1;
    fs.iupdate(ip);
    fs.iunlockput(ip);
    log.end_op();
    return ERR;
}

// Is the directory dp empty except for "." and ".." ?
fn isdirempty(dp: *file.inode) bool {
    var de: fs.dirent = undefined;

    // skip the "." and ".." entries
    var off: c_uint = 2 * @sizeOf(fs.dirent);
    while (off < dp.size) : (off += @sizeOf(fs.dirent)) {
        if (fs.readi(dp, 0, @intFromPtr(&de), off, @sizeOf(fs.dirent)) != @sizeOf(fs.dirent)) {
            printf.panic("isdirempty: readi");
        }
        if (de.inum != 0) {
            return false;
        }
    }
    return true;
}

pub fn sys_unlink() callconv(.c) u64 {
    var de: fs.dirent = undefined;
    var name: [fs.DIRSIZ:0]u8 = .{0} ** fs.DIRSIZ;
    var path: [param.MAXPATH:0]u8 = undefined;
    var off: c_uint = 0;

    if (syscall.argstr(0, &path, param.MAXPATH) < 0) {
        return ERR;
    }

    log.begin_op();
    const dp = fs.nameiparent(&path, &name) orelse {
        log.end_op();
        return ERR;
    };

    fs.ilock(dp);

    bad: {
        // Cannot unlink "." or "..".
        if (fs.namecmp(&name, ".") == 0 or fs.namecmp(&name, "..") == 0) {
            break :bad;
        }

        const ip = fs.dirlookup(dp, &name, &off) orelse break :bad;
        fs.ilock(ip);

        if (ip.nlink < 1) {
            printf.panic("unlink: nlink < 1");
        }
        if (ip.type == stat.T_DIR and !isdirempty(ip)) {
            fs.iunlockput(ip);
            break :bad;
        }

        _ = string.memset(&de, 0, @sizeOf(fs.dirent));
        if (fs.writei(dp, 0, @intFromPtr(&de), off, @sizeOf(fs.dirent)) != @sizeOf(fs.dirent)) {
            printf.panic("unlink: writei");
        }
        if (ip.type == stat.T_DIR) {
            dp.nlink -= 1;
            fs.iupdate(dp);
        }
        fs.iunlockput(dp);

        ip.nlink -= 1;
        fs.iupdate(ip);
        fs.iunlockput(ip);

        log.end_op();

        return 0;
    }

    fs.iunlockput(dp);
    log.end_op();
    return ERR;
}

fn create(path: [*:0]const u8, @"type": c_short, major: c_short, minor: c_short) ?*file.inode {
    var name: [fs.DIRSIZ:0]u8 = .{0} ** fs.DIRSIZ;

    const dp = fs.nameiparent(path, &name) orelse return null;

    fs.ilock(dp);

    if (fs.dirlookup(dp, &name, null)) |ip| {
        fs.iunlockput(dp);
        fs.ilock(ip);
        if (@"type" == stat.T_FILE and (ip.type == stat.T_FILE or ip.type == stat.T_DEVICE)) {
            return ip;
        }
        fs.iunlockput(ip);
        return null;
    }

    const ip = fs.ialloc(dp.dev, @"type") orelse {
        fs.iunlockput(dp);
        return null;
    };

    fs.ilock(ip);
    ip.major = major;
    ip.minor = minor;
    ip.nlink = 1;
    fs.iupdate(ip);

    fail: {
        if (@"type" == stat.T_DIR) { // Create . and .. entries.
            // No ip->nlink++ for ".": avoid cyclic ref count.
            if (fs.dirlink(ip, ".", ip.inum) < 0 or fs.dirlink(ip, "..", dp.inum) < 0) {
                break :fail;
            }
        }

        if (fs.dirlink(dp, &name, ip.inum) < 0) {
            break :fail;
        }

        if (@"type" == stat.T_DIR) {
            // now that success is guaranteed:
            dp.nlink += 1; // for ".."
            fs.iupdate(dp);
        }

        fs.iunlockput(dp);

        return ip;
    }

    // something went wrong. de-allocate ip.
    ip.nlink = 0;
    fs.iupdate(ip);
    fs.iunlockput(ip);
    fs.iunlockput(dp);
    return null;
}

pub fn sys_open() callconv(.c) u64 {
    var path: [param.MAXPATH:0]u8 = undefined;
    var omode: c_int = 0;

    syscall.argint(1, &omode);
    if (syscall.argstr(0, &path, param.MAXPATH) < 0) {
        return ERR;
    }

    log.begin_op();

    var ip: *file.inode = undefined;
    if ((omode & fcntl.O_CREATE) != 0) {
        ip = create(&path, stat.T_FILE, 0, 0) orelse {
            log.end_op();
            return ERR;
        };
    } else {
        ip = fs.namei(&path) orelse {
            log.end_op();
            return ERR;
        };

        fs.ilock(ip);
        if (ip.type == stat.T_DIR and omode != fcntl.O_RDONLY) {
            fs.iunlockput(ip);
            log.end_op();
            return ERR;
        }
    }

    if (ip.type == stat.T_DEVICE and (ip.major < 0 or ip.major >= param.NDEV)) {
        fs.iunlockput(ip);
        log.end_op();
        return ERR;
    }

    const f = file.filealloc() orelse {
        fs.iunlockput(ip);
        log.end_op();
        return ERR;
    };
    const fd = fdalloc(f);
    if (fd < 0) {
        file.fileclose(f);
        fs.iunlockput(ip);
        log.end_op();
        return ERR;
    }

    if (ip.type == stat.T_DEVICE) {
        f.type = .FD_DEVICE;
        f.major = ip.major;
    } else {
        f.type = .FD_INODE;
        f.off = 0;
    }
    f.ip = ip;
    f.readable = @intFromBool((omode & fcntl.O_WRONLY) == 0);
    f.writable = @intFromBool((omode & fcntl.O_WRONLY) != 0 or (omode & fcntl.O_RDWR) != 0);

    if ((omode & fcntl.O_TRUNC) != 0 and ip.type == stat.T_FILE) {
        fs.itrunc(ip);
    }

    fs.iunlock(ip);
    log.end_op();

    return sext(fd);
}

pub fn sys_mkdir() callconv(.c) u64 {
    var path: [param.MAXPATH:0]u8 = undefined;

    log.begin_op();
    if (syscall.argstr(0, &path, param.MAXPATH) < 0) {
        log.end_op();
        return ERR;
    }
    const ip = create(&path, stat.T_DIR, 0, 0) orelse {
        log.end_op();
        return ERR;
    };

    fs.iunlockput(ip);
    log.end_op();
    return 0;
}

pub fn sys_mknod() callconv(.c) u64 {
    var path: [param.MAXPATH:0]u8 = undefined;
    var major: c_int = 0;
    var minor: c_int = 0;

    log.begin_op();
    syscall.argint(1, &major);
    syscall.argint(2, &minor);

    if (syscall.argstr(0, &path, param.MAXPATH) < 0) {
        log.end_op();
        return ERR;
    }

    // C passes int to a short parameter, which truncates
    const ip = create(&path, stat.T_DEVICE, @truncate(major), @truncate(minor)) orelse {
        log.end_op();
        return ERR;
    };

    fs.iunlockput(ip);
    log.end_op();
    return 0;
}

pub fn sys_chdir() callconv(.c) u64 {
    var path: [param.MAXPATH:0]u8 = undefined;
    const p = proc.myproc().?;

    log.begin_op();
    if (syscall.argstr(0, &path, param.MAXPATH) < 0) {
        log.end_op();
        return ERR;
    }
    const ip = fs.namei(&path) orelse {
        log.end_op();
        return ERR;
    };
    fs.ilock(ip);
    if (ip.type != stat.T_DIR) {
        fs.iunlockput(ip);
        log.end_op();
        return ERR;
    }
    fs.iunlock(ip);
    fs.iput(p.cwd.?);
    log.end_op();
    p.cwd = ip;
    return 0;
}

pub fn sys_exec() callconv(.c) u64 {
    var path: [param.MAXPATH:0]u8 = undefined;
    var argv: [param.MAXARG]?[*:0]u8 = undefined;
    var i: usize = 0;
    var uargv: u64 = 0;
    var uarg: u64 = 0;

    syscall.argaddr(1, &uargv);
    if (syscall.argstr(0, &path, param.MAXPATH) < 0) {
        return std.math.maxInt(u64);
    }
    bad: {
        _ = string.memset(@ptrCast(@alignCast(&argv)), 0, @sizeOf(@TypeOf(argv)));
        while (true) {
            if (i >= defs.NELEM(argv)) {
                break :bad;
            }
            const u64_helper: u64 = @intCast(@sizeOf(u64) * i);
            if (syscall.fetchaddr(uargv + u64_helper, &uarg) < 0) {
                break :bad;
            }
            if (uarg == 0) {
                argv[i] = null;
                break;
            }
            const k = kalloc.kalloc();
            if (k == null) {
                break :bad;
            } else {
                argv[i] = @ptrCast(@alignCast(k.?));
            }

            if (syscall.fetchstr(uarg, argv[i].?, riscv.PGSIZE) < 0) {
                break :bad;
            }
            i += 1;
        }

        const ret = exec.exec(&path, argv[0..].ptr);

        i = 0;
        while (i < defs.NELEM(argv) and argv[i] != null) {
            kalloc.kfree(argv[i].?);
            i += 1;
        }
        return @bitCast(@as(i64, ret)); // sign-extend like C: -1 -> 0xffff...ffff
    }

    i = 0;
    while (i < defs.NELEM(argv) and argv[i] != null) {
        kalloc.kfree(argv[i].?);
        i += 1;
    }
    return std.math.maxInt(u64);
}

pub fn sys_pipe() callconv(.c) u64 {
    var fdarray: u64 = 0; // user pointer to array of two integers
    var rf_opt: ?*file.file = null;
    var wf_opt: ?*file.file = null;
    const p = proc.myproc().?;

    syscall.argaddr(0, &fdarray);
    if (pipe.pipealloc(&rf_opt, &wf_opt) < 0) {
        return ERR;
    }
    const rf = rf_opt.?;
    const wf = wf_opt.?;

    // like C's `||`: only allocate fd1 if fd0 succeeded
    var fd0: c_int = fdalloc(rf);
    var fd1: c_int = -1;
    if (fd0 >= 0) {
        fd1 = fdalloc(wf);
    }
    if (fd0 < 0 or fd1 < 0) {
        if (fd0 >= 0) {
            p.ofile[@intCast(fd0)] = null;
        }
        file.fileclose(rf);
        file.fileclose(wf);
        return ERR;
    }
    if (vm.copyout(p.pagetable.?, fdarray, @ptrCast(&fd0), @sizeOf(c_int)) < 0 or
        vm.copyout(p.pagetable.?, fdarray + @sizeOf(c_int), @ptrCast(&fd1), @sizeOf(c_int)) < 0)
    {
        p.ofile[@intCast(fd0)] = null;
        p.ofile[@intCast(fd1)] = null;
        file.fileclose(rf);
        file.fileclose(wf);
        return ERR;
    }
    return 0;
}
