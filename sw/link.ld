/* ===========================================================================
 * link.ld - memory layout for C programs on rv32im_soc_top.
 *   IMEM 0x0000_0000 (16 KiB, read-only from the CPU): .text, .rodata and the
 *        load image of .data (copied to DMEM by crt0).
 *   DMEM 0x1000_0000 (16 KiB): .data, .bss, stack (grows down from the top).
 * ======================================================================== */
OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
    IMEM (rx)  : ORIGIN = 0x00000000, LENGTH = 16K
    DMEM (rw)  : ORIGIN = 0x10000000, LENGTH = 16K
}

STACK_SIZE = 4K;

SECTIONS
{
    .text : {
        KEEP(*(.text.init))
        *(.text .text.*)
    } > IMEM

    .rodata : ALIGN(4) {
        *(.rodata .rodata.*)
        *(.srodata .srodata.*)
    } > IMEM

    .data : ALIGN(4) {
        __data_start = .;
        __global_pointer$ = . + 0x800;
        *(.sdata .sdata.*)
        *(.data .data.*)
        . = ALIGN(4);
        __data_end = .;
    } > DMEM AT > IMEM
    __data_load = LOADADDR(.data);

    .bss (NOLOAD) : ALIGN(4) {
        __bss_start = .;
        *(.sbss .sbss.*)
        *(.bss .bss.*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > DMEM

    _end = .;
    _stack_top = ORIGIN(DMEM) + LENGTH(DMEM);

    ASSERT(__data_load + SIZEOF(.data) <= ORIGIN(IMEM) + LENGTH(IMEM), "program too large for the 16 KiB instruction BRAM")
    ASSERT(_end <= _stack_top - STACK_SIZE, "data + bss too large: no room left for the stack")

    /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) *(.riscv.attributes) }
}
