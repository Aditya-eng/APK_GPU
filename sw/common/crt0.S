/* Tessera startup: set the stack, clear .bss, run main(), report its return
 * value through SIM_EXIT, then spin. */
    .section .text.start, "ax"
    .global _start
_start:
    la      sp, __stack_top
    la      a0, __bss_start
    la      a1, __bss_end
1:  bgeu    a0, a1, 2f
    sw      zero, 0(a0)
    addi    a0, a0, 4
    j       1b
2:  call    main
    li      t0, 0x20000010
    sw      a0, 0(t0)
3:  j       3b
