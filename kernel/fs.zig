// On-disk file system format.
// Both the kernel and user programs use this header file.

const spinlock = @import("spinlock.zig");
const sleeplock = @import("sleeplock.zig");
const param = @import("param.zig");
const file = @import("file.zig");
const stat = @import("stat.zig");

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
pub inline fn BBLOCK(b: c_uint, sb_param: superblock) void {
    _ = b;
    _ = sb_param;
    @panic("not implemented");
    // return ((b)/BPB + sb.bmapstart);
}

// Directory is a file containing a sequence of dirent structures.
const DIRSIZ = 14;

const dirent = extern struct {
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
extern var sb: superblock;

/// Read the super block.
extern fn readsb(dev: c_int, sb: *superblock) void;

// Init fs
pub extern fn fsinit(dev: c_int) void;

// Zero a block.
extern fn bzero(dev: c_int, bno: c_int) void;

// Blocks.

// Allocate a zeroed disk block.
// returns 0 if out of disk space.
extern fn balloc(dev: c_uint) c_uint;

// Free a disk block.
extern fn bfree(dev: c_int, b: c_uint) void;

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

extern var itable: extern struct {
    lock: spinlock.spinlock,
    inode: [param.NINODE]file.inode,
};

pub fn iinit() void {
    spinlock.initlock(&itable.lock, "itable");
    for (&itable.inode) |*inode| {
        sleeplock.initsleeplock(&inode.lock, "inode");
    }
}

extern fn iget(dev: c_uint, inum: c_uint) *file.inode;

// Allocate an inode on device dev.
// Mark it as allocated by  giving it type type.
// Returns an unlocked but allocated and referenced inode,
// or NULL if there is no free inode.
extern fn ialloc(dev: c_uint, type: c_short) ?*file.inode;

// Copy a modified in-memory inode to disk.
// Must be called after every change to an ip->xxx field
// that lives on disk.
// Caller must hold ip->lock.
extern fn iupdate(ip: *file.inode) void;

// Find the inode with number inum on device dev
// and return the in-memory copy. Does not lock
// the inode and does not read it from disk.
// Note: This was static in C, making it extern for completeness

// Increment reference count for ip.
// Returns ip to enable ip = idup(ip1) idiom.
pub extern fn idup(ip: *file.inode) *file.inode;

// Lock the given inode.
// Reads the inode from disk if necessary.
extern fn ilock(ip: *file.inode) void;

// Unlock the given inode.
extern fn iunlock(ip: *file.inode) void;

// Drop a reference to an in-memory inode.
// If that was the last reference, the inode table entry can
// be recycled.
// If that was the last reference and the inode has no links
// to it, free the inode (and its content) on disk.
// All calls to iput() must be inside a transaction in
// case it has to free the inode.
pub extern fn iput(ip: *file.inode) void;

// Common idiom: unlock, then put.
extern fn iunlockput(ip: *file.inode) void;

// Inode content
//
// The content (data) associated with each inode is stored
// in blocks on the disk. The first NDIRECT block numbers
// are listed in ip->addrs[].  The next NINDIRECT blocks are
// listed in block ip->addrs[NDIRECT].

// Return the disk block address of the nth block in inode ip.
// If there is no such block, bmap allocates one.
// returns 0 if out of disk space.
extern fn bmap(ip: *file.inode, bn: c_uint) c_uint;

// Truncate inode (discard contents).
// Caller must hold ip->lock.
extern fn itrunc(ip: *file.inode) void;

// Copy stat information from inode.
// Caller must hold ip->lock.
extern fn stati(ip: *file.inode, st: *stat.stat) void;

// Read data from inode.
// Caller must hold ip->lock.
// If user_dst==1, then dst is a user virtual address;
// otherwise, dst is a kernel address.
extern fn readi(ip: *file.inode, user_dst: c_int, dst: u64, off: c_uint, n: c_uint) c_int;

// Write data to inode.
// Caller must hold ip->lock.
// If user_src==1, then src is a user virtual address;
// otherwise, src is a kernel address.
// Returns the number of bytes successfully written.
// If the return value is less than the requested n,
// there was an error of some kind.
extern fn writei(ip: *file.inode, user_src: c_int, src: u64, off: c_uint, n: c_uint) c_int;

// Directories

extern fn namecmp(s: [*:0]const u8, t: [*:0]const u8) c_int;

// Look for a directory entry in a directory.
// If found, set *poff to byte offset of entry.
extern fn dirlookup(dp: *file.inode, name: [*:0]u8, poff: ?*c_uint) ?*file.inode;

// Write a new directory entry (name, inum) into the directory dp.
// Returns 0 on success, -1 on failure (e.g. out of disk blocks).
extern fn dirlink(dp: *file.inode, name: [*:0]u8, inum: c_uint) c_int;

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
extern fn skipelem(path: [*:0]u8, name: [*:0]u8) ?[*:0]u8;

// Look up and return the inode for a path name.
// If parent != 0, return the inode for the parent and copy the final
// path element into name, which must have room for DIRSIZ bytes.
// Must be called inside a transaction since it calls iput().
extern fn namex(path: [*:0]u8, nameiparent: c_int, name: [*:0]u8) ?*file.inode;

pub extern fn namei(path: [*:0]const u8) ?*file.inode;

extern fn nameiparent(path: [*:0]u8, name: [*:0]u8) ?*file.inode;
