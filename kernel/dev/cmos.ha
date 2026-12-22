// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// CMOS real-time clock, used for the desktop clock and shell date command.
// Time reads wait out update-in-progress and re-read until the seconds field
// is stable, then decode both BCD and binary, 24-hour and 12-hour modes.
use acpi;
use x86;

type raw_time = struct {
	sec: u8,
	min: u8,
	hour: u8,
	day: u8,
	month: u8,
	year: u8,
	status_b: u8,
};

fn cmos_read(reg: u8) u8 = {
	x86::outb(0x70, reg);
	x86::io_wait();
	return x86::inb(0x71);
};

fn cmos_wait() void = {
	for (let i = 0z; i < 100000; i += 1) {
		if (cmos_read(0x0a) & 0x80 == 0) break;
	};
};

fn bcd_to_bin(v: u8) u8 = (v & 0x0f) + (v >> 4) * 10;

fn snapshot() raw_time = {
	for (let attempt = 0z; attempt < 4; attempt += 1) {
		cmos_wait();
		let r = raw_time {
			sec = cmos_read(0x00),
			min = cmos_read(0x02),
			hour = cmos_read(0x04),
			day = cmos_read(0x07),
			month = cmos_read(0x08),
			year = cmos_read(0x09),
			status_b = cmos_read(0x0b),
		};
		cmos_wait();
		const sec2 = cmos_read(0x00);
		if (r.sec == sec2 && (r.status_b & 0x80) == 0) return r;
	};
	// Last attempt without the stability retry; better than returning zeros.
	cmos_wait();
	return raw_time {
		sec = cmos_read(0x00),
		min = cmos_read(0x02),
		hour = cmos_read(0x04),
		day = cmos_read(0x07),
		month = cmos_read(0x08),
		year = cmos_read(0x09),
		status_b = cmos_read(0x0b),
	};
};

fn decode_hour(raw: u8, status_b: u8) u8 = {
	const bcd = (status_b & 0x04) == 0;
	const h12 = (status_b & 0x02) == 0;
	let h = raw;
	let pm = false;
	if (h12) {
		pm = (h & 0x80) != 0;
		h &= 0x7f;
	};
	if (bcd) h = bcd_to_bin(h);
	if (h12) {
		h %= 12;
		if (pm) h += 12;
	};
	return h;
};

export fn cmos_init() void = {
	// Read the status registers once so a dead RTC is noticed early in the log.
	const _ = cmos_read(0x0b);
};

export fn rtc_time() (u8, u8, u8) = {
	const r = snapshot();
	let sec = r.sec;
	let min = r.min;
	if ((r.status_b & 0x04) == 0) {
		sec = bcd_to_bin(sec);
		min = bcd_to_bin(min);
	};
	return (decode_hour(r.hour, r.status_b), min, sec);
};

export fn rtc_date() (u8, u8, u16) = {
	const r = snapshot();
	const bcd = (r.status_b & 0x04) == 0;
	let day = r.day;
	let month = r.month;
	let year = r.year;
	if (bcd) {
		day = bcd_to_bin(day);
		month = bcd_to_bin(month);
		year = bcd_to_bin(year);
	};
	let century: u16 = 0;
	const cidx = acpi::century_index();
	const c = cmos_read(if (cidx != 0) cidx else 0x32);
	const cv = if (bcd) bcd_to_bin(c) else c;
	if (cv >= 19 && cv <= 99) century = cv: u16;
	const full = if (century > 0) century * 100 + year: u16 else 2000 + year: u16;
	return (day, month, full);
};
