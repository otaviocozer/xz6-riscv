# xz6-riscv

This project is a zig port
from the [xv6-riscv](https://github.com/mit-pdos/xv6-riscv) project.

## Dependencies

- [zig 0.14.0](https://ziglang.org/download/)
- [qemu 9.2.0 compiled for riscv64-softmmu](https://gitlab.com/qemu-project/qemu/-/tree/v9.2.0?ref_type=tags)
- [RISC-V "newlib" toolchain 15.2](https://github.com/riscv-collab/riscv-gnu-toolchain)

## Usage

To run the project with qemu:

```sh
zig build qemu
```

---

To run on debug mode:

```sh
zig build qemu-gdb
```

Then open gdb on that same directory:

```sh
riscv64-unknown-elf-gdb
```

---

To exit qemu use `ctrl + a then x`

## Known Issues

Segmentation faults happen after some time,
this can be seen when running `stressfs` or `usertests`.

## Learning

This is a good [playlist](https://www.youtube.com/playlist?list=PLbtzT1TYeoMhTPzyTZboW_j7TPAnjv9XB)
to learn xv6-riscv.

## Check out v0

If you want to try to port xv6 ourself, or you want to know how I was able to
add zig to an existing C codebase, checkout branch [v0](https://github.com/otaviocozer/xz6-riscv/tree/v0).
