// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// GDT, TSS with IST stacks, IDT, exception reporting with an on-screen panic
// page, and the common interrupt dispatch path.
use dev;
use gfx;
use klog;
use text;
use x86;

type desc_ptr = struct @packed {
	limit: u16,
	base: u64,
};

type idt_entry = struct @packed {
	off_low: u16,
	sel: u16,
	ist: u8,
	flags: u8,
	off_mid: u16,
	off_high: u32,
	zero: u32,
};

type tss = struct @packed {
	reserved0: u32,
	rsp0: u64,
	rsp1: u64,
	rsp2: u64,
	reserved1: u64,
	ist1: u64,
	ist2: u64,
	ist3: u64,
	ist4: u64,
	ist5: u64,
	ist6: u64,
	ist7: u64,
	reserved2: u64,
	reserved3: u16,
	iomap_base: u16,
};

export type frame = struct {
	r15: u64, r14: u64, r13: u64, r12: u64,
	r11: u64, r10: u64, r9: u64, r8: u64,
	rbp: u64, rdi: u64, rsi: u64, rdx: u64,
	rcx: u64, rbx: u64, rax: u64,
	vec: u64, err: u64, rip: u64, cs: u64,
	rflags: u64, rsp: u64, ss: u64,
};

@symbol("cpu.isr_stub_table") const isr_table: [256]u64;
@symbol("cpu.tss") let tss_mem: tss;
@symbol("cpu.ist1_stack") let ist1_stack: [1024]u64;
@symbol("cpu.ist2_stack") let ist2_stack: [1024]u64;
@symbol("cpu.ist3_stack") let ist3_stack: [1024]u64;

let gdt: [5]u64 = [0...];
let idt: [256]idt_entry = [idt_entry {
	off_low = 0, sel = 0, ist = 0, flags = 0, off_mid = 0, off_high = 0, zero = 0,
}...];

def SEG_KCODE: u16 = 0x08;
def SEG_KDATA: u16 = 0x10;
def SEG_KTSS: u16 = 0x18;
def IST_STACK_BYTES: uintptr = 8192;

fn set_gate(vec: size, handler: u64, ist: u8) void = {
	idt[vec].off_low = handler: u16;
	idt[vec].sel = SEG_KCODE;
	idt[vec].ist = ist;
	idt[vec].flags = 0x8e; // present, DPL0, 64-bit interrupt gate
	idt[vec].off_mid = (handler >> 16): u16;
	idt[vec].off_high = (handler >> 32): u32;
	idt[vec].zero = 0;
};

fn init_tss() void = {
	tss_mem.ist1 = (&ist1_stack[0]: uintptr: u64) + IST_STACK_BYTES: u64;
	tss_mem.ist2 = (&ist2_stack[0]: uintptr: u64) + IST_STACK_BYTES: u64;
	tss_mem.ist3 = (&ist3_stack[0]: uintptr: u64) + IST_STACK_BYTES: u64;
	tss_mem.iomap_base = 104; // no I/O bitmap; matches sizeof(TSS)
};

fn init_gdt() void = {
	// Flat 64-bit kernel descriptors: 4 KiB granularity, limit 4 GiB.
	const code: u64 = 0x00af9a000000ffff;
	const data: u64 = 0x00cf92000000ffff;
	const tss_base: u64 = &tss_mem: uintptr: u64;
	const tss_limit: u64 = 103;
	gdt[0] = 0;
	gdt[1] = code;
	gdt[2] = data;
	let lo: u64 = (tss_limit & 0xffff) | ((tss_base & 0xffffff) << 16);
	lo |= 0x89u64 << 40; // present, DPL0, available 64-bit TSS
	lo |= ((tss_limit >> 16) & 0xf) << 48;
	lo |= ((tss_base >> 24) & 0xff) << 56;
	gdt[3] = lo;
	gdt[4] = tss_base >> 32;
	const gdtr = desc_ptr { limit = 5 * 8 - 1, base = &gdt[0]: uintptr: u64 };
	x86::lgdt(&gdtr);
	x86::reload_cs();
	x86::load_data_segments(SEG_KDATA);
	x86::ltr(SEG_KTSS);
};

fn init_idt() void = {
	for (let i = 0z; i < 256; i += 1) set_gate(i, isr_table[i], 0);
	set_gate(2, isr_table[2], 2); // NMI
	set_gate(8, isr_table[8], 1); // #DF
	set_gate(18, isr_table[18], 3); // #MC
	const idtr = desc_ptr { limit = 256 * 8 - 1, base = &idt[0]: uintptr: u64 };
	x86::lidt(&idtr);
};

export fn init() void = {
	info_init();
	init_tss();
	init_gdt();
	init_idt();
	klog::line("cpu: GDT, TSS with IST stacks, 256-vector IDT loaded");

	let b: [192]u8 = [0...];
	let n = 0z;
	text::put(b[..], &n, "cpu: ");
	text::put(b[..], &n, vendor());
	text::put(b[..], &n, " family=");
	text::dec(b[..], &n, family(): u64);
	text::put(b[..], &n, " model=");
	text::dec(b[..], &n, model(): u64);
	text::put(b[..], &n, " step=");
	text::dec(b[..], &n, stepping(): u64);
	text::put(b[..], &n, " threads=");
	text::dec(b[..], &n, logical_threads(): u64);
	klog::line(as_str(b[..n]));
	if (len(brand()) > 0) {
		n = 0;
		text::put(b[..], &n, "cpu: ");
		text::put(b[..], &n, brand());
		klog::line(as_str(b[..n]));
	};

	if (!apic_init()) {
		klog::line("cpu: APIC unavailable; using 8259 PIC and PIT");
	};
};

fn as_str(b: []u8) str = *(&b: *str);

export fn exception_name(vec: u64) str = {
	switch (vec) {
	case 0 => return "#DE divide error";
	case 1 => return "#DB debug";
	case 2 => return "NMI";
	case 3 => return "#BP breakpoint";
	case 4 => return "#OF overflow";
	case 5 => return "#BR bound range";
	case 6 => return "#UD invalid opcode";
	case 7 => return "#NM device not available";
	case 8 => return "#DF double fault";
	case 10 => return "#TS invalid TSS";
	case 11 => return "#NP segment not present";
	case 12 => return "#SS stack fault";
	case 13 => return "#GP general protection";
	case 14 => return "#PF page fault";
	case 16 => return "#MF x87 floating point";
	case 17 => return "#AC alignment check";
	case 18 => return "#MC machine check";
	case 19 => return "#XM SIMD floating point";
	case 20 => return "#VE virtualization";
	case 21 => return "#CP control protection";
	case => return "UNKNOWN EXCEPTION";
	};
};

fn reg_value(f: *frame, i: size) u64 = {
	switch (i) {
	case 0 => return f.rax;
	case 1 => return f.rbx;
	case 2 => return f.rcx;
	case 3 => return f.rdx;
	case 4 => return f.rsi;
	case 5 => return f.rdi;
	case 6 => return f.rbp;
	case 7 => return f.r8;
	case 8 => return f.r9;
	case 9 => return f.r10;
	case 10 => return f.r11;
	case 11 => return f.r12;
	case 12 => return f.r13;
	case 13 => return f.r14;
	case 14 => return f.r15;
	case => return 0;
	};
};

fn reg_name(i: size) str = {
	const names: [_]str = [
		"RAX", "RBX", "RCX", "RDX", "RSI", "RDI", "RBP", "R8",
		"R9", "R10", "R11", "R12", "R13", "R14", "R15",
	];
	if (i >= len(names)) return "???";
	return names[i];
};

fn panic_screen(vec: u64, err: u64, f: *frame) void = {
	const c = gfx::screen_canvas();
	if (c.w <= 0i32 || c.h <= 0i32) return;
	gfx::canvas_reset(c);
	gfx::fill_rect(c, 0i32, 0i32, c.w, c.h, gfx::rgb(0x0a0303));
	gfx::fill_rect(c, 0i32, 0i32, c.w, 6i32, gfx::rgb(0xd72638));
	gfx::fill_rect(c, 0i32, 6i32, c.w, 1i32, gfx::rgb(0x8f6026));

	const pad: i32 = if (c.w >= 1200i32) 90i32 else 40i32;
	let y: i32 = if (c.h >= 800i32) 64i32 else 34i32;
	const title_scale: i32 = if (c.w >= 1200i32) 3i32 else 2i32;
	gfx::draw_text_tracked(c, pad, y, title_scale, gfx::rgb(0xffb347), "KERNEL PANIC", 2i32);
	y += 8i32 * title_scale + 12i32;
	gfx::draw_text_tracked(c, pad, y, 1i32, gfx::rgb(0xd9b27e),
		"VELA OS / UNRECOVERABLE CPU EXCEPTION / SYSTEM HALTED", 1i32);
	y += 20i32;
	gfx::fill_rect(c, pad, y, c.w - 2i32 * pad, 1i32, gfx::rgb(0x4d371b));
	y += 14i32;

	let b: [192]u8 = [0...];
	let n = 0z;
	text::put(b[..], &n, exception_name(vec));
	text::put(b[..], &n, "  VEC ");
	text::dec(b[..], &n, vec);
	text::put(b[..], &n, "  ERR 0x");
	text::hex(b[..], &n, err, 4);
	gfx::draw_text(c, pad, y, 2i32, gfx::rgb(0xff6b7a), as_str(b[..n]));
	y += 30i32;

	n = 0;
	text::put(b[..], &n, "RIP  0x");
	text::hex(b[..], &n, f.rip, 16);
	text::put(b[..], &n, "   CS 0x");
	text::hex(b[..], &n, f.cs, 4);
	text::put(b[..], &n, "   RFLAGS 0x");
	text::hex(b[..], &n, f.rflags, 8);
	gfx::draw_text(c, pad, y, 1i32, gfx::rgb(0xf0dfc4), as_str(b[..n]));
	y += 16i32;

	n = 0;
	text::put(b[..], &n, "RSP  0x");
	text::hex(b[..], &n, f.rsp, 16);
	text::put(b[..], &n, "   CR2 0x");
	text::hex(b[..], &n, x86::rdcr2(), 16);
	text::put(b[..], &n, "   CR3 0x");
	text::hex(b[..], &n, x86::rdcr3(), 12);
	gfx::draw_text(c, pad, y, 1i32, gfx::rgb(0xf0dfc4), as_str(b[..n]));
	y += 20i32;

	const cols: i32 = if (c.w >= 1000i32) 4i32 else 2i32;
	const colw = (c.w - 2i32 * pad) / cols;
	for (let i = 0z; i < 15; i += 1) {
		const col = (i: i32) % cols;
		const row = (i: i32) / cols;
		const rx = pad + col * colw;
		const ry = y + row * 16i32;
		let rb: [40]u8 = [0...];
		let rn = 0z;
		text::put(rb[..], &rn, reg_name(i));
		text::put(rb[..], &rn, "=0x");
		text::hex(rb[..], &rn, reg_value(f, i), 16);
		gfx::draw_text(c, rx, ry, 1i32, gfx::rgb(0xd9c3a2), as_str(rb[..rn]));
	};
	y += ((15i32 + cols - 1i32) / cols) * 16i32 + 12i32;

	gfx::fill_rect(c, pad, y, c.w - 2i32 * pad, 1i32, gfx::rgb(0x4d371b));
	y += 12i32;
	gfx::draw_text_tracked(c, pad, y, 1i32, gfx::rgb(0xa8743a), "RECENT KERNEL LOG", 1i32);
	y += 16i32;
	const total = klog::log_count();
	let start = 0z;
	if (total > 8) start = total - 8;
	for (let i = start; i < total; i += 1) {
		if (y + 12i32 > c.h - 36i32) break;
		gfx::draw_text(c, pad, y, 1i32, gfx::rgb(0xc0a074), klog::log_line(i));
		y += 14i32;
	};

	gfx::fill_rect(c, 0i32, c.h - 28i32, c.w, 1i32, gfx::rgb(0x2b1e11));
	gfx::draw_text_tracked(c, pad, c.h - 18i32, 1i32, gfx::rgb(0xffb347),
		"HALTED. RESET THE MACHINE TO CONTINUE.", 1i32);
	gfx::present_all(c);
};

fn panic_report(vec: u64, err: u64, f: *frame) never = {
	let b: [192]u8 = [0...];
	let n = 0z;
	text::put(b[..], &n, "PANIC ");
	text::put(b[..], &n, exception_name(vec));
	text::put(b[..], &n, " vec=");
	text::dec(b[..], &n, vec);
	text::put(b[..], &n, " err=0x");
	text::hex(b[..], &n, err, 4);
	klog::line(as_str(b[..n]));

	n = 0;
	text::put(b[..], &n, "PANIC rip=0x");
	text::hex(b[..], &n, f.rip, 16);
	text::put(b[..], &n, " cs=0x");
	text::hex(b[..], &n, f.cs, 4);
	text::put(b[..], &n, " rflags=0x");
	text::hex(b[..], &n, f.rflags, 8);
	text::put(b[..], &n, " rsp=0x");
	text::hex(b[..], &n, f.rsp, 16);
	klog::line(as_str(b[..n]));

	n = 0;
	text::put(b[..], &n, "PANIC cr2=0x");
	text::hex(b[..], &n, x86::rdcr2(), 16);
	text::put(b[..], &n, " cr3=0x");
	text::hex(b[..], &n, x86::rdcr3(), 16);
	klog::line(as_str(b[..n]));

	const groups: [4][4]size = [
		[0, 1, 2, 3], [4, 5, 6, 7], [8, 9, 10, 11], [12, 13, 14, 14],
	];
	for (let g = 0z; g < 4; g += 1) {
		n = 0;
		const count: size = if (g == 3) 3 else 4;
		for (let k = 0z; k < count; k += 1) {
			const idx = groups[g][k];
			text::put(b[..], &n, reg_name(idx));
			text::put(b[..], &n, "=0x");
			text::hex(b[..], &n, reg_value(f, idx), 16);
			if (k + 1 < count) text::putc(b[..], &n, ' ');
		};
		klog::line(as_str(b[..n]));
	};

	if (vec == 14) {
		const pf = err;
		n = 0;
		text::put(b[..], &n, "PANIC #PF ");
		text::put(b[..], &n, if (pf & 1 != 0) "protection" else "not-present");
		text::put(b[..], &n, if (pf & 2 != 0) ", write" else ", read");
		if (pf & 4 != 0) text::put(b[..], &n, ", user");
		if (pf & 8 != 0) text::put(b[..], &n, ", reserved-bit");
		if (pf & 16 != 0) text::put(b[..], &n, ", instruction-fetch");
		klog::line(as_str(b[..n]));
	};

	if (gfx::ready()) panic_screen(vec, err, f);
	x86::halt_forever();
};

// Called from cpu/isr.s with (vec, error_code, frame_ptr).
export @symbol("cpu.isr_dispatch") fn dispatch(vec: u64, err: u64, f: *frame) void = {
	if (vec == 48) {
		dev::on_irq(0);
		apic_eoi();
		return;
	};
	if (vec >= 32 && vec < 48) {
		const irq = (vec - 32): u8;
		if (!ioapic_active() && (irq == 7 || irq == 15)) {
			// Spurious PIC interrupt: do not send EOI.
			return;
		};
		dev::on_irq(irq);
		if (apic_active()) apic_eoi();
		if (!ioapic_active()) dev::pic_eoi(irq);
		return;
	};
	panic_report(vec, err, f);
};
