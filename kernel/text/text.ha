// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Small, allocation-free formatting helpers used across Vela's native modules.
export fn put(out: []u8, off: *size, s: str) void = {
	const bytes = *(&s: *[]u8);
	for (let i = 0z; i < len(bytes) && *off < len(out); i += 1) {
		out[*off] = bytes[i];
		*off += 1;
	};
};

export fn putc(out: []u8, off: *size, c: u8) void = {
	if (*off < len(out)) {
		out[*off] = c;
		*off += 1;
	};
};

export fn dec(out: []u8, off: *size, v: u64) void = {
	static let tmp: [24]u8 = [0...];
	if (v == 0) {
		putc(out, off, '0');
		return;
	};
	let n = 0z;
	let x = v;
	for (x > 0) {
		tmp[n] = ('0': u8) + (x % 10): u8;
		n += 1;
		x /= 10;
	};
	for (n > 0) {
		n -= 1;
		putc(out, off, tmp[n]);
	};
};

export fn hex(out: []u8, off: *size, v: u64, digits: size) void = {
	const map: [_]u8 = ['0', '1', '2', '3', '4', '5', '6', '7',
		'8', '9', 'a', 'b', 'c', 'd', 'e', 'f'];
	for (let i = digits; i > 0; i -= 1) {
		const shift = (i - 1) * 4;
		putc(out, off, map[(v >> shift: u64) & 0xf]);
	};
};

export fn dec_pad(out: []u8, off: *size, v: u64, width: size) void = {
	let div: u64 = 1;
	for (let i = 1z; i < width; i += 1) div *= 10;
	for (div > 1 && v < div) {
		putc(out, off, '0');
		div /= 10;
	};
	dec(out, off, v);
};

export fn equal(a: str, b: str) bool = {
	if (len(a) != len(b)) return false;
	const ab = *(&a: *[]u8), bb = *(&b: *[]u8);
	for (let i = 0z; i < len(ab); i += 1) {
		if (ab[i] != bb[i]) return false;
	};
	return true;
};

export fn has_prefix(s: str, p: str) bool = {
	if (len(s) < len(p)) return false;
	const sb = *(&s: *[]u8), pb = *(&p: *[]u8);
	for (let i = 0z; i < len(pb); i += 1) {
		if (sb[i] != pb[i]) return false;
	};
	return true;
};

// Trim leading spaces into a new borrowed string.
export fn trim(s: str) str = {
	const bytes = *(&s: *[]u8);
	let start = 0z;
	for (start < len(bytes) && (bytes[start] == ' ' || bytes[start] == '\t')) {
		start += 1;
	};
	let end = len(bytes);
	for (end > start && (bytes[end - 1] == ' ' || bytes[end - 1] == '\t')) {
		end -= 1;
	};
	if (start == 0 && end == len(bytes)) return s;
	const out = bytes[start..end];
	return *(&out: *str);
};
