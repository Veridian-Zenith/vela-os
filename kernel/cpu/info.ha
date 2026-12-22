// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// CPUID inventory: vendor and brand strings, family/model/stepping, logical
// thread count and feature bits. No allocation; strings live in static BSS.
use x86;

let vendor_buf: [12]u8 = [0...];
let vendor_len: size = 0;
let brand_buf: [48]u8 = [0...];
let brand_start: size = 0;
let brand_len: size = 0;

let family_id: u32 = 0;
let model_id: u32 = 0;
let stepping_id: u32 = 0;
let threads: u32 = 1;
let feat_edx: u32 = 0;
let feat_ecx: u32 = 0;
let feat_ext_edx: u32 = 0;
let tsc_invariant = false;

fn write_le4(dst: []u8, off: size, v: u32) void = {
	dst[off] = (v & 0xff): u8;
	dst[off + 1] = ((v >> 8) & 0xff): u8;
	dst[off + 2] = ((v >> 16) & 0xff): u8;
	dst[off + 3] = ((v >> 24) & 0xff): u8;
};

fn trim_bounds(buf: []u8, n: size) (size, size) = {
	let start = 0z;
	for (start < n && (buf[start] == ' ' || buf[start] == 0)) start += 1;
	let end = n;
	for (end > start && (buf[end - 1] == ' ' || buf[end - 1] == 0)) end -= 1;
	return (start, end);
};

export fn info_init() void = {
	let leaf: [4]u32 = [0...];
	x86::cpuid(0, &leaf);
	write_le4(vendor_buf[..], 0, leaf[1]);
	write_le4(vendor_buf[..], 4, leaf[3]);
	write_le4(vendor_buf[..], 8, leaf[2]);
	const (vs, ve) = trim_bounds(vendor_buf[..], 12);
	// Move the trimmed vendor to the front so vendor() is a plain slice.
	if (vs > 0) {
		for (let i = vs; i < ve; i += 1) vendor_buf[i - vs] = vendor_buf[i];
	};
	vendor_len = ve - vs;

	x86::cpuid(1, &leaf);
	const eax = leaf[0];
	stepping_id = eax & 0xf;
	const base_model = (eax >> 4) & 0xf;
	const base_family = (eax >> 8) & 0xf;
	const ext_model = (eax >> 16) & 0xf;
	const ext_family = (eax >> 20) & 0xff;
	family_id = if (base_family == 0xf) base_family + ext_family else base_family;
	model_id = if (base_family == 0x6 || base_family == 0xf)
		(ext_model << 4) | base_model else base_model;
	feat_ecx = leaf[2];
	feat_edx = leaf[3];
	threads = (leaf[1] >> 16) & 0xff;
	if (threads == 0) threads = 1;

	x86::cpuid(0x80000000, &leaf);
	const max_ext = leaf[0];
	if (max_ext >= 0x80000004) {
		for (let i = 0u32; i < 3; i += 1) {
			x86::cpuid(0x80000002 + i, &leaf);
			const off = (i: size) * 16z;
			write_le4(brand_buf[..], off, leaf[0]);
			write_le4(brand_buf[..], off + 4, leaf[1]);
			write_le4(brand_buf[..], off + 8, leaf[2]);
			write_le4(brand_buf[..], off + 12, leaf[3]);
		};
	};
	const (bs, be) = trim_bounds(brand_buf[..], 48);
	brand_start = bs;
	brand_len = be - bs;

	if (max_ext >= 0x80000001) {
		x86::cpuid(0x80000001, &leaf);
		feat_ext_edx = leaf[3];
	};
	if (max_ext >= 0x80000007) {
		x86::cpuid(0x80000007, &leaf);
		tsc_invariant = leaf[3] & (1 << 8) != 0;
	};
};

export fn vendor() str = {
	if (vendor_len == 0) return "unknown";
	const s = vendor_buf[..vendor_len];
	return *(&s: *str);
};

export fn brand() str = {
	if (brand_len == 0) return "";
	const s = brand_buf[brand_start..brand_start + brand_len];
	return *(&s: *str);
};

export fn family() u32 = family_id;
export fn model() u32 = model_id;
export fn stepping() u32 = stepping_id;
export fn logical_threads() u32 = threads;
export fn feature_edx() u32 = feat_edx;
export fn feature_ecx() u32 = feat_ecx;
export fn feature_ext_edx() u32 = feat_ext_edx;
export fn invariant_tsc() bool = tsc_invariant;
