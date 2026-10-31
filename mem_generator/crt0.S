# ============================================================================
# crt0.S - bare-metal startup for programs on the RV32IMF SoC
#
#   1. zero x1-x31
#   2. sp = _sp (0x1000_4000, top of the data BRAM), gp = __global_pointer$
#   3. zero .bss (.rodata / .data are preloaded from dmem.hex)
#   4. call main()
#   5. soc_exit(code): wait for the UART to drain, write the completion
#      status to GPIO_LED (led[15] = finished, led[14:0] = code, 0 = pass),
#      store (code << 1) | 1 to the unmapped address 0xFFFF_FFF0 (the
#      simulation finish trigger snooped by the testbench; dropped by the
#      bus on the FPGA), then halt in an infinite loop.
# ============================================================================
    .section .text.init, "ax"
    .globl _start
_start:
    li      x1,  0
    li      x2,  0
    li      x3,  0
    li      x4,  0
    li      x5,  0
    li      x6,  0
    li      x7,  0
    li      x8,  0
    li      x9,  0
    li      x10, 0
    li      x11, 0
    li      x12, 0
    li      x13, 0
    li      x14, 0
    li      x15, 0
    li      x16, 0
    li      x17, 0
    li      x18, 0
    li      x19, 0
    li      x20, 0
    li      x21, 0
    li      x22, 0
    li      x23, 0
    li      x24, 0
    li      x25, 0
    li      x26, 0
    li      x27, 0
    li      x28, 0
    li      x29, 0
    li      x30, 0
    li      x31, 0

    la      sp, _sp
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop

    la      t0, __bss_start
    la      t1, __bss_end
1:  bgeu    t0, t1, 2f
    sw      zero, 0(t0)
    addi    t0, t0, 4
    j       1b
2:
    call    main
    # fall through: return value of main() in a0

    .globl soc_exit
soc_exit:
    mv      s0, a0
    li      t0, 0x40000000          # UART base
3:  lw      t1, 4(t0)               # UART_STATUS
    andi    t1, t1, 1               # tx_busy
    bnez    t1, 3b

    li      t1, 0x7FFF
    and     t1, s0, t1
    li      t2, 0x8000
    or      t1, t1, t2
    li      t0, 0x40001000          # GPIO_LED
    sw      t1, 0(t0)

    slli    t1, s0, 1
    ori     t1, t1, 1
    li      t0, 0xFFFFFFF0          # simulation finish trigger
    sw      t1, 0(t0)
4:  j       4b
