/* Copyright (C) 2026 Vela OS contributors
 * Licensed under the Open Software License version 3.0 (OSL-3.0).
 * SPDX-License-Identifier: OSL-3.0
 */
/* Early kernel entry from the UEFI loader. SysV ABI: RDI = BootInfo*. */
.section .text._start,"ax"
.global _start
.type _start, @function
_start:
	cli
	cld
	mov %rdi, %r12
	lea _kernel_stack_top(%rip), %rsp
	and $-16, %rsp
	xor %rbp, %rbp
	mov %r12, %rdi
	call rt.start_hare

.section .text
.global rt.halt_forever
rt.halt_forever:
	cli
1:	hlt
	jmp 1b

/* Serial helpers for runtime aborts before the normal drivers are ready. */
.global rt.early_serial_init
rt.early_serial_init:
	mov $0x3f9, %dx
	xor %al, %al
	outb %al, %dx
	mov $0x3fb, %dx
	mov $0x80, %al
	outb %al, %dx
	mov $0x3f8, %dx
	mov $1, %al
	outb %al, %dx
	mov $0x3f9, %dx
	xor %al, %al
	outb %al, %dx
	mov $0x3fb, %dx
	mov $3, %al
	outb %al, %dx
	mov $0x3fa, %dx
	mov $0xc7, %al
	outb %al, %dx
	mov $0x3fc, %dx
	mov $0x0b, %al
	outb %al, %dx
	ret

.global rt.early_putc
rt.early_putc:
	mov $0x3fd, %dx
1:	inb %dx, %al
	test $0x20, %al
	jnz 2f
	pause
	jmp 1b
2:	mov %dil, %al
	mov $0x3f8, %dx
	outb %al, %dx
	ret
