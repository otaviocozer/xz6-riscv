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

// Fetch the nth word-sized system call argument as a file descriptor
// and return both the descriptor and the corresponding struct file.
fn argfd(n: c_int, pfd: ?*c_int, pf: ?**file.file) c_int {
    var fd = 0;

    syscall.argint(n, &fd);
    if (fd < 0 or fd >= param.NOFILE) {
        return -1;
    }

    const f = proc.myproc().?.ofile[fd] orelse return -1;

    if (pfd != null) {
        pfd.?.* = fd;
    }
    if (pf != null) {
        pf.?.* = f;
    }
    return 0;
}

// Allocate a file descriptor for the given file.
// Takes over file reference from caller on success.
fn fdalloc(f: *file) c_int {
    const p = proc.myproc().?;

    for (0..param.NOFILE) |fd| {
        if (p.ofile[fd] == null) {
            p.ofile[fd] = f;
            return fd;
        }
    }
    return -1;
}

fn sys_dup() u64 {
    var f: *file.file = undefined;

    if (argfd(0, 0, &f) < 0) {
        return -1;
    }
    const fd = fdalloc(f);
    if (fd < 0) {
        return -1;
    }
    file.filedup(f);
    return fd;
}

fn sys_read() u64 {
    var f: *file.file = undefined;
    var n: c_int = 0;
    var p: u64 = 0;

    syscall.argaddr(1, &p);
    syscall.argint(2, &n);
    if (argfd(0, 0, &f) < 0) {
        return -1;
    }
    return file.fileread(f, p, n);
}

fn sys_write() u64 {
    var f: *file.file = undefined;
    var n: c_int = 0;
    var p: u64 = 0;

    syscall.argaddr(1, &p);
    syscall.argint(2, &n);
    if (argfd(0, 0, &f) < 0) {
        return -1;
    }

    return file.filewrite(f, p, n);
}

fn sys_close() u64 {
    var f: *file.file = undefined;
    var fd: c_int = 0;

    if (argfd(0, &fd, &f) < 0) {
        return -1;
    }
    proc.myproc().?.ofile[fd] = null;
    file.fileclose(f);
    return 0;
}

fn sys_fstat() u64 {
    var f: *file.file = undefined;
    var st: u64 = 0; // user pointer to struct stat
    syscall.argaddr(1, &st);
    if (argfd(0, 0, &f) < 0) {
        return -1;
    }
    return file.filestat(f, st);
}

// Create the path new as a link to the same inode as old.
fn sys_link() u64 {
    const name: [fs.DIRSIZ]u8 = undefined;
    const new: [param.MAXPATH]u8 = undefined;
    const old: [param.MAXPATH]u8 = undefined;
    const ip: *file.inode = undefined;

    if (syscall.argstr(0, old, param.MAXPATH) < 0 or syscall.argstr(1, new, param.MAXPATH) < 0) {
        return -1;
    }

    log.begin_op();
    ip = fs.namei(old) orelse {
        log.end_op();
        return -1;
    };

    fs.ilock(ip);
    if (ip.type == stat.T_DIR) {
        fs.iunlockput(ip);
        log.end_op();
        return -1;
    }

    ip.nlink += 1;
    fs.iupdate(ip);
    fs.iunlock(ip);

    _ = bad: {
        const dp = fs.nameiparent(new, name) orelse break :bad;

        fs.ilock(dp);
        if (dp.dev != ip.dev or fs.dirlink(dp, name, ip.inum) < 0) {
            fs.iunlockput(dp);
            break :bad;
        }
        fs.iunlockput(dp);
        fs.iput(ip);

        log.end_op();

        return 0;
    };

    fs.ilock(ip);
    ip.nlink -= 1;
    fs.iupdate(ip);
    fs.iunlockput(ip);
    log.end_op();
    return -1;
}

// Is the directory dp empty except for "." and ".." ?
fn isdirempty(dp: *file.inode) c_int {
    var de: fs.dirent = undefined;

    var off = 2;
    while (off < dp.size) : (off += @sizeOf(@TypeOf(de))) {
        if (fs.readi(dp, 0, @intFromPtr(&de), off, @sizeOf(@TypeOf(de)) != @sizeOf(@TypeOf(de)))) {
            printf.panic("isdirempty: readi");
        }
        if (de.inum != 0) {
            return 0;
        }
    }
    return 1;
}

fn sys_unlink() u64 {
    var ip: *file.inode = undefined;
    var dp: *file.inode = undefined;
    var de: fs.dirent = undefined;
    const name: [fs.DIRSIZ]u8 = undefined;
    const path: [param.MAXPATH]u8 = undefined;
    var off: c_uint = 0;

    if (syscall.argstr(0, path, param.MAXPATH) < 0) {
        return -1;
    }

    log.begin_op();
    dp = fs.nameiparent(path, name) orelse {
        log.end_op();
        return -1;
    };

    fs.ilock(dp);

    _ = bad: {
        // Cannot unlink "." or "..".
        if (fs.namecmp(name, ".") == 0 or fs.namecmp(name, "..") == 0) {
            break :bad;
        }

        ip = fs.dirlookup(dp, name, &off) orelse break :bad;
        fs.ilock(ip);

        if (ip.nlink < 1) {
            printf.panic("unlink: nlink < 1");
        }
        if (ip.type == stat.T_DIR and !isdirempty(ip)) {
            fs.iunlockput(ip);
            break :bad;
        }

        _ = string.memset(&de, 0, @sizeOf(@TypeOf(de)));
        if (fs.writei(dp, 0, @intFromPtr(&de), off, @sizeOf(@TypeOf(de)) != @sizeOf(@TypeOf(de)))) {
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
    };

    fs.iunlockput(dp);
    log.end_op();
    return -1;
}

fn create(path: [*:0]u8, @"type": c_short, major: c_short, minor: c_short) ?*file.inode {
    var ip: ?*file.inode = null;
    var dp: *file.inode = undefined;
    const name: [fs.DIRSIZ]u8 = undefined;

    dp = fs.nameiparent(path, name) orelse {
        return 0;
    };

    fs.ilock(dp);

    ip = fs.dirlookup(dp, name, 0);
    if (ip != null) {
        fs.iunlockput(dp);
        fs.ilock(ip);
        if (@"type" == stat.T_FILE and (ip.type == stat.T_FILE or ip.type == stat.T_DEVICE)) {
            return ip;
        }
        fs.iunlockput(ip);
        return 0;
    }

    ip = fs.ialloc(dp.dev, @"type") orelse {
        fs.iunlockput(dp);
        return 0;
    };

    fs.ilock(ip);
    ip.major = major;
    ip.minor = minor;
    ip.nlink = 1;
    fs.iupdate(ip);

    _ = fail: {
        if (@"type" == stat.T_DIR) { // Create . and .. entries.
            // No ip->nlink++ for ".": avoid cyclic ref count.
            if (fs.dirlink(ip, ".", ip.inum) < 0 or fs.dirlink(ip, "..", dp.inum) < 0)
                break :fail;
        }

        if (fs.dirlink(dp, name, ip.inum) < 0) {
            break :fail;
        }

        if (@"type" == stat.T_DIR) {
            // now that success is guaranteed:
            dp.nlink += 1; // for ".."
            fs.iupdate(dp);
        }

        fs.iunlockput(dp);

        return ip;
    };

    // something went wrong. de-allocate ip.
    ip.nlink = 0;
    fs.iupdate(ip);
    fs.iunlockput(ip);
    fs.iunlockput(dp);
    return 0;
}

fn sys_open() u64 {
    const path: [param.MAXPATH]u8 = undefined;
    var fd: c_int = 0;
    var omode: c_int = 0;
    var f: ?*file.file = null;
    var ip: ?*file.inode = null;
    var n: c_int = 0;

    syscall.argint(1, &omode);
    n = syscall.argstr(0, path, param.MAXPATH);
    if (n < 0) {
        return -1;
    }

    log.begin_op();

    if (omode & fcntl.O_CREATE != 0) {
        ip = create(path, stat.T_FILE, 0, 0);
        if (ip == null) {
            log.end_op();
            return -1;
        }
    } else {
        ip = fs.namei(path) orelse {
            log.end_op();
            return -1;
        };

        fs.ilock(ip);
        if (ip.type == stat.T_DIR and omode != fcntl.O_RDONLY) {
            fs.iunlockput(ip);
            log.end_op();
            return -1;
        }
    }

    if (ip.type == stat.T_DEVICE and (ip.major < 0 or ip.major >= param.NDEV)) {
        fs.iunlockput(ip);
        log.end_op();
        return -1;
    }

    f = file.filealloc() orelse {
        fs.iunlockput(ip);
        log.end_op();
        return -1;
    };
    fd = fdalloc(f);
    if (fd < 0) {
        file.fileclose(f);
        fs.iunlockput(ip);
        log.end_op();
        return -1;
    }

    if (ip.type == stat.T_DEVICE) {
        f.type = .FD_DEVICE;
        f.major = ip.major;
    } else {
        f.type = .FD_INODE;
        f.off = 0;
    }
    f.ip = ip;
    f.readable = !(omode & fcntl.O_WRONLY);
    f.writable = (omode & fcntl.O_WRONLY) or (omode & fcntl.O_RDWR);

    if ((omode & fcntl.O_TRUNC) and ip.type == stat.T_FILE) {
        fs.itrunc(ip);
    }

    fs.iunlock(ip);
    log.end_op();

    return fd;
}

fn sys_mkdir() u64 {
    const path: [param.MAXPATH]u8 = undefined;
    var ip: ?*file.inode = null;

    log.begin_op();
    if (syscall.argstr(0, path, param.MAXPATH) < 0) {
        log.end_op();
        return -1;
    }
    ip = create(path, stat.T_DIR, 0, 0) orelse {
        log.end_op();
        return -1;
    };

    fs.iunlockput(ip);
    log.end_op();
    return 0;
}

pub fn sys_mknod() u64 {
    var ip: *file.inode = undefined;
    const path: [param.MAXPATH]u8 = undefined;
    var major: c_int = 0;
    var minor: c_int = 0;

    log.begin_op();
    syscall.argint(1, &major);
    syscall.argint(2, &minor);

    if (syscall.argstr(0, path, param.MAXPATH) < 0) {
        log.end_op();
        return -1;
    }

    ip = create(path, stat.T_DEVICE, major, minor) orelse {
        log.end_op();
        return -1;
    };

    fs.iunlockput(ip);
    log.end_op();
    return 0;
}

pub fn sys_chdir() u64 {
    const path: [param.MAXPATH]u8 = undefined;
    var ip: *file.inode = undefined;
    const p = proc.myproc().?;

    log.begin_op();
    ip = fs.namei(path);
    if (syscall.argstr(0, path, param.MAXPATH) < 0 or ip == 0) {
        log.end_op();
        return -1;
    }
    fs.ilock(ip);
    if (ip.type != stat.T_DIR) {
        fs.iunlockput(ip);
        log.end_op();
        return -1;
    }
    fs.iunlock(ip);
    fs.iput(p.cwd);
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

pub fn sys_pipe() u64 {
    var fdarray: u64 = 0; // user pointer to array of two integers
    var rf: *file.file = undefined;
    var wf: *file.file = undefined;
    var fd0: c_int = 0;
    var fd1: c_int = 0;
    var p = proc.myproc().?;

    syscall.argaddr(0, &fdarray);
    if (defs.pipealloc(&rf, &wf) < 0) {
        return -1;
    }
    fd0 = fdalloc(rf);
    fd1 = fdalloc(wf);
    if (fd0 < 0 or fd1 < 0) {
        if (fd0 >= 0) {
            p.ofile[fd0] = 0;
        }
        if (fd1 >= 0) {
            p.ofile[fd1] = 0;
        }
        file.fileclose(rf);
        file.fileclose(wf);
        return -1;
    }
    if (vm.copyout(p.pagetable, fdarray, @ptrCast(&fd0), @sizeOf(@TypeOf(fd0))) < 0 or
        vm.copyout(p.pagetable, fdarray + @sizeOf(@TypeOf(fd0)), @ptrCast(&fd1), @sizeOf(@TypeOf(fd1))) < 0)
    {
        p.ofile[fd0] = 0;
        p.ofile[fd1] = 0;
        file.fileclose(rf);
        file.fileclose(wf);
        return -1;
    }
    return 0;
}
