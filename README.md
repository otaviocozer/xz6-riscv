# xz6-riscv

This project is a zig port from the [xv6-riscv](https://github.com/mit-pdos/xv6-riscv) project.

## Dependencies
- [zig 0.14.0](https://ziglang.org/download/)
- [qemu 9.2.0 compiled for riscv64-softmmu](https://gitlab.com/qemu-project/qemu/-/tree/v9.2.0?ref_type=tags)
- [RISC-V "newlib" toolchain 15.2](https://github.com/riscv-collab/riscv-gnu-toolchain)

##  Usage
To run the project with qemu:''
```sh
zig qemu
```

To exit qemu use `ctrl + a then x`

## Known Issues
Segmentation faults happen when after some time, this can be seen when running `stressfs` or `usertests`.
