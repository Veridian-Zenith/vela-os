// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// COM1 diagnostic log plus a fixed in-memory ring of the last log lines.
// The ring never allocates, so it works during early boot and in panics.
use text;
use x86;

def RING_LINES: size = 96;
def RING_COLS: size = 96;

let ring: [RING_LINES * RING_COLS]u8 = [0...];
let ring_len: [RING_LINES]size = [0...];
let ring_next: size = 0;
let ring_count: size = 0;

export fn init() void = {
	x86::outb(0x3f9, 0x00);
	x86::outb(0x3fb, 0x80);
	x86::outb(0x3f8, 0x01);
	x86::outb(0x3f9, 0x00);
	x86::outb(0x3fb, 0x03);
	x86::outb(0x3fa, 0xc7);
	x86::outb(0x3fc, 0x0b);
};

export fn putc(c: u8) void = {
	for (let i = 0z; i < 200000; i += 1) {
		if (x86::inb(0x3fd) & 0x20 != 0) break;
	};
	if (c == '\n') {
		x86::outb(0x3f8, '\r');
	};
	x86::outb(0x3f8, c);
};

export fn puts(s: str) void = {
	const bytes = *(&s: *[]u8);
	for (let i = 0z; i < len(bytes); i += 1) putc(bytes[i]);
};

export fn dec(v: u64) void = {
	static let buf: [24]u8 = [0...];
	let off = 0z;
	text::dec(buf[..], &off, v);
	for (let i = 0z; i < off; i += 1) putc(buf[i]);
};

export fn hex(v: u64) void = {
	static let buf: [18]u8 = [0...];
	let off = 0z;
	text::put(buf[..], &off, "0x");
	text::hex(buf[..], &off, v, 16);
	for (let i = 0z; i < off; i += 1) putc(buf[i]);
};

export fn hex_trim(v: u64) void = {
	static let buf: [18]u8 = [0...];
	let off = 0z;
	text::put(buf[..], &off, "0x");
	text::hex(buf[..], &off, v, 8);
	for (let i = 0z; i < off; i += 1) putc(buf[i]);
};

fn ring_push(s: str) void = {
	const bytes = *(&s: *[]u8);
	let n = len(bytes);
	if (n > RING_COLS - 1) n = RING_COLS - 1;
	const base = ring_next * RING_COLS;
	for (let i = 0z; i < n; i += 1) ring[base + i] = bytes[i];
	ring_len[ring_next] = n;
	ring_next = (ring_next + 1) % RING_LINES;
	if (ring_count < RING_LINES) ring_count += 1;
};

export fn line(s: str) void = {
	puts("[vela] ");
	puts(s);
	putc('\n');
	ring_push(s);
};

export fn log_count() size = ring_count;

// Logical index 0 is the oldest retained line, count - 1 the newest.
export fn log_line(i: size) str = {
	if (i >= ring_count) return "";
	const idx = if (ring_count < RING_LINES) i else (ring_next + i) % RING_LINES;
	const base = idx * RING_COLS;
	const full = ring[..];
	const sub = full[base..base + ring_len[idx]];
	return *(&sub: *str);
};
