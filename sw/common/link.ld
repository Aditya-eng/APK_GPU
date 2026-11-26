/* Tessera 9K SoC: 8 KB RAM at 0. __stack_top can be overridden with
 * -Wl,--defsym=__stack_top=... (the demo keeps 0x1800-0x1FFF for the ring). */
OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
    RAM (rwx) : ORIGIN = 0x00000000, LENGTH = 8K
}

SECTIONS
{
    .text : {
        KEEP(*(.text.start))
        *(.text .text.*)
    } > RAM
    .rodata : {
        *(.rodata .rodata.* .srodata .srodata.*)
    } > RAM
    .data : {
        *(.data .data.* .sdata .sdata.*)
    } > RAM
    .bss (NOLOAD) : {
        . = ALIGN(4);
        __bss_start = .;
        *(.bss .bss.* .sbss .sbss.* COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > RAM
    __image_end = .;
    /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.note*) *(.eh_frame*) }
}

PROVIDE(__stack_top = 0x2000);
