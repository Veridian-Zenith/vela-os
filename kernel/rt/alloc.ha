// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Back the upstream small-allocation heap with a fixed arena in kernel BSS.
// This avoids needing a virtual-memory manager just to call malloc at boot.
@symbol("_heap_start") const heap_start: [*]u8;
@symbol("_heap_end") const heap_end: [*]u8;

let arena_cur: uintptr = 0;
let arena_limit: uintptr = 0;
let arena_ready = false;

fn arena_init() void = {
	if (arena_ready) return;
	arena_cur = &heap_start: uintptr;
	arena_limit = &heap_end: uintptr;
	arena_ready = true;
};

export fn heap_arena_used() uintptr = {
	arena_init();
	return arena_cur - &heap_start: uintptr;
};

export fn heap_arena_size() uintptr = {
	arena_init();
	return arena_limit - &heap_start: uintptr;
};

fn pagealloc(n: size) nullable *opaque = {
	arena_init();
	const p = (arena_cur + 4095) & ~4095: uintptr;
	const sz = (n + 4095) & ~4095: uintptr;
	if (p + sz > arena_limit) return null;
	arena_cur = p + sz;
	return (p: *opaque);
};

fn pagefree(p: *opaque, s: size) void = {
	// The upstream allocator only calls this for >2 KiB chunks. The arena is
	// fixed-size; pages are never returned to firmware, so nothing to do.
	void;
};
