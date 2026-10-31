# ============================================================================
# crt0.S - bare-metal startup for C programs on rv32im_soc_top.
#   1. set up gp and sp (stack at the top of the data BRAM)
#   2. copy the .data load image from instruction BRAM to data BRAM
#   3. zero .bss
#   4. call main()
#   5. exit(code): store (code << 1) | 1 to 0xFFFF_FFF0. The address is
#      unmapped on the SoC (the bus drops the write); the simulation
#      testbench snoops it to end the run (1 = PASS, else FAIL code >> 1).
# ============================================================================
    .section .text.init, "ax"
    .globl _start
_start:
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop
    la      sp, _stack_top

    la      t0, __data_load
    la      t1, __data_start
    la      t2, __data_end
1:  bgeu    t1, t2, 2f
    lw      t3, 0(t0)
    sw      t3, 0(t1)
    addi    t0, t0, 4
    addi    t1, t1, 4
    j       1b
2:
    la      t0, __bss_start
    la      t1, __bss_end
3:  bgeu    t0, t1, 4f
    sw      zero, 0(t0)
    addi    t0, t0, 4
    j       3b
4:
    call    main
    call    exit

    .globl exit
exit:
    slli    a0, a0, 1
    ori     a0, a0, 1
    li      t0, 0xFFFFFFF0
    sw      a0, 0(t0)
5:  j       5b
