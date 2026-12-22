// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Freestanding Hare runtime entry and compiler support for Vela OS.
@symbol("__hare_init_array_start") const init_start: [*]*fn() void;
@symbol("__hare_init_array_end") const init_end: [*]*fn() void;
@symbol("__hare_fini_array_start") const fini_start: [*]*fn() void;
@symbol("__hare_fini_array_end") const fini_end: [*]*fn() void;
@symbol("kmain") fn kmain(bootinfo: *opaque) never;

fn early_serial_init() void;
fn early_putc(c: u8) void;

export fn start_hare(bootinfo: *opaque) never = {
	early_serial_init();
	const ninit = (&init_end: uintptr - &init_start: uintptr): size
		/ size(*fn() void);
	for (let i = 0z; i < ninit; i += 1) {
		init_start[i]();
	};
	kmain(bootinfo);
};

// Runtime diagnostics use the raw COM1 path so they work before drivers exist.
fn early_puts(s: str) void = {
	const bytes = *(&s: *[]u8);
	for (let i = 0z; i < len(bytes); i += 1) {
		early_putc(bytes[i]);
	};
};

export @symbol("rt.abort") fn _abort(
	path: *str,
	line: u64,
	col: u64,
	msg: str,
) never = {
	early_puts("\n[rt] ABORT at ");
	early_puts(*path);
	early_puts(":");
	early_putc(digit(line / 100));
	early_putc(digit(line / 10));
	early_putc(digit(line));
	early_puts(": ");
	early_puts(msg);
	early_puts("\n");
	for (true) {
		void;
	};
};

fn digit(v: u64) u8 = ('0': u8) + (v % 10): u8;

export fn abort_fixed(path: *str, line: u64, col: u64, i: u64) never = {
	const reasons: [_]str = [
		"slice or array access out of bounds",
		"type assertion failed",
		"out of memory",
		"static insert/append exceeds slice capacity",
		"execution reached unreachable code",
		"slice allocation capacity smaller than initializer",
		"assertion failed",
		"error occurred",
	];
	_abort(path, line, col, if (i < len(reasons): u64) reasons[i: size] else "unknown runtime error");
};
