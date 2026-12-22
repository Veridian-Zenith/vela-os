// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// x86_64 port I/O, descriptor tables, control registers and timing primitives.
export fn outb(port: u16, val: u8) void;
export fn inb(port: u16) u8;
export fn outw(port: u16, val: u16) void;
export fn inw(port: u16) u16;
export fn io_wait() void;
export fn cli() void;
export fn sti() void;
export fn hlt() void;
export fn halt_forever() never;
export fn rdtsc() u64;
export fn rdmsr(msr: u32) u64;
export fn wrmsr(msr: u32, val: u64) void;
export fn rdcr0() u64;
export fn rdcr2() u64;
export fn rdcr3() u64;
export fn rdcr4() u64;
export fn wrcr0(val: u64) void;
export fn wrcr3(val: u64) void;
export fn wrcr4(val: u64) void;
export fn lgdt(ptr: *opaque) void;
export fn lidt(ptr: *opaque) void;
export fn ltr(sel: u16) void;
export fn str_reg() u16;
export fn reload_cs() void;
export fn load_data_segments(sel: u16) void;
export fn reboot() never;
export fn cpuid(eax: u32, out: *[4]u32) void;
export fn mmio_read32(addr: u64) u32;
export fn mmio_write32(addr: u64, val: u32) void;
export fn debug_fault(kind: u32) void;

export def CR0_WP: u64 = 1 << 16;
export def CR0_CD: u64 = 1 << 30;
export def CR0_NW: u64 = 1 << 29;
export def CR4_PGE: u64 = 1 << 7;
export def CR4_OSFXSR: u64 = 1 << 9;
export def CR4_OSXMMEXCPT: u64 = 1 << 10;
export def MSR_EFER: u32 = 0xC0000080;
export def MSR_PAT: u32 = 0x277;
export def EFER_NX: u64 = 1 << 11;
