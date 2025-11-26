// Format of an ELF executable file

pub const ELF_MAGIC: u32 = 0x464C457F; // "\x7FELF" in little endian

// File header
pub const elfhdr = extern struct {
    magic: c_uint, // must equal ELF_MAGIC
    elf: c_char[12],
    type: c_ushort,
    machine: c_ushort,
    version: c_uint,
    entry: u64,
    phoff: u64,
    shoff: u64,
    flags: c_uint,
    ehsize: c_ushort,
    phentsize: c_ushort,
    phnum: c_ushort,
    shentsize: c_ushort,
    shnum: c_ushort,
    shstrndx: c_ushort,
};

// Program section header
pub const proghdr = extern struct {
    type: u32,
    flags: u32,
    off: u64,
    vaddr: u64,
    paddr: u64,
    filesz: u64,
    memsz: u64,
    @"align": u64,
};

// Values for Proghdr type
pub const ELF_PROG_LOAD = 1;

// Flag bits for Proghdr flags
pub const ELF_PROG_FLAG_EXEC = 1;
pub const ELF_PROG_FLAG_WRITE = 2;
pub const ELF_PROG_FLAG_READ = 4;
