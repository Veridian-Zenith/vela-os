// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// ACPI table discovery (RSDP, RSDT/XSDT) and the FADT, MADT and HPET tables
// needed by the kernel: LAPIC/IOAPIC addresses, ISA IRQ overrides, PM1 control
// for S5 power-off, the FADT reset register and the HPET block.
use klog;
use mem;
use text;
use x86;

def RSDP_SCAN_END: u64 = 0x100000;
def TABLE_MAX: u64 = 1 << 20;

let acpi_present = false;
let rsdp_phys: u64 = 0;
let rsdp_revision: u8 = 0;
let use_xsdt = false;
let table_total: size = 0;

let has_fadt = false;
let pm1a_cnt: u16 = 0;
let pm1b_cnt: u16 = 0;
let pm1a_ext_space: u8 = 0;
let pm1a_ext_addr: u64 = 0;
let pm1b_ext_space: u8 = 0;
let pm1b_ext_addr: u64 = 0;
let has_reset = false;
let reset_space: u8 = 0;
let reset_reg: u64 = 0;
let reset_val: u8 = 0;
let century_idx: u8 = 0;

let has_madt = false;
let lapic_addr: u64 = 0;
let cpu_count: u32 = 0;
let ioapic_count: u32 = 0;
let ioapic_addrs: [8]u64 = [0...];
let ioapic_gsi: [8]u32 = [0...];
let iso_count: u32 = 0;
let iso_src: [16]u8 = [0...];
let iso_gsi: [16]u32 = [0...];
let iso_flags: [16]u16 = [0...];

let has_hpet = false;
let hpet_addr: u64 = 0;
let hpet_period_fs: u32 = 0;
let hpet_timers: u32 = 0;

fn r8(phys: u64) u8 = {
	const v = mem::phys_to_virt(phys);
	if (v == 0) return 0;
	const p = (v: uintptr): *u8;
	return *p;
};

fn r16(phys: u64) u16 = {
	const lo = r8(phys): u16;
	const hi = r8(phys + 1): u16;
	return lo | (hi << 8);
};

fn r32(phys: u64) u32 = {
	const b0 = r8(phys): u32;
	const b1 = r8(phys + 1): u32;
	const b2 = r8(phys + 2): u32;
	const b3 = r8(phys + 3): u32;
	return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
};

fn r64(phys: u64) u64 = {
	const lo = r32(phys): u64;
	const hi = r32(phys + 4): u64;
	return lo | (hi << 32);
};

fn checksum_ok(phys: u64, n: size) bool = {
	let sum: u8 = 0;
	for (let i = 0z; i < n; i += 1) sum += r8(phys + i: u64);
	return sum == 0;
};

fn sig_is(phys: u64, a: u8, b: u8, c: u8, d: u8) bool = {
	return r8(phys) == a && r8(phys + 1) == b && r8(phys + 2) == c && r8(phys + 3) == d;
};

fn valid_rsdp(phys: u64) bool = {
	if (phys == 0 || phys >= mem::phys_limit() || mem::phys_to_virt(phys) == 0) return false;
	if (!sig_is(phys, 'R', 'S', 'D', ' ') || !sig_is(phys + 4, 'P', 'T', 'R', ' ')) return false;
	if (!checksum_ok(phys, 20)) return false;
	const rev = r8(phys + 15);
	if (rev >= 2) {
		const n = r32(phys + 20);
		if (n < 36 || n > 4096) return false;
		if (!checksum_ok(phys, n: size)) return false;
	};
	return true;
};

fn scan_rsdp(base: u64, n: u64) u64 = {
	let p = base;
	const end = base + n;
	for (p + 20 <= end) {
		if (r8(p) == 'R' && r8(p + 1) == 'S' && r8(p + 2) == 'D' && r8(p + 3) == ' ') {
			if (valid_rsdp(p)) return p;
		};
		p += 16;
	};
	return 0;
};

fn find_rsdp(hint: u64) u64 = {
	if (valid_rsdp(hint)) return hint;
	// Legacy fallback: EBDA pointer at 0x40e, then the 0xe0000..0xfffff area.
	const ebda = (r16(0x40e): u64) << 4;
	if (ebda >= 0x80000 && ebda < 0xa0000) {
		const hit = scan_rsdp(ebda, 1024);
		if (hit != 0) return hit;
	};
	return scan_rsdp(0xe0000, 0x20000);
};

fn table_valid(phys: u64) bool = {
	if (phys == 0 || phys >= mem::phys_limit() || mem::phys_to_virt(phys) == 0) return false;
	const n = r32(phys + 4): u64;
	if (n < 36 || n > TABLE_MAX) return false;
	return checksum_ok(phys, n: size);
};

fn parse_fadt(phys: u64) void = {
	if (has_fadt) return;
	const n = r32(phys + 4): u64;
	if (n < 116) return;
	has_fadt = true;
	pm1a_cnt = r32(phys + 64): u16;
	pm1b_cnt = r32(phys + 68): u16;
	century_idx = r8(phys + 108);
	// Flags sit after the ACPI 1.0 C2/C3/flush/century fields.
	const flags = r32(phys + 112);
	if ((flags & (1 << 10)) != 0 && n >= 129) {
		reset_space = r8(phys + 116);
		reset_reg = r64(phys + 120);
		reset_val = r8(phys + 128);
		has_reset = reset_reg != 0;
	};
	// Prefer the extended PM1 control GAS blocks when usable (ACPI 6.6).
	if (n >= 184) {
		const sp = r8(phys + 172);
		const addr = r64(phys + 176);
		if (addr != 0 && (sp == 0 || sp == 1)) {
			pm1a_ext_space = sp;
			pm1a_ext_addr = addr;
		};
	};
	if (n >= 196) {
		const sp = r8(phys + 184);
		const addr = r64(phys + 188);
		if (addr != 0 && (sp == 0 || sp == 1)) {
			pm1b_ext_space = sp;
			pm1b_ext_addr = addr;
		};
	};
};

fn parse_madt(phys: u64) void = {
	if (has_madt) return;
	const n = r32(phys + 4): u64;
	if (n < 44) return;
	has_madt = true;
	lapic_addr = r32(phys + 36): u64;
	let p = phys + 44;
	const end = phys + n;
	for (p + 2 <= end) {
		const typ = r8(p);
		const elen = r8(p + 1): u64;
		if (elen < 2 || p + elen > end) break;
		if (typ == 0 && elen >= 8) {
			cpu_count += 1;
		} else if (typ == 1 && elen >= 12) {
			if (ioapic_count < 8) {
				ioapic_addrs[ioapic_count: size] = r32(p + 4): u64;
				ioapic_gsi[ioapic_count: size] = r32(p + 8);
				ioapic_count += 1;
			};
		} else if (typ == 2 && elen >= 10) {
			if (iso_count < 16) {
				iso_src[iso_count: size] = r8(p + 3);
				iso_gsi[iso_count: size] = r32(p + 4);
				iso_flags[iso_count: size] = r16(p + 8);
				iso_count += 1;
			};
		} else if (typ == 5 && elen >= 12) {
			lapic_addr = r64(p + 4);
		};
		p += elen;
	};
	if (lapic_addr == 0) lapic_addr = 0xfee00000;
};

fn parse_hpet(phys: u64) void = {
	if (has_hpet) return;
	const n = r32(phys + 4): u64;
	if (n < 56) return;
	const base = r64(phys + 44);
	if (base == 0 || base >= mem::phys_limit() || mem::phys_to_virt(base) == 0) return;
	has_hpet = true;
	hpet_addr = base;
	const lo = x86::mmio_read32(base);
	const hi = x86::mmio_read32(base + 4);
	hpet_timers = ((lo >> 8) & 0x1f) + 1;
	hpet_period_fs = hi;
};

fn parse_table(phys: u64) void = {
	if (!table_valid(phys)) return;
	if (sig_is(phys, 'F', 'A', 'C', 'P')) {
		parse_fadt(phys);
	} else if (sig_is(phys, 'A', 'P', 'I', 'C')) {
		parse_madt(phys);
	} else if (sig_is(phys, 'H', 'P', 'E', 'T')) {
		parse_hpet(phys);
	};
};

export fn init(rsdp_hint: u64) bool = {
	rsdp_phys = find_rsdp(rsdp_hint);
	if (rsdp_phys == 0) {
		klog::line("acpi: no RSDP found; legacy PIC/PIT mode");
		return false;
	};
	rsdp_revision = r8(rsdp_phys + 15);
	let root: u64 = 0;
	if (rsdp_revision >= 2) {
		const xsdt = r64(rsdp_phys + 24);
		if (table_valid(xsdt)) {
			root = xsdt;
			use_xsdt = true;
		};
	};
	if (root == 0) {
		const rsdt = r32(rsdp_phys + 16): u64;
		if (table_valid(rsdt)) {
			root = rsdt;
			use_xsdt = false;
		};
	};
	if (root == 0) {
		klog::line("acpi: no valid RSDT or XSDT");
		return false;
	};
	const root_len = r32(root + 4): u64;
	const esz: u64 = if (use_xsdt) 8 else 4;
	if (root_len < 36) return false;
	table_total = ((root_len - 36) / esz): size;
	for (let i = 0z; i < table_total && i < 64; i += 1) {
		const e = root + 36 + (i: u64) * esz;
		const phys = if (use_xsdt) r64(e) else r32(e): u64;
		parse_table(phys);
	};
	acpi_present = true;

	let b: [160]u8 = [0...];
	let n = 0z;
	text::put(b[..], &n, "acpi: rsdp rev=");
	text::dec(b[..], &n, rsdp_revision: u64);
	text::put(b[..], &n, " root=");
	text::put(b[..], &n, if (use_xsdt) "XSDT" else "RSDT");
	text::put(b[..], &n, " tables=");
	text::dec(b[..], &n, table_total: u64);
	text::put(b[..], &n, " madt cpus=");
	text::dec(b[..], &n, cpu_count: u64);
	klog::line(as_str(b[..n]));

	n = 0;
	text::put(b[..], &n, "acpi: lapic=0x");
	text::hex(b[..], &n, lapic_addr, 8);
	text::put(b[..], &n, " ioapic=");
	if (ioapic_count > 0) {
		text::put(b[..], &n, "0x");
		text::hex(b[..], &n, ioapic_addrs[0], 8);
	} else {
		text::put(b[..], &n, "none");
	};
	text::put(b[..], &n, " pm1a=0x");
	text::hex(b[..], &n, pm1a_cnt: u64, 4);
	klog::line(as_str(b[..n]));

	if (has_reset) {
		n = 0;
		text::put(b[..], &n, "acpi: reset space=");
		text::dec(b[..], &n, reset_space: u64);
		text::put(b[..], &n, " reg=0x");
		text::hex(b[..], &n, reset_reg, 16);
		text::put(b[..], &n, " val=0x");
		text::hex(b[..], &n, reset_val: u64, 2);
		klog::line(as_str(b[..n]));
	};

	if (has_hpet) {
		n = 0;
		text::put(b[..], &n, "acpi: hpet=0x");
		text::hex(b[..], &n, hpet_addr, 8);
		text::put(b[..], &n, " period=");
		text::dec(b[..], &n, hpet_period_fs: u64);
		text::put(b[..], &n, " fs timers=");
		text::dec(b[..], &n, hpet_timers: u64);
		klog::line(as_str(b[..n]));
	};
	return true;
};

fn as_str(b: []u8) str = *(&b: *str);

export fn present() bool = acpi_present;
export fn revision() u8 = rsdp_revision;
export fn xsdt_used() bool = use_xsdt;
export fn table_count() size = table_total;
export fn has_madt_table() bool = has_madt;
export fn has_hpet_table() bool = has_hpet;
export fn pm1a_control() u16 = pm1a_cnt;
export fn has_reset_register() bool = has_reset;
export fn century_index() u8 = century_idx;
export fn reset_space_id() u8 = reset_space;
export fn reset_register() u64 = reset_reg;
export fn reset_value() u8 = reset_val;
export fn madt_lapic_addr() u64 = lapic_addr;
export fn madt_cpu_count() u32 = cpu_count;
export fn madt_ioapic_count() u32 = ioapic_count;
export fn madt_ioapic_addr(i: u32) u64 = if (i < ioapic_count) ioapic_addrs[i: size] else 0;
export fn madt_ioapic_gsi(i: u32) u32 = if (i < ioapic_count) ioapic_gsi[i: size] else 0;
export fn hpet_base() u64 = hpet_addr;
export fn hpet_period() u32 = hpet_period_fs;
export fn hpet_timer_count() u32 = hpet_timers;

// Map an ISA IRQ through the MADT interrupt source overrides.
export fn madt_gsi_for_irq(irq: u8, irq_flags: *u16) u32 = {
	for (let i = 0u32; i < iso_count; i += 1) {
		if (iso_src[i: size] == irq) {
			*irq_flags = iso_flags[i: size];
			return iso_gsi[i: size];
		};
	};
	*irq_flags = 0;
	return irq: u32;
};

fn write_pm1(space: u8, addr: u64, val: u16) bool = {
	if (space == 1) {
		x86::outw((addr & 0xffff): u16, val);
		return true;
	};
	if (space == 0) {
		const v = mem::phys_to_virt(addr);
		if (v == 0) return false;
		const p = (v: uintptr): *u16;
		*p = val;
		return true;
	};
	return false;
};

// ACPI S5 power-off. QEMU/Bochs-class firmware uses SLP_TYP 0 for S5; the
// DSDT \_S5 package is not parsed yet, so other machines may ignore this.
// Extended X_PM1a/X_PM1b control blocks are used when usable, otherwise the
// legacy 32-bit port fields.
export fn shutdown() bool = {
	if (!has_fadt) return false;
	if (pm1a_ext_addr == 0 && pm1a_cnt == 0) return false;
	klog::line("acpi: S5 power-off requested");
	if (pm1a_ext_addr != 0) {
		const sent = write_pm1(pm1a_ext_space, pm1a_ext_addr, 0x2000);
		if (!sent && pm1a_cnt != 0) x86::outw(pm1a_cnt, 0x2000);
	} else {
		x86::outw(pm1a_cnt, 0x2000);
	};
	if (pm1b_ext_addr != 0) {
		const _ = write_pm1(pm1b_ext_space, pm1b_ext_addr, 0x2000);
	} else if (pm1b_cnt != 0) {
		x86::outw(pm1b_cnt, 0x2000);
	};
	return true;
};

export fn reset() bool = {
	if (!has_reset) return false;
	if (reset_space == 1) {
		klog::line("acpi: reset through FADT register");
		x86::outb((reset_reg & 0xffff): u16, reset_val);
		return true;
	};
	if (reset_space == 0) {
		const v = mem::phys_to_virt(reset_reg);
		if (v != 0) {
			klog::line("acpi: reset through FADT register");
			const p = (v: uintptr): *u8;
			*p = reset_val;
			return true;
		};
	};
	return false;
};
