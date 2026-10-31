/* ===========================================================================
 * linker.ld - memory layout for programs on the RV32IMF SoC
 *
 *   IMEM 0x0000_0000 (16 KiB, instruction BRAM, read-only):  .text.init .text
 *        -> imem_dmem/imem.hex
 *   DMEM 0x1000_0000 (16 KiB, data BRAM):  .rodata .data .bss, stack at the
 *        top (_sp = 0x1000_4000, grows down)
 *        -> imem_dmem/dmem.hex (preloads .rodata / .data; .bss is zeroed by
 *           crt0)
 *
 * Keeping .rodata in the data BRAM lets the MAC accelerator (data BRAM
 * port B) stream constant vectors directly.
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
    } > DMEM

    .data : ALIGN(4) {
        __global_pointer$ = . + 0x800;
        *(.sdata .sdata.*)
        *(.data .data.*)
        . = ALIGN(4);
    } > DMEM

    .bss (NOLOAD) : ALIGN(4) {
        __bss_start = .;
        *(.sbss .sbss.*)
        *(.bss .bss.*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > DMEM

    _end = .;
    _sp  = ORIGIN(DMEM) + LENGTH(DMEM);         /* 0x1000_4000 */

    ASSERT(_end <= _sp - STACK_SIZE, "rodata + data + bss too large: no room left for the 4 KiB stack")

    /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) *(.riscv.attributes) }
}
