// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// ABI shared with boot/loader.c. Field order and types must match exactly.
export def BOOT_MAGIC: u64 = 0x56454c41424f4f54;
export def BOOT_VERSION: u32 = 2;

export type bootinfo = struct {
	magic: u64,
	version: u32,
	fb_width: u32,
	fb_height: u32,
	fb_stride: u32,
	fb_format: u32,
	fb_red_mask: u32,
	fb_green_mask: u32,
	fb_blue_mask: u32,
	fb_base: u64,
	fb_size: u64,
	kernel_phys: u64,
	kernel_size: u64,
	mmap_addr: u64,
	mmap_count: u64,
	mmap_entry_size: u64,
	loader_sig: u64,
	runtime_services: u64,
	rsdp_addr: u64,
	reserved: [3]u64,
};

export type mmap_entry = struct {
	base: u64,
	pages: u64,
	typ: u32,
	reserved: u32,
};

export def MMAP_USABLE: u32 = 1;
export def MMAP_RESERVED: u32 = 2;
export def MMAP_MMIO: u32 = 3;
