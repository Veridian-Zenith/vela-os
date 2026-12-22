// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Device service: 8259 PIC, PIT timer, PS/2 keyboard and mouse, CMOS clock.
use klog;
use x86;

let apic_timer_mode = false;
let apic_io_mode = false;

export fn set_apic_mode(timer: bool, io: bool) void = {
	apic_timer_mode = timer;
	apic_io_mode = io;
};

export fn init() void = {
	pic_init();
	pit_init();
	const ok = ps2_init();
	cmos_init();
	// Unmask only the lines that still belong to the 8259.
	if (!apic_timer_mode) pic_unmask(0);
	if (!apic_io_mode) {
		pic_unmask(1);
		pic_unmask(2);
		pic_unmask(12);
	};
	if (apic_timer_mode && apic_io_mode) {
		klog::line("dev: PS/2 on IOAPIC IRQ1/12, CMOS clock ready");
	} else if (apic_timer_mode) {
		klog::line("dev: PS/2 on 8259 PIC, CMOS clock; PIT idle");
	} else {
		klog::line("dev: PIC remapped, PIT 1000 Hz, CMOS clock");
	};
	if (ok) {
		klog::line("dev: PS/2 keyboard and mouse initialized");
	} else {
		klog::line("dev: PS/2 init incomplete; keyboard fallback active");
	};
};

fn pic_init() void = {
	x86::outb(0x20, 0x11);
	x86::io_wait();
	x86::outb(0xa0, 0x11);
	x86::io_wait();
	x86::outb(0x21, 0x20); // IRQ0-7 -> vectors 32-39
	x86::io_wait();
	x86::outb(0xa1, 0x28); // IRQ8-15 -> vectors 40-47
	x86::io_wait();
	x86::outb(0x21, 0x04);
	x86::io_wait();
	x86::outb(0xa1, 0x02);
	x86::io_wait();
	x86::outb(0x21, 0x01);
	x86::io_wait();
	x86::outb(0xa1, 0x01);
	x86::io_wait();
	x86::outb(0x21, 0xff);
	x86::outb(0xa1, 0xff);
};

fn pic_unmask(irq: u8) void = {
	if (irq < 8) {
		const v = x86::inb(0x21) & ~(1: u8 << irq);
		x86::outb(0x21, v);
	} else {
		const v = x86::inb(0xa1) & ~(1: u8 << (irq - 8));
		x86::outb(0xa1, v);
	};
};

export fn pic_eoi(irq: u8) void = {
	if (irq >= 8) x86::outb(0xa0, 0x20);
	x86::outb(0x20, 0x20);
};

// ---- PIT ----
let ticks: u64 = 0;

fn pit_init() void = {
	const divisor: u16 = 1193; // 1,193,182 Hz / 1193 = 1000.15 Hz
	x86::outb(0x43, 0x36);
	x86::outb(0x40, divisor: u8);
	x86::outb(0x40, (divisor >> 8): u8);
};

export fn ticks_ms() u64 = ticks;
export fn uptime_s() u64 = ticks / 1000;

// ---- PS/2 ----
def PS2_DATA: u16 = 0x60;
def PS2_STATUS: u16 = 0x64;

let kbd_ok = false;
let mouse_ok = false;
let shift_down = false;
let caps_lock = false;
let extended = false;
let mouse_packet: [3]u8 = [0...];
let mouse_index: size = 0;
let mouse_prev_buttons: u8 = 0;
let mouse_packet_count: u64 = 0;

fn ps2_wait_write() bool = {
	for (let i = 0z; i < 100000; i += 1) {
		if (x86::inb(PS2_STATUS) & 0x02 == 0) return true;
	};
	return false;
};

fn ps2_wait_read() bool = {
	for (let i = 0z; i < 100000; i += 1) {
		if (x86::inb(PS2_STATUS) & 0x01 != 0) return true;
	};
	return false;
};

fn ps2_flush() void = {
	for (let i = 0z; i < 64; i += 1) {
		if (x86::inb(PS2_STATUS) & 0x01 == 0) break;
		x86::inb(PS2_DATA);
	};
};

fn ps2_send(cmd: u8) bool = {
	if (!ps2_wait_write()) return false;
	x86::outb(PS2_DATA, cmd);
	return true;
};

fn ps2_send_mouse(cmd: u8) bool = {
	if (!ps2_wait_write()) return false;
	x86::outb(PS2_STATUS, 0xd4);
	if (!ps2_wait_write()) return false;
	x86::outb(PS2_DATA, cmd);
	if (!ps2_wait_read()) return false;
	// ACK (0xfa) or resend (0xfe): accept either and let streaming sync itself.
	const ack = x86::inb(PS2_DATA);
	return ack == 0xfa || ack == 0xfe;
};

fn ps2_init() bool = {
	x86::cli();
	// Disable both ports while reconfiguring the controller.
	ps2_wait_write();
	x86::outb(PS2_STATUS, 0xad);
	ps2_wait_write();
	x86::outb(PS2_STATUS, 0xa7);
	ps2_flush();

	// Read the controller configuration byte (0x20 command on port 0x64).
	let cfg: u8 = 0x43;
	ps2_wait_write();
	x86::outb(PS2_STATUS, 0x20);
	if (ps2_wait_read()) {
		const status = x86::inb(PS2_STATUS);
		if (status & 0x20 == 0) cfg = x86::inb(PS2_DATA);
	};
	// Enable IRQ1 and IRQ12, enable both clocks, and force set-1 translation.
	cfg = (cfg | 0x43) & ~0x30;
	cfg |= 0x40;
	ps2_wait_write();
	x86::outb(PS2_STATUS, 0x60);
	ps2_wait_write();
	x86::outb(PS2_DATA, cfg);
	ps2_flush();

	// Enable keyboard and auxiliary ports.
	ps2_wait_write();
	x86::outb(PS2_STATUS, 0xae);
	ps2_wait_write();
	x86::outb(PS2_STATUS, 0xa8);
	ps2_flush();

	// Enable keyboard scanning and consume the ACK so it cannot desync later reads.
	ps2_wait_write();
	x86::outb(PS2_DATA, 0xf4);
	if (ps2_wait_read()) {
		const ack = x86::inb(PS2_DATA);
		kbd_ok = ack == 0xfa || ack == 0xfe;
	} else {
		kbd_ok = false;
	};
	ps2_flush();

	// Mouse: set defaults, then enable data reporting.
	mouse_ok = false;
	for (let attempt = 0z; attempt < 3; attempt += 1) {
		if (ps2_send_mouse(0xf6) && ps2_send_mouse(0xf4)) {
			mouse_ok = true;
			break;
		};
	};
	ps2_flush();
	return kbd_ok || mouse_ok;
};

fn push_key(ascii: u8, special: i32) void = {
	push(event { kind = EV_KEY, a = ascii: i32, b = special, c = 0 });
};

fn kbd_map_char(code: u8, shift: bool, caps: bool) u8 = {
	// Letters.
	let letter: u8 = 0;
	if (code >= 0x10 && code <= 0x19) {
		const row: [_]u8 = ['q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p'];
		letter = row[code - 0x10: size];
	} else if (code >= 0x1e && code <= 0x26) {
		const row: [_]u8 = ['a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l'];
		letter = row[code - 0x1e: size];
	} else if (code >= 0x2c && code <= 0x32) {
		const row: [_]u8 = ['z', 'x', 'c', 'v', 'b', 'n', 'm'];
		letter = row[code - 0x2c: size];
	};
	if (letter != 0) {
		if (shift != caps) return letter - 32;
		return letter;
	};

	if (code >= 0x02 && code <= 0x0b) {
		if (code == 0x0b) {
			return if (shift) ')' else '0';
		};
		if (shift) {
			const sym: [_]u8 = ['!', '@', '#', '$', '%', '^', '&', '*', '('];
			return sym[code - 0x02: size];
		};
		return '1' + (code - 0x02);
	};

	switch (code) {
	case 0x0c => return if (shift) '_' else '-';
	case 0x0d => return if (shift) '+' else '=';
	case 0x1a => return if (shift) '{' else '[';
	case 0x1b => return if (shift) '}' else ']';
	case 0x27 => return if (shift) ':' else ';';
	case 0x28 => return if (shift) '"' else '\'';
	case 0x29 => return if (shift) '~' else '`';
	case 0x2b => return if (shift) '|' else '\\';
	case 0x33 => return if (shift) '<' else ',';
	case 0x34 => return if (shift) '>' else '.';
	case 0x35 => return if (shift) '?' else '/';
	case 0x39 => return ' ';
	case => return 0;
	};
};

fn kbd_scancode(sc: u8) void = {
	if (sc == 0xe0) {
		extended = true;
		return;
	};
	const was_ext = extended;
	extended = false;
	const release = sc & 0x80 != 0;
	const code = sc & 0x7f;

	if (!was_ext) {
		if (code == 0x2a || code == 0x36) {
			shift_down = !release;
			return;
		};
		if (code == 0x3a && !release) {
			caps_lock = !caps_lock;
			return;
		};
	};
	if (release) return;

	if (was_ext) {
		switch (code) {
		case 0x48 => push_key(0, KEY_UP);
		case 0x50 => push_key(0, KEY_DOWN);
		case 0x4b => push_key(0, KEY_LEFT);
		case 0x4d => push_key(0, KEY_RIGHT);
		case 0x53 => push_key(0, KEY_DELETE);
		case 0x47 => push_key(0, KEY_HOME);
		case 0x4f => push_key(0, KEY_END);
		case 0x49 => push_key(0, KEY_PGUP);
		case 0x51 => push_key(0, KEY_PGDN);
		case 0x1c => push_key('\n', 0);
		case => void;
		};
		return;
	};

	switch (code) {
	case 0x01 => push_key(0, KEY_ESC);
	case 0x0e => push_key(0, KEY_BACKSPACE);
	case 0x0f => push_key(0, KEY_TAB);
	case 0x1c => push_key('\n', 0);
	case => {
		const ch = kbd_map_char(code, shift_down, caps_lock);
		if (ch != 0) push_key(ch, 0);
	};
	};
};

fn mouse_packet_done() void = {
	const b0 = mouse_packet[0];
	if (b0 & 0x08 == 0) {
		mouse_index = 0;
		return;
	};
	if (b0 & 0xc0 != 0) return; // X/Y overflow: drop packet
	const dx = mouse_packet[1]: i32 - (if (b0 & 0x10 != 0) (256: i32) else (0: i32));
	const dy = mouse_packet[2]: i32 - (if (b0 & 0x20 != 0) (256: i32) else (0: i32));
	if (dx != 0 || dy != 0) {
		// PS/2 Y is positive upward; screen Y is positive downward.
		push(event { kind = EV_MOUSE_MOVE, a = dx * 2, b = -dy * 2, c = 0 });
	};
	const buttons = b0 & 0x07;
	const left = buttons & 0x01 != 0;
	const right = buttons & 0x02 != 0;
	const prev_left = mouse_prev_buttons & 0x01 != 0;
	const prev_right = mouse_prev_buttons & 0x02 != 0;
	if (left != prev_left) {
		push(event { kind = EV_MOUSE_BUTTON, a = 1, b = if (left) 1 else 0, c = 0 });
	};
	if (right != prev_right) {
		push(event { kind = EV_MOUSE_BUTTON, a = 2, b = if (right) 1 else 0, c = 0 });
	};
	mouse_prev_buttons = buttons;
	mouse_packet_count += 1;
};

fn ps2_byte(aux: bool, byte: u8) void = {
	if (!aux) {
		// Ignore keyboard ACK/echo bytes.
		if (byte == 0xfa || byte == 0xfe || byte == 0xee) return;
		kbd_scancode(byte);
		return;
	};
	if (mouse_index == 0) {
		if (byte & 0x08 == 0) return;
		mouse_packet[0] = byte;
		mouse_index = 1;
	} else if (mouse_index == 1) {
		mouse_packet[1] = byte;
		mouse_index = 2;
	} else {
		mouse_packet[2] = byte;
		mouse_index = 0;
		mouse_packet_done();
	};
};

fn ps2_service() void = {
	for (let n = 0z; n < 32; n += 1) {
		const status = x86::inb(PS2_STATUS);
		if (status & 0x01 == 0) break;
		const byte = x86::inb(PS2_DATA);
		ps2_byte(status & 0x20 != 0, byte);
	};
};

export fn on_irq(irq: u8) void = {
	if (irq == 0) {
		ticks += 1;
	} else if (irq == 1 || irq == 12) {
		ps2_service();
	};
};

export fn device_status() u32 = {
	let v: u32 = 0;
	if (kbd_ok) v |= 1;
	if (mouse_ok) v |= 2;
	return v;
};

export fn mouse_packets() u64 = mouse_packet_count;
