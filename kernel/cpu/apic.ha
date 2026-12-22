// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Local APIC and IOAPIC bring-up. The LAPIC timer is calibrated against PIT
// channel 2 (50 ms) and runs at 1 kHz on vector 48. When MADT lists an IOAPIC,
// ISA IRQ1 (keyboard) and IRQ12 (mouse) move to the IOAPIC and the 8259 is
// masked; otherwise the 8259 stays in use and is routed through LINT0 ExtINT.
use acpi;
use dev;
use klog;
use x86;

def LAPIC_ID: u64 = 0x020;
def LAPIC_EOI: u64 = 0x0b0;
def LAPIC_SVR: u64 = 0x0f0;
def LAPIC_LVT_TIMER: u64 = 0x320;
def LAPIC_LVT_LINT0: u64 = 0x350;
def LAPIC_LVT_LINT1: u64 = 0x360;
def LAPIC_LVT_ERROR: u64 = 0x370;
def LAPIC_TIMER_INIT: u64 = 0x380;
def LAPIC_TIMER_CURRENT: u64 = 0x390;
def LAPIC_TIMER_DIVIDE: u64 = 0x3e0;
def TIMER_VECTOR: u32 = 48;
def MSR_APIC_BASE: u32 = 0x1b;

let apic_on = false;
let timer_on = false;
let ioapic_on = false;
let lapic_base: u64 = 0;
let ioapic_base: u64 = 0;
let lapic_id: u32 = 0;
let ticks_per_ms: u32 = 0;
let ioapic_max: u32 = 0;

fn lr(off: u64) u32 = x86::mmio_read32(lapic_base + off);
fn lw(off: u64, v: u32) void = x86::mmio_write32(lapic_base + off, v);

export fn apic_active() bool = apic_on;
export fn timer_active() bool = timer_on;
export fn ioapic_active() bool = ioapic_on;

export fn apic_eoi() void = {
	if (apic_on) lw(LAPIC_EOI, 0);
};

fn disable_lapic() void = {
	lw(LAPIC_SVR, 0); // clear software-enable bit 8 and the spurious vector
	const v = x86::rdmsr(MSR_APIC_BASE);
	x86::wrmsr(MSR_APIC_BASE, v & ~(1u64 << 11));
	apic_on = false;
	timer_on = false;
};

fn pit_output_high(timeout: u64) bool = {
	for (let i = 0u64; i < timeout; i += 1) {
		if (x86::inb(0x61) & 0x20 != 0) return true;
	};
	return false;
};

// Measure LAPIC timer ticks in a 50 ms PIT channel 2 window.
fn calibrate_timer() u32 = {
	const old = x86::inb(0x61);
	x86::outb(0x61, old & ~0x03u8);
	const div: u16 = 59659; // 1,193,182 Hz * 50 ms
	x86::outb(0x43, 0xb0); // channel 2, lobyte/hibyte, mode 0, binary
	x86::outb(0x42, div: u8);
	x86::outb(0x42, (div >> 8): u8);
	lw(LAPIC_TIMER_DIVIDE, 0x3); // divide by 16
	lw(LAPIC_LVT_TIMER, 0x10000); // one-shot, masked
	lw(LAPIC_TIMER_INIT, 0xffffffff);
	x86::outb(0x61, (old & ~0x02u8) | 0x01u8);
	const seen = pit_output_high(200000000);
	const left = lr(LAPIC_TIMER_CURRENT);
	lw(LAPIC_LVT_TIMER, 0x10000);
	lw(LAPIC_TIMER_INIT, 0);
	x86::outb(0x61, old);
	if (!seen || left == 0 || left == 0xffffffff) return 0;
	const elapsed = 0xffffffffu64 - left: u64;
	const per_ms = elapsed / 50;
	if (per_ms < 100 || per_ms > 0x3fffffff) return 0;
	return per_ms: u32;
};

fn io_read(reg: u32) u32 = {
	x86::mmio_write32(ioapic_base, reg);
	return x86::mmio_read32(ioapic_base + 0x10);
};

fn io_write(reg: u32, val: u32) void = {
	x86::mmio_write32(ioapic_base, reg);
	x86::mmio_write32(ioapic_base + 0x10, val);
};

fn route_irq(irq: u8, vector: u32) bool = {
	let flags: u16 = 0;
	const gsi = acpi::madt_gsi_for_irq(irq, &flags);
	// Redirection entry index is relative to the IOAPIC's MADT GSI base.
	const base_gsi = acpi::madt_ioapic_gsi(0);
	if (gsi < base_gsi || gsi - base_gsi > ioapic_max) return false;
	const pin = gsi - base_gsi;
	let low = vector;
	if ((flags & 3) == 3) low |= 1 << 13; // active low
	if (((flags >> 2) & 3) == 3) low |= 1 << 15; // level triggered
	const high = (lapic_id << 24): u32;
	const sel = 0x10 + pin * 2;
	io_write(sel + 1, high | (1 << 16)); // masked while updating
	io_write(sel, low);
	io_write(sel + 1, high);
	return true;
};

fn setup_ioapic() bool = {
	if (acpi::madt_ioapic_count() == 0) return false;
	const base = acpi::madt_ioapic_addr(0);
	if (base == 0) return false;
	ioapic_base = base;
	const ver = io_read(0x01);
	ioapic_max = (ver >> 16) & 0xff;
	for (let i = 0u32; i <= ioapic_max; i += 1) {
		io_write(0x10 + i * 2 + 1, (lapic_id << 24) | (1 << 16));
	};
	if (!route_irq(1, 33)) return false; // keyboard -> IRQ1 vector
	if (!route_irq(12, 44)) return false; // mouse -> IRQ12 vector
	ioapic_on = true;
	return true;
};

export fn apic_init() bool = {
	let leaf: [4]u32 = [0...];
	x86::cpuid(1, &leaf);
	if (leaf[3] & (1 << 9) == 0) return false;
	if (!acpi::has_madt_table()) return false;

	let base = acpi::madt_lapic_addr();
	let msr = x86::rdmsr(MSR_APIC_BASE);
	if ((msr & 0xfffff000) != 0) base = msr & 0xfffff000;
	if (base == 0) return false;
	if ((msr & (1u64 << 11)) == 0) {
		x86::wrmsr(MSR_APIC_BASE, msr | (1u64 << 11));
	};
	lapic_base = base;

	// Enable through SVR and mask every LVT input before touching the timer.
	lw(LAPIC_SVR, 0x1ff);
	lw(LAPIC_LVT_LINT0, 0x10000);
	lw(LAPIC_LVT_LINT1, 0x10000);
	lw(LAPIC_LVT_ERROR, 0x10000);
	lw(LAPIC_LVT_TIMER, 0x10000);
	const id = lr(LAPIC_ID);
	if (id == 0xffffffff) {
		disable_lapic();
		klog::line("cpu: local APIC not responding; using PIC/PIT");
		return false;
	};
	lapic_id = id >> 24;

	const per_ms = calibrate_timer();
	if (per_ms == 0) {
		disable_lapic();
		klog::line("cpu: LAPIC timer calibration failed; using PIC/PIT");
		return false;
	};
	ticks_per_ms = per_ms;
	lw(LAPIC_TIMER_DIVIDE, 0x3);
	lw(LAPIC_LVT_TIMER, TIMER_VECTOR | 0x20000); // periodic
	lw(LAPIC_TIMER_INIT, per_ms);
	apic_on = true;
	timer_on = true;

	if (setup_ioapic()) {
		dev::set_apic_mode(true, true);
		klog::line("cpu: LAPIC timer 1 kHz on vec 48; IOAPIC drives IRQ1/12");
	} else {
		ioapic_on = false;
		lw(LAPIC_LVT_LINT0, 0x700); // ExtINT: deliver 8259 interrupts
		dev::set_apic_mode(true, false);
		klog::line("cpu: LAPIC timer 1 kHz on vec 48; 8259 PIC drives input");
	};
	return true;
};
