/* Copyright (C) 2026 Vela OS contributors
 * Licensed under the Open Software License version 3.0 (OSL-3.0).
 * SPDX-License-Identifier: OSL-3.0
 */
.text
.global x86.outb
x86.outb:
	mov %di, %dx
	mov %sil, %al
	outb %al, %dx
	ret

.global x86.inb
x86.inb:
	mov %di, %dx
	inb %dx, %al
	ret

.global x86.outw
x86.outw:
	mov %di, %dx
	mov %si, %ax
	outw %ax, %dx
	ret

.global x86.inw
x86.inw:
	mov %di, %dx
	inw %dx, %ax
	ret

.global x86.io_wait
x86.io_wait:
	xor %eax, %eax
	mov $0x80, %dx
	outb %al, %dx
	ret

.global x86.cli
x86.cli:
	cli
	ret

.global x86.sti
x86.sti:
	sti
	ret

.global x86.hlt
x86.hlt:
	hlt
	ret

.global x86.halt_forever
x86.halt_forever:
	cli
1:	hlt
	jmp 1b

.global x86.rdtsc
x86.rdtsc:
	lfence
	rdtsc
	shl $32, %rdx
	or %rdx, %rax
	ret

.global x86.rdmsr
x86.rdmsr:
	mov %edi, %ecx
	rdmsr
	shl $32, %rdx
	or %rdx, %rax
	ret

.global x86.wrmsr
x86.wrmsr:
	mov %edi, %ecx
	mov %esi, %eax
	mov %rsi, %rdx
	shr $32, %rdx
	wrmsr
	ret

.global x86.rdcr0
x86.rdcr0:
	mov %cr0, %rax
	ret

.global x86.rdcr2
x86.rdcr2:
	mov %cr2, %rax
	ret

.global x86.rdcr3
x86.rdcr3:
	mov %cr3, %rax
	ret

.global x86.rdcr4
x86.rdcr4:
	mov %cr4, %rax
	ret

.global x86.wrcr0
x86.wrcr0:
	mov %rdi, %cr0
	ret

.global x86.wrcr3
x86.wrcr3:
	mov %rdi, %cr3
	ret

.global x86.wrcr4
x86.wrcr4:
	mov %rdi, %cr4
	ret

.global x86.lgdt
x86.lgdt:
	lgdt (%rdi)
	ret

.global x86.lidt
x86.lidt:
	lidt (%rdi)
	ret

.global x86.ltr
x86.ltr:
	mov %di, %ax
	ltr %ax
	ret

.global x86.str_reg
x86.str_reg:
	xor %eax, %eax
	str %ax
	ret

.global x86.reload_cs
x86.reload_cs:
	lea 1f(%rip), %rax
	pushq $0x08
	pushq %rax
	lretq
1:	ret

.global x86.load_data_segments
x86.load_data_segments:
	mov %di, %ax
	mov %ax, %ds
	mov %ax, %es
	mov %ax, %ss
	mov %ax, %fs
	mov %ax, %gs
	ret

.global x86.reboot
x86.reboot:
	cli
	/* Pulse the 8042 reset line; fall back to a triple fault. */
	mov $0x64, %dx
1:	inb %dx, %al
	test $0x02, %al
	jz 2f
	pause
	jmp 1b
2:	mov $0xfe, %al
	outb %al, %dx
	xor %eax, %eax
	lidt (%rax)
	ud2
	jmp 2b

/* MMIO accessors: callers use them so QBE cannot cache or elide the access. */
.global x86.mmio_read32
x86.mmio_read32:
	mov (%rdi), %eax
	ret

.global x86.mmio_write32
x86.mmio_write32:
	mov %esi, (%rdi)
	ret

/* Diagnostic faults for the panic path: 0 = #UD, 1 = #PF, 2 = #DE. */
.global x86.debug_fault
x86.debug_fault:
	cmpl $1, %edi
	je 1f
	cmpl $2, %edi
	je 2f
	ud2
1:	movabs $0x0000700000000000, %rax
	mov $0xdeadbeef, %edx
	mov %rdx, (%rax)
	ret
2:	xor %eax, %eax
	xor %edx, %edx
	xor %ecx, %ecx
	div %ecx
	ret

/* void cpuid(u32 eax, u32 out[4]); preserves the out pointer in r8. */
.global x86.cpuid
x86.cpuid:
	push %rbx
	mov %rsi, %r8
	mov %edi, %eax
	xor %ecx, %ecx
	cpuid
	mov %eax, 0(%r8)
	mov %ebx, 4(%r8)
	mov %ecx, 8(%r8)
	mov %edx, 12(%r8)
	pop %rbx
	ret
