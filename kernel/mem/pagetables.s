/* Copyright (C) 2026 Vela OS contributors
 * Licensed under the Open Software License version 3.0 (OSL-3.0).
 * SPDX-License-Identifier: OSL-3.0
 */
/* Page tables used after Vela switches away from firmware page tables.
 * Low map: 4-level identity map for the first 4 GiB via 2 MiB pages.
 * High map: PML4[256] direct map of physical 0..64 GiB at
 * 0xFFFF800000000000, one page directory per GiB. */
.section .bss.pagetables,"aw",@nobits
.align 4096
.global k_pml4
k_pml4:
	.skip 4096
.global k_pdpt
k_pdpt:
	.skip 4096
.global k_pds
k_pds:
	.skip 4096 * 4
.global k_high_pdpt
k_high_pdpt:
	.skip 4096
.global k_high_pds
k_high_pds:
	.skip 4096 * 64
