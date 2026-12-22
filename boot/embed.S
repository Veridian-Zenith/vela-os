/* Copyright (C) 2026 Vela OS contributors
 * Licensed under the Open Software License version 3.0 (OSL-3.0).
 * SPDX-License-Identifier: OSL-3.0
 */
/*
 * Embedded kernel + MS ABI trampoline for the UEFI loader.
 * The kernel ELF lives in a real PE section (.rdata), so UEFI Authenticode
 * covers every byte of it when the loader is signed.
 */
.section .rdata,"dr"
.global vela_kernel_start
.global vela_kernel_end
vela_kernel_start:
.incbin "build/kernel.elf"
vela_kernel_end:

.section .text,"xr"
.global vela_enter
vela_enter:
    cli
    mov %rdx, %rdi
    jmp *%rcx
