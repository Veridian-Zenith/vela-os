// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Input event queue shared between IRQ handlers and the desktop loop.
use x86;

export type event = struct {
	kind: u32,
	a: i32,
	b: i32,
	c: i32,
};

export def EV_KEY: u32 = 1;           // a = ASCII (0 for special), b = special key code
export def EV_MOUSE_MOVE: u32 = 2;    // a = dx, b = dy
export def EV_MOUSE_BUTTON: u32 = 3;  // a = button (1 left, 2 right), b = 1 press / 0 release

export def KEY_UP: i32 = 1;
export def KEY_DOWN: i32 = 2;
export def KEY_LEFT: i32 = 3;
export def KEY_RIGHT: i32 = 4;
export def KEY_BACKSPACE: i32 = 5;
export def KEY_ESC: i32 = 6;
export def KEY_DELETE: i32 = 7;
export def KEY_HOME: i32 = 8;
export def KEY_END: i32 = 9;
export def KEY_PGUP: i32 = 10;
export def KEY_PGDN: i32 = 11;
export def KEY_TAB: i32 = 12;

let queue: [256]event = [event { kind = 0, a = 0, b = 0, c = 0 }...];
let q_head: u32 = 0;
let q_tail: u32 = 0;
let dropped: u64 = 0;

export fn push(ev: event) void = {
	const next = (q_tail + 1) % 256;
	if (next == q_head) {
		dropped += 1;
		return;
	};
	queue[q_tail] = ev;
	q_tail = next;
};

export fn poll_event(out: *event) bool = {
	x86::cli();
	if (q_head == q_tail) {
		x86::sti();
		return false;
	};
	*out = queue[q_head];
	q_head = (q_head + 1) % 256;
	x86::sti();
	return true;
};

export fn dropped_events() u64 = dropped;
