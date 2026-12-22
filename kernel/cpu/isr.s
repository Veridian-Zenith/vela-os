/* Copyright (C) 2026 Vela OS contributors
 * Licensed under the Open Software License version 3.0 (OSL-3.0).
 * SPDX-License-Identifier: OSL-3.0
 */
/* Interrupt stubs for Vela's single-address-space kernel.
 * CPU pushes SS,RSP,RFLAGS,CS,RIP; we push error code (or 0) and vector,
 * then save the full register set and call cpu.isr_dispatch(vec, err, frame). */
.text

.macro ISR_NOERR n
.global cpu.isr\n
cpu.isr\n:
	pushq $0
	pushq $\n
	jmp cpu.isr_common
.endm

.macro ISR_ERR n
.global cpu.isr\n
cpu.isr\n:
	pushq $\n
	jmp cpu.isr_common
.endm

ISR_NOERR 0
ISR_NOERR 1
ISR_NOERR 2
ISR_NOERR 3
ISR_NOERR 4
ISR_NOERR 5
ISR_NOERR 6
ISR_NOERR 7
ISR_ERR 8
ISR_NOERR 9
ISR_ERR 10
ISR_ERR 11
ISR_ERR 12
ISR_ERR 13
ISR_ERR 14
ISR_NOERR 15
ISR_NOERR 16
ISR_ERR 17
ISR_NOERR 18
ISR_NOERR 19
ISR_NOERR 20
ISR_ERR 21
ISR_NOERR 22
ISR_NOERR 23
ISR_NOERR 24
ISR_NOERR 25
ISR_NOERR 26
ISR_NOERR 27
ISR_NOERR 28
ISR_ERR 29
ISR_ERR 30
ISR_NOERR 31
ISR_NOERR 32
ISR_NOERR 33
ISR_NOERR 34
ISR_NOERR 35
ISR_NOERR 36
ISR_NOERR 37
ISR_NOERR 38
ISR_NOERR 39
ISR_NOERR 40
ISR_NOERR 41
ISR_NOERR 42
ISR_NOERR 43
ISR_NOERR 44
ISR_NOERR 45
ISR_NOERR 46
ISR_NOERR 47
ISR_NOERR 48

.global cpu.isr_default
cpu.isr_default:
	pushq $0
	pushq $255
	jmp cpu.isr_common

.extern cpu.isr_dispatch
cpu.isr_common:
	push %rax
	push %rbx
	push %rcx
	push %rdx
	push %rsi
	push %rdi
	push %rbp
	push %r8
	push %r9
	push %r10
	push %r11
	push %r12
	push %r13
	push %r14
	push %r15

	/* Frame is aligned to 16 bytes: 15 regs + vec + err + 5 CPU frames. */
	mov 120(%rsp), %rdi
	mov 128(%rsp), %rsi
	mov %rsp, %rdx
	mov %rsp, %r15
	and $-16, %rsp
	cld
	call cpu.isr_dispatch
	mov %r15, %rsp

	pop %r15
	pop %r14
	pop %r13
	pop %r12
	pop %r11
	pop %r10
	pop %r9
	pop %r8
	pop %rbp
	pop %rdi
	pop %rsi
	pop %rdx
	pop %rcx
	pop %rbx
	pop %rax
	add $16, %rsp
	iretq

.section .rodata
.align 8
.global cpu.isr_stub_table
cpu.isr_stub_table:
.irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48
	.quad cpu.isr\n
.endr
.rept 207
	.quad cpu.isr_default
.endr
