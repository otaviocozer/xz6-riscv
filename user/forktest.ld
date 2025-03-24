/* Linker script */
OUTPUT_ARCH( "riscv" )
SECTIONS {
    . = 0;                  /* Set the text section to start at address 0 */

  . = ALIGN(0x1000);
    .text : {
        *(.text)            /* Include all .text sections from input files */
    }

  . = ALIGN(0x1000);
    .data : {
        *(.data)            /* Include all .data sections from input files */
    }

  . = ALIGN(0x1000);
    .bss : {
        *(.bss)             /* Include all .bss sections from input files */
    }

    /* Other sections can be defined here, if needed */
}
