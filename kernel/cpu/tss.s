/* Copyright (C) 2026 Vela OS contributors
 * Licensed under the Open Software License version 3.0 (OSL-3.0).
 * SPDX-License-Identifier: OSL-3.0
 */
/* 64-bit TSS plus one emergency stack per critical exception vector.
 * IST1 is used for #DF (vector 8), IST2 for NMI (vector 2) and IST3 for
 * #MC (vector 18), so those faults do not depend on the current stack. */
.section .bss.cpu_tss,"aw",@nobits
.align 16
.global cpu.tss
cpu.tss:
	.skip 104

.align 16
.global cpu.ist1_stack
cpu.ist1_stack:
	.skip 8192

.align 16
.global cpu.ist2_stack
cpu.ist2_stack:
	.skip 8192

.align 16
.global cpu.ist3_stack
cpu.ist3_stack:
	.skip 8192
