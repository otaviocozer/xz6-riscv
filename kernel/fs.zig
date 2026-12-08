// On-disk file system format.
// Both the kernel and user programs use this header file.

//TODO: REDO THIS FILE, LOTS OF WEIRD INT CONVERTIONS
const spinlock = @import("spinlock.zig");
const sleeplock = @import("sleeplock.zig");
const param = @import("param.zig");
const file = @import("file.zig");
const stat = @import("stat.zig");
const bio = @import("bio.zig");
const string = @import("string.zig");
const printf = @import("printf.zig");
const log = @import("log.zig");
const buf = @import("buf.zig");
const proc = @import("proc.zig");
const std = @import("std");

pub const ROOTINO = 1; // root i-number
pub const BSIZE = 1024; // block size

// Disk layout:
// [ boot block | super block | log | inode blocks |
//                                          free bit map | data blocks]
//
// mkfs computes the super block and builds an initial file system. The
// super block describes the disk layout:
pub const superblock = extern struct {
    magic: c_uint, // Must be FSMAGIC
    size: c_uint, // Size of file system image (blocks)
    nblocks: c_uint, // Number of data blocks
    ninodes: c_uint, // Number of inodes.
    nlog: c_uint, // Number of log blocks
    logstart: c_uint, // Block number of first log block
    inodestart: c_uint, // Block number of first inode block
    bmapstart: c_uint, // Block number of first free map block
};

const FSMAGIC = 0x10203040;

pub const NDIRECT = 12;
pub const NINDIRECT = (BSIZE / @sizeOf(c_uint));
const MAXFILE = (NDIRECT + NINDIRECT);

// On-disk inode structure
const dinode = extern struct {
    type: c_short, // File type
    major: c_short, // Major device number (T_DEVICE only)
    minor: c_short, // Minor device number (T_DEVICE only)
    nlink: c_short, // Number of links to inode in file system
    size: c_uint, // Size of file (bytes)
    addrs: [NDIRECT + 1]c_uint, // Data block addresses
};

// Inodes per block.
const IPB = (BSIZE / @sizeOf(dinode));

// Block containing inode i
pub inline fn IBLOCK(i: c_uint, sb_param: superblock) c_uint {
    return ((i) / IPB + sb_param.inodestart);
}

// Bitmap bits per block
const BPB = (BSIZE * 8);

// Block of free map containing bit for block b
pub inline fn BBLOCK(b: c_uint, sb_var: superblock) c_uint {
    return ((b) / BPB + sb_var.bmapstart);
}

// Directory is a file containing a sequence of dirent structures.
pub const DIRSIZ = 14;

pub const dirent = extern struct {
    inum: c_ushort,
    name: [DIRSIZ]c_char,
};

// File system implementation.  Five layers:
//   + Blocks: allocator for raw disk blocks.
//   + Log: crash recovery for multi-step updates.
//   + Files: inode allocator, reading, writing, metadata.
//   + Directories: inode with special contents (list of other inodes!)
//   + Names: paths like /usr/rtm/xv6/fs.c for convenient naming.
//
// This file contains the low-level file system manipulation
// routines.  The (higher-level) system call implementations
// are in sysfile.c.

pub inline fn min(a: anytype, b: anytype) @TypeOf(a, b) {
    return if (a < b) a else b;
}
// there should be one superblock per disk device, but we run with
// only one device
var sb: superblock = undefined;

/// Read the super block.
fn readsb(dev: c_int, sb_var: *superblock) void {
    const bp = bio.bread(@intCast(dev), 1);
    _ = string.memmove(@alignCast(@ptrCast(sb_var)), @alignCast(@ptrCast(&bp.data)), @sizeOf(@TypeOf(sb_var.*)));
    bio.brelse(bp);
}

// Init fs
pub fn fsinit(dev: c_int) void {
    readsb(dev, &sb);
    if (sb.magic != FSMAGIC) {
        printf.panic("invalid file system");
    }
    log.initlog(dev, &sb);
}

// Zero a block.
fn bzero(dev: c_int, bno: c_int) void {
    const bp = bio.bread(@intCast(dev), @intCast(bno));
    _ = string.memset(@alignCast(@ptrCast(&bp.data)), 0, BSIZE);
    log.log_write(bp);
    bio.brelse(bp);
}

// Blocks.

// Allocate a zeroed disk block.
// returns 0 if out of disk space.
pub fn balloc(dev: c_uint) c_uint {
    var b: c_int = 0;
    while (b < sb.size) : (b += BPB) {
        const bp = bio.bread(dev, BBLOCK(@intCast(b), sb));

        var bi: c_int = 0;
        while (bi < BPB and b + bi < sb.size) : (bi += 1) {
            var m: c_char = 1;
            const temp: u8 = @intCast(@mod(bi, 8)); //TODO: Look into this convertions
            const lhs: u3 = @truncate(temp);

            m = m << (lhs);

            const idx: usize = @intCast(@divTrunc(bi, 8)); //TODO: Look into this onte first
            if ((bp.data[idx] & m) == 0) { // Is block free?
                bp.data[idx] |= m;
                log.log_write(bp);
                bio.brelse(bp);
                bzero(@intCast(dev), b + bi);
                return @intCast(b + bi);
            }
        }
        bio.brelse(bp);
    }
    _ = printf.printf("balloc: out of blocks\n", .{});
    return 0;
}

// Free a disk block.
fn bfree(dev: c_int, b: c_uint) void {
    const bp = bio.bread(@intCast(dev), BBLOCK(b, sb));
    const bi = b % BPB;
    var m: c_char = 1;
    m = m <<| (bi % 8);
    if ((bp.data[bi / 8] & m) == 0) {
        printf.panic("freeing free block");
    }
    bp.data[bi / 8] &= ~m;
    log.log_write(bp);
    bio.brelse(bp);
}

// Inodes.
//
// An inode describes a single unnamed file.
// The inode disk structure holds metadata: the file's type,
// its size, the number of links referring to it, and the
// list of blocks holding the file's content.
//
// The inodes are laid out sequentially on disk at block
// sb.inodestart. Each inode has a number, indicating its
// position on the disk.
//
// The kernel keeps a table of in-use inodes in memory
// to provide a place for synchronizing access
// to inodes used by multiple processes. The in-memory
// inodes include book-keeping information that is
// not stored on disk: ip->ref and ip->valid.
//
// An inode and its in-memory representation go through a
// sequence of states before they can be used by the
// rest of the file system code.
//
// * Allocation: an inode is allocated if its type (on disk)
//   is non-zero. ialloc() allocates, and iput() frees if
//   the reference and link counts have fallen to zero.
//
// * Referencing in table: an entry in the inode table
//   is free if ip->ref is zero. Otherwise ip->ref tracks
//   the number of in-memory pointers to the entry (open
//   files and current directories). iget() finds or
//   creates a table entry and increments its ref; iput()
//   decrements ref.
//
// * Valid: the information (type, size, &c) in an inode
//   table entry is only correct when ip->valid is 1.
//   ilock() reads the inode from
//   the disk and sets ip->valid, while iput() clears
//   ip->valid if ip->ref has fallen to zero.
//
// * Locked: file system code may only examine and modify
//   the information in an inode and its content if it
//   has first locked the inode.
//
// Thus a typical sequence is:
//   ip = iget(dev, inum)
//   ilock(ip)
//   ... examine and modify ip->xxx ...
//   iunlock(ip)
//   iput(ip)
//
// ilock() is separate from iget() so that system calls can
// get a long-term reference to an inode (as for an open file)
// and only lock it for short periods (e.g., in read()).
// The separation also helps avoid deadlock and races during
// pathname lookup. iget() increments ip->ref so that the inode
// stays in the table and pointers to it remain valid.
//
// Many internal file system functions expect the caller to
// have locked the inodes involved; this lets callers create
// multi-step atomic operations.
//
// The itable.lock spin-lock protects the allocation of itable
// entries. Since ip->ref indicates whether an entry is free,
// and ip->dev and ip->inum indicate which i-node an entry
// holds, one must hold itable.lock while using any of those fields.
//
// An ip->lock sleep-lock protects all ip-> fields other than ref,
// dev, and inum.  One must hold ip->lock in order to
// read or write that inode's ip->valid, ip->size, ip->type, &c.

var itable: extern struct {
    lock: spinlock.spinlock,
    inode: [param.NINODE]file.inode,
} = undefined;

pub fn iinit() void {
    spinlock.initlock(&itable.lock, "itable");
    for (&itable.inode) |*inode| {
        sleeplock.initsleeplock(&inode.lock, "inode");
    }
}

// Allocate an inode on device dev.
// Mark it as allocated by  giving it type type.
// Returns an unlocked but allocated and referenced inode,
// or NULL if there is no free inode.
pub fn ialloc(dev: c_uint, var_type: c_short) ?*file.inode {
    var inum: c_uint = 1;
    while (inum < sb.ninodes) : (inum += 1) {
        const bp = bio.bread(dev, IBLOCK(inum, sb));
        const dinodes: [*]dinode = @ptrCast(&bp.data);
        const dip = &dinodes[inum % IPB]; // pointer into the buffer, not a copy
        if (dip.type == 0) { // a free inode
            _ = string.memset(@ptrCast(dip), 0, @sizeOf(dinode));
            dip.type = var_type;
            log.log_write(bp); // mark it allocated on the disk
            bio.brelse(bp);
            return iget(dev, inum);
        }
        bio.brelse(bp);
    }
    _ = printf.printf("ialloc: no inodes\n", .{});
    return null;
}

// Copy a modified in-memory inode to disk.
// Must be called after every change to an ip->xxx field
// that lives on disk.
// Caller must hold ip->lock.
pub fn iupdate(ip: *file.inode) void {
    const bp = bio.bread(ip.dev, IBLOCK(ip.inum, sb));
    const dinodes: [*]dinode = @ptrCast(bp.data[0..bp.data.len].ptr);
    var dip = &dinodes[ip.inum % IPB];
    dip.type = ip.type;
    dip.major = ip.major;
    dip.minor = ip.minor;
    dip.nlink = ip.nlink;
    dip.size = ip.size;
    _ = string.memmove(@ptrCast(&dip.addrs), @ptrCast(&ip.addrs), @sizeOf(@TypeOf(ip.addrs)));
    log.log_write(bp);
    bio.brelse(bp);
}

// Find the inode with number inum on device dev
// and return the in-memory copy. Does not lock
// the inode and does not read it from disk.
fn iget(dev: c_uint, inum: c_uint) *file.inode {
    spinlock.acquire(&itable.lock);

    // Is the inode already in the table?
    var empty: ?*file.inode = null;
    for (itable.inode[0..param.NINODE]) |*ip| {
        if (ip.ref > 0 and ip.dev == dev and ip.inum == inum) {
            ip.ref += 1;
            spinlock.release(&itable.lock);
            return ip;
        }
        if (empty == null and ip.ref == 0) // Remember empty slot.
            empty = ip;
    }

    // Recycle an inode entry.
    if (empty == null) {
        printf.panic("iget: no inodes");
    }

    const ip = empty.?;
    ip.dev = dev;
    ip.inum = inum;
    ip.ref = 1;
    ip.valid = 0;
    spinlock.release(&itable.lock);

    return ip;
}

// Find the inode with number inum on device dev
// and return the in-memory copy. Does not lock
// the inode and does not read it from disk.
// Note: This was static in C, making it extern for completeness

// Increment reference count for ip.
// Returns ip to enable ip = idup(ip1) idiom.
pub fn idup(ip: *file.inode) *file.inode {
    spinlock.acquire(&itable.lock);
    ip.ref += 1;
    spinlock.release(&itable.lock);
    return ip;
}

// Lock the given inode.
// Reads the inode from disk if necessary.
pub fn ilock(ip: ?*file.inode) void {
    if (ip == null or ip.?.ref < 1) {
        printf.panic("ilock");
    }

    sleeplock.acquiresleep(&ip.?.lock);

    if (ip.?.valid == 0) {
        const bp = bio.bread(ip.?.dev, IBLOCK(ip.?.inum, sb));
        const dinodes: [*]dinode = @ptrCast(&bp.data);
        const dip = dinodes[ip.?.inum % IPB];
        ip.?.type = dip.type;
        ip.?.major = dip.major;
        ip.?.minor = dip.minor;
        ip.?.nlink = dip.nlink;
        ip.?.size = dip.size;
        _ = string.memmove(@ptrCast(&ip.?.addrs), @ptrCast(&dip.addrs), @sizeOf(@TypeOf(ip.?.addrs)));
        bio.brelse(bp);
        ip.?.valid = 1;
        if (ip.?.type == 0)
            printf.panic("ilock: no type");
    }
}

// Unlock the given inode.
pub fn iunlock(ip: ?*file.inode) void {
    if (ip == null or !sleeplock.holdingsleep(&ip.?.lock) or ip.?.ref < 1) {
        printf.panic("iunlock");
    }

    sleeplock.releasesleep(&ip.?.lock);
}

// Drop a reference to an in-memory inode.
// If that was the last reference, the inode table entry can
// be recycled.
// If that was the last reference and the inode has no links
// to it, free the inode (and its content) on disk.
// All calls to iput() must be inside a transaction in
// case it has to free the inode.
pub fn iput(ip: *file.inode) void {
    spinlock.acquire(&itable.lock);

    if (ip.ref == 1 and ip.valid != 0 and ip.nlink == 0) {
        // inode has no links and no other references: truncate and free.

        // ip->ref == 1 means no other process can have ip locked,
        // so this acquiresleep() won't block (or deadlock).
        sleeplock.acquiresleep(&ip.lock);

        spinlock.release(&itable.lock);

        itrunc(ip);
        ip.type = 0;
        iupdate(ip);
        ip.valid = 0;

        sleeplock.releasesleep(&ip.lock);

        spinlock.acquire(&itable.lock);
    }

    ip.ref -= 1;
    spinlock.release(&itable.lock);
}

// Common idiom: unlock, then put.
pub fn iunlockput(ip: ?*file.inode) void {
    iunlock(ip);
    iput(ip.?);
}

// Inode content
//
// The content (data) associated with each inode is stored
// in blocks on the disk. The first NDIRECT block numbers
// are listed in ip->addrs[].  The next NINDIRECT blocks are
// listed in block ip->addrs[NDIRECT].

// Return the disk block address of the nth block in inode ip.
// If there is no such block, bmap allocates one.
// returns 0 if out of disk space.
fn bmap(ip: *file.inode, bn_param: c_uint) c_uint {
    var bn = bn_param;
    if (bn < NDIRECT) {
        var addr = ip.addrs[bn];
        if (addr == 0) {
            addr = balloc(ip.dev);
            if (addr == 0) {
                return 0;
            }
            ip.addrs[bn] = addr;
        }
        return addr;
    }
    bn -= NDIRECT;

    if (bn < NINDIRECT) {
        // Load indirect block, allocating if necessary.
        var addr = ip.addrs[NDIRECT];
        if (addr == 0) {
            addr = balloc(ip.dev);
            if (addr == 0) {
                return 0;
            }
            ip.addrs[NDIRECT] = addr;
        }
        const bp = bio.bread(ip.dev, addr);
        const a: [*]c_uint = @ptrCast(&bp.data);
        addr = a[bn];
        if (addr == 0) {
            addr = balloc(ip.dev);
            if (addr != 0) {
                a[bn] = addr;
                log.log_write(bp);
            }
        }
        bio.brelse(bp);
        return addr;
    }

    printf.panic("bmap: out of range");
}

// Truncate inode (discard contents).
// Caller must hold ip->lock.
pub fn itrunc(ip: *file.inode) void {
    for (0..NDIRECT) |i| {
        if (ip.addrs[i] != 0) {
            bfree(@intCast(ip.dev), ip.addrs[i]);
            ip.addrs[i] = 0;
        }
    }

    if (ip.addrs[NDIRECT] != 0) {
        const bp = bio.bread(ip.dev, ip.addrs[NDIRECT]);
        const a: [*]c_uint = @ptrCast(&bp.data);
        for (0..NINDIRECT) |j| {
            if (a[j] != 0) {
                bfree(@intCast(ip.dev), a[j]);
            }
        }

        bio.brelse(bp);
        bfree(@intCast(ip.dev), ip.addrs[NDIRECT]);
        ip.addrs[NDIRECT] = 0;
    }

    ip.size = 0;
    iupdate(ip);
}

// Copy stat information from inode.
// Caller must hold ip->lock.
pub fn stati(ip: *file.inode, st: *stat.stat) void {
    if (ip.dev > std.math.maxInt(c_int)) {
        printf.panic("stati: int overflow");
    }
    st.dev = @intCast(ip.dev);
    st.ino = ip.inum;
    st.type = ip.type;
    st.nlink = ip.nlink;
    st.size = ip.size;
}

// Read data from inode.
// Caller must hold ip->lock.
// If user_dst==1, then dst is a user virtual address;
// otherwise, dst is a kernel address.
pub fn readi(ip: *file.inode, user_dst: c_int, dst_param: u64, off_param: c_uint, n: c_uint) c_int {
    var off: i64 = off_param;
    if (off > ip.size or @addWithOverflow(off, n)[1] != 0) {
        return 0;
    }
    var n_var: i64 = n;
    if (off + n > ip.size) {
        n_var = ip.size - off;
    }

    var tot: i64 = 0;
    var m: i64 = 0;
    var dst: i64 = @bitCast(dst_param);
    while (tot < n_var) : ({
        tot += m;
        off += m;
        dst += m;
    }) {
        const addr = bmap(ip, @intCast(@divTrunc(off, BSIZE)));
        if (addr == 0) {
            break;
        }
        const bp = bio.bread(ip.dev, addr);
        m = min(n_var - tot, BSIZE - @mod(off, BSIZE));
        const idx: usize = @intCast(@mod(off, BSIZE));
        if (proc.either_copyout(user_dst, @bitCast(dst), @ptrCast(&bp.data[idx]), @intCast(m)) == -1) {
            bio.brelse(bp);
            tot = -1;
            break;
        }
        bio.brelse(bp);
    }
    return @intCast(tot);
}

// Write data to inode.
// Caller must hold ip->lock.
// If user_src==1, then src is a user virtual address;
// otherwise, src is a kernel address.
// Returns the number of bytes successfully written.
// If the return value is less than the requested n,
// there was an error of some kind.
pub fn writei(ip: *file.inode, user_src: c_int, src_param: u64, off_param: c_uint, n: c_uint) c_int {
    // parameters are constant in Zig; C modifies off and src in the loop
    var off = off_param;
    var src = src_param;

    // C's `off + n < off` relies on wraparound; Zig would panic, so check overflow explicitly
    if (off > ip.size or @addWithOverflow(off, n)[1] != 0) {
        return -1;
    }
    if (off + n > MAXFILE * BSIZE) {
        return -1;
    }
    var tot: c_uint = 0;
    var m: c_uint = 0;
    while (tot < n) : ({
        tot += m;
        off += m;
        src += m;
    }) {
        const addr = bmap(ip, off / BSIZE);
        if (addr == 0) {
            break;
        }
        const bp = bio.bread(ip.dev, addr);
        m = min(n - tot, BSIZE - off % BSIZE);
        if (proc.either_copyin(&bp.data[off % BSIZE], user_src, src, m) == -1) {
            bio.brelse(bp);
            break;
        }
        log.log_write(bp);
        bio.brelse(bp);
    }

    if (off > ip.size) {
        ip.size = off;
    }

    // write the i-node back to disk even if the size didn't change
    // because the loop above might have called bmap() and added a new
    // block to ip->addrs[].
    iupdate(ip);

    return @intCast(tot); // tot <= n <= MAXFILE*BSIZE, fits in c_int
}

// Directories

pub fn namecmp(s: [*:0]const u8, t: [*:0]const u8) c_int {
    return string.strncmp(s, t, DIRSIZ);
}

fn namecmpv2(s: [*:0]const u8, t: [*]const u8) c_int {
    return string.strncmp(s, t, DIRSIZ);
}

// Look for a directory entry in a directory.
// If found, set *poff to byte offset of entry.
pub fn dirlookup(dp: *file.inode, name: [*:0]const u8, poff: ?*c_uint) ?*file.inode {
    if (dp.type != stat.T_DIR) {
        printf.panic("dirlookup not DIR");
    }

    var de: dirent = undefined;
    var off: u32 = 0;
    var inum: u32 = 0;
    while (off < dp.size) : (off += @sizeOf(dirent)) {
        const nread = readi(dp, 0, @intFromPtr(&de), off, @sizeOf(dirent));
        if (nread != @sizeOf(dirent)) {
            printf.panic("dirlookup read");
        }

        if (de.inum == 0) {
            continue;
        }

        if (namecmpv2(name, &de.name) == 0) {
            // entry matches path element
            if (poff) |poff_value| {
                poff_value.* = off;
            }
            inum = de.inum;
            return iget(dp.dev, inum);
        }
    }

    return null;
}

// Write a new directory entry (name, inum) into the directory dp.
// Returns 0 on success, -1 on failure (e.g. out of disk blocks).
pub fn dirlink(dp: *file.inode, name: [*:0]const u8, inum: c_uint) c_int {
    var off: u32 = 0;
    var de: dirent = undefined;
    var ip: ?*file.inode = null;

    // Check that name is not present.
    ip = dirlookup(dp, name, null);
    if (ip) |ip_value| {
        iput(ip_value);
        return -1;
    }

    // Look for an empty dirent.
    off = 0;
    while (off < dp.size) : (off += @sizeOf(dirent)) {
        if (readi(dp, 0, @intFromPtr(&de), off, @sizeOf(dirent)) != @sizeOf(dirent)) {
            printf.panic("dirlink read");
        }
        if (de.inum == 0) {
            break;
        }
    }

    _ = string.strncpy(&de.name, name, DIRSIZ);
    de.inum = @intCast(inum);
    if (writei(dp, 0, @intFromPtr(&de), off, @sizeOf(dirent)) != @sizeOf(dirent)) {
        return -1;
    }

    return 0;
}

// Paths

// Copy the next path element from path into name.
// Return a pointer to the element following the copied one.
// The returned path has no leading slashes,
// so the caller can check *path=='\0' to see if the name is the last one.
// If no name to remove, return 0.
//
// Examples:
//   skipelem("a/bb/c", name) = "bb/c", setting name = "a"
//   skipelem("///a//bb", name) = "bb", setting name = "a"
//   skipelem("a", name) = "", setting name = "a"
//   skipelem("", name) = skipelem("////", name) = 0
//
fn skipelem(var_path: [*:0]u8, name: [*:0]u8) ?[*:0]u8 {
    var s: [*:0]u8 = undefined;
    var len: c_uint = 0;
    var path = var_path;

    while (path[0] == '/') {
        path += 1;
    }
    if (path[0] == 0) {
        return null;
    }
    s = path;
    while (path[0] != '/' and path[0] != 0) {
        path += 1;
    }
    len = @intCast(path - s);
    // len = @intFromPtr(&path) - @intFromPtr(&s);
    if (len >= DIRSIZ) {
        _ = string.memmove(name, s, DIRSIZ);
    } else {
        _ = string.memmove(name, s, len);
        name[len] = 0;
    }
    while (path[0] == '/') {
        path += 1;
    }
    return path;
}

// Look up and return the inode for a path name.
// If parent != 0, return the inode for the parent and copy the final
// path element into name, which must have room for DIRSIZ bytes.
// Must be called inside a transaction since it calls iput().
fn namex(path: [*:0]const u8, param_nameiparent: c_int, name: [*:0]u8) ?*file.inode {
    var next: ?*file.inode = undefined;

    var ip = if (path[0] == '/')
        iget(param.ROOTDEV, ROOTINO)
    else
        idup(proc.myproc().?.cwd.?);

    var path_value: [*:0]u8 = @constCast(path);
    while (true) {
        const m_path = skipelem(path_value, name);
        if (m_path == null) {
            break;
        }
        path_value = m_path.?;

        ilock(ip);
        if (ip.type != stat.T_DIR) {
            iunlockput(ip);
            return null;
        }
        if (param_nameiparent != 0 and path_value[0] == '\x00') {
            // Stop one level early.
            iunlock(ip);
            return ip;
        }
        next = dirlookup(ip, name, null);
        if (next == null) {
            iunlockput(ip);
            return null;
        }
        iunlockput(ip);
        ip = next.?;
    }
    if (param_nameiparent != 0) {
        iput(ip);
        return null;
    }
    return ip;
}

pub fn namei(path: [*:0]const u8) ?*file.inode {
    // Create fixed-size null-terminated array filled with zeros
    var name: [DIRSIZ:0]u8 = .{0} ** DIRSIZ;

    // Cast pointer to null-terminated pointer type
    const name_ptr: [*:0]u8 = @ptrCast(&name);
    return namex(path, 0, name_ptr);
}

pub fn nameiparent(path: [*:0]const u8, name: [*:0]u8) ?*file.inode {
    return namex(path, 1, name);
}
