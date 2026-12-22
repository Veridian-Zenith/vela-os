// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Capability registry. Native modules receive a handle with an explicit rights
// mask at boot. Service entry points check the handle before use. In a single
// address space this is a module-boundary accounting mechanism, not a hardware
// isolation boundary; page permissions and Hare's safety checks are separate.
export type handle = u32;

export def CAP_SERIAL: u64 = 1 << 0;
export def CAP_GFX: u64 = 1 << 1;
export def CAP_INPUT: u64 = 1 << 2;
export def CAP_TIMER: u64 = 1 << 3;
export def CAP_MEMORY: u64 = 1 << 4;
export def CAP_FS: u64 = 1 << 5;
export def CAP_UI: u64 = 1 << 6;
export def CAP_SHELL: u64 = 1 << 7;
export def CAP_IRQ: u64 = 1 << 8;
export def CAP_ALL: u64 = (1 << 9) - 1;

export type record = struct {
	used: bool,
	name: str,
	version: str,
	rights: u64,
	calls: u64,
	denied: u64,
};

def MAX_MODULES: size = 16;
let table: [MAX_MODULES]record = [record {
	used = false, name = "", version = "", rights = 0, calls = 0, denied = 0,
}...];
let n_modules: size = 0;
let grant_total: u64 = 0;

export fn register(name: str, version: str, rights: u64) handle = {
	if (n_modules >= MAX_MODULES) return 0;
	const idx = n_modules;
	n_modules += 1;
	table[idx] = record {
		used = true,
		name = name,
		version = version,
		rights = rights & CAP_ALL,
		calls = 0,
		denied = 0,
	};
	grant_total += 1;
	return (idx + 1): handle;
};

export fn check(h: handle, right: u64) bool = {
	if (h == 0) return false;
	const idx = (h - 1): size;
	if (idx >= n_modules || !table[idx].used) return false;
	if (table[idx].rights & right == 0) {
		table[idx].denied += 1;
		return false;
	};
	table[idx].calls += 1;
	return true;
};

export fn module_count() size = n_modules;
export fn grant_count() u64 = grant_total;
export fn get(i: size) record = table[i];
export fn call_total() u64 = {
	let n = 0u64;
	for (let i = 0z; i < n_modules; i += 1) n += table[i].calls;
	return n;
};

export fn deny_total() u64 = {
	let n = 0u64;
	for (let i = 0z; i < n_modules; i += 1) n += table[i].denied;
	return n;
};
