// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Vela desktop: compositor, window manager, top bar, dock, monitor, files,
// and software cursor. The visual language follows the Veridian Zenith forge
// theme: warm void black, blueprint grid, amber rules, tracked labels and
// ember glows. Everything is drawn into the gfx backbuffer; moving the cursor
// only presents the two small cursor rectangles.
use acpi;
use caps;
use dev;
use fs;
use gfx;
use klog;
use mem;
use rt;
use shell;
use text;
use x86;

type window = struct {
	x: i32,
	y: i32,
	w: i32,
	h: i32,
	rx: i32,
	ry: i32,
	rw: i32,
	rh: i32,
	open: bool,
	minimized: bool,
	maximized: bool,
};

const TOP_H: i32 = 40i32;
const TITLE_H: i32 = 36i32;
const DOCK_W: i32 = 260i32;
const DOCK_H: i32 = 64i32;
const DOCK_BOTTOM: i32 = 16i32;
const ICON_SIZE: i32 = 42i32;
const MIN_W: i32 = 400i32;
const MIN_H: i32 = 300i32;
const CUR_W: i32 = 14i32;
const CUR_H: i32 = 20i32;
const FILE_LIST_W: i32 = 136i32;
const FILE_ROW_Y0: i32 = 28i32;
const FILE_ROW_STEP: i32 = 25i32;
const FILE_ROW_H: i32 = 23i32;

// Elder-mark rune bitmaps (8x8, bit 0 is the left column).
const runes: [5][7]u8 = [
	[0x18, 0x3C, 0x36, 0x33, 0x18, 0x18, 0x18], // Tiwaz
	[0x18, 0x18, 0x5A, 0x3C, 0x18, 0x18, 0x18], // Algiz
	[0x06, 0x26, 0x26, 0x1E, 0x26, 0x26, 0x06], // Fehu
	[0x63, 0x36, 0x1C, 0x08, 0x1C, 0x36, 0x63], // Gebo
	[0x38, 0x0C, 0x0C, 0x38, 0x30, 0x30, 0x0E], // Sowilo
];

let W: i32 = 0i32;
let H: i32 = 0i32;
let wallpaper: []u32 = [];
let wins: [3]window = [window {
	x = 0i32, y = 0i32, w = 0i32, h = 0i32,
	rx = 0i32, ry = 0i32, rw = 0i32, rh = 0i32,
	open = true, minimized = false, maximized = false,
}...];
let z: [3]size = [2, 1, 0]; // back to front: files, monitor, terminal
let focus: i32 = 0i32;
let files_selected: size = 0;

let mouse_x: i32 = 0i32;
let mouse_y: i32 = 0i32;
let drag_win: i32 = -1i32;
let drag_dx: i32 = 0i32;
let drag_dy: i32 = 0i32;
let resize_win: i32 = -1i32;
let resize_mx: i32 = 0i32;
let resize_my: i32 = 0i32;
let resize_w0: i32 = 0i32;
let resize_h0: i32 = 0i32;
let hover_key: i32 = -1i32;
let last_title_ms: u64 = 0;
let last_title_idx: i32 = -1i32;

let fps: u32 = 0;
let frames_second: u32 = 0;
let fps_hist: [32]u32 = [0...];
let fps_hist_pos: size = 0;
let fps_hist_n: size = 0;

let cursor_bg: [20 * 14]u32 = [0...];
let cursor_bitmap: [18]u16 = [
	0x001, 0x003, 0x007, 0x00f, 0x01f, 0x03f, 0x07f, 0x0ff, 0x1ff,
	0x3ff, 0x7ff, 0x070, 0x1f0, 0x370, 0x670, 0x070, 0x070, 0x070,
];
let cursor_saved = false;
let cursor_old_x: i32 = 0i32;
let cursor_old_y: i32 = 0i32;

// ---- palette -------------------------------------------------------------

fn col_void() u32 = gfx::rgb(0x050403);
fn col_bar() u32 = gfx::rgb(0x070504);
fn col_dock() u32 = gfx::rgb(0x0B0806);
fn col_panel() u32 = gfx::rgb(0x080605);
fn col_title() u32 = gfx::rgb(0x100B07);
fn col_inside() u32 = gfx::rgb(0x0A0806);
fn col_raised() u32 = gfx::rgb(0x120D08);
fn col_tile() u32 = gfx::rgb(0x110C08);
fn col_tile_hot() u32 = gfx::rgb(0x1C130A);
fn col_select() u32 = gfx::rgb(0x24170B);
fn col_line() u32 = gfx::rgb(0x2B1E11);
fn col_line_mid() u32 = gfx::rgb(0x4D371B);
fn col_line_hot() u32 = gfx::rgb(0x8F6026);
fn col_amber() u32 = gfx::rgb(0xFFB347);
fn col_amber_hi() u32 = gfx::rgb(0xFFE2B8);
fn col_amber_soft() u32 = gfx::rgb(0xD9B27E);
fn col_amber_dim() u32 = gfx::rgb(0xA8743A);
fn col_dim_amber() u32 = gfx::rgb(0x8F6A3E);
fn col_gold() u32 = gfx::rgb(0xFFD700);
fn col_red() u32 = gfx::rgb(0xD72638);
fn col_red_hi() u32 = gfx::rgb(0xFF6B7A);
fn col_text() u32 = gfx::rgb(0xF0DFC4);
fn col_text_soft() u32 = gfx::rgb(0xD9C3A2);
fn col_text_dim() u32 = gfx::rgb(0xC0A074);
fn col_text_faint() u32 = gfx::rgb(0x9C7D55);
fn col_icon() u32 = gfx::rgb(0xC39A64);

// ---- helpers -------------------------------------------------------------

fn as_str(b: []u8) str = *(&b: *str);

fn slice_str(b: []u8, start: size, end: size) str = {
	const sub = b[start..end];
	return *(&sub: *str);
};

fn min_i(a: i32, b: i32) i32 = if (a < b) a else b;
fn clamp_i(v: i32, lo: i32, hi: i32) i32 = {
	if (v < lo) return lo;
	if (v > hi) return hi;
	return v;
};

fn put_px(c: *gfx::canvas, x: i32, y: i32, color: u32) void = {
	if (x < 0i32 || y < 0i32 || x >= c.w || y >= c.h) return;
	c.px[(y: size) * (c.w: size) + (x: size)] = color;
};

fn set_restore(w: *window, x: i32, y: i32, ww: i32, hh: i32) void = {
	w.x = x;
	w.y = y;
	w.w = ww;
	w.h = hh;
	w.rx = x;
	w.ry = y;
	w.rw = ww;
	w.rh = hh;
	w.open = true;
	w.minimized = false;
	w.maximized = false;
};

fn layout_windows() void = {
	if (W >= 1366i32 && H >= 720i32) {
		const gap = clamp_i(W / 24i32, 24i32, 120i32);
		let tw = W * 52i32 / 100i32;
		tw = clamp_i(tw, 848i32, 880i32);
		let rw = W * 30i32 / 100i32;
		if (rw < 340i32) rw = 340i32;
		if (rw > 500i32) rw = 500i32;
		const total = tw + gap + rw;
		const left = (W - total) / 2i32;
		const top0 = TOP_H + 28i32;
		const bottom_room = DOCK_H + DOCK_BOTTOM + 24i32;
		let avail = H - top0 - bottom_room;
		if (avail < 300i32) avail = 300i32;
		let th = avail - 24i32;
		if (th > 740i32) th = 740i32;
		if (th < 300i32) th = 300i32;
		let top = top0;
		if (avail - th > 24i32) top = top0 + (avail - th) / 2i32 - 12i32;
		const mh = min_i(368i32, th * 52i32 / 100i32);
		const fh = th - mh - 18i32;
		set_restore(&wins[0], left, top, tw, th);
		set_restore(&wins[1], left + tw + gap, top, rw, mh);
		set_restore(&wins[2], left + tw + gap, top + mh + 18i32, rw, fh);
	} else {
		const margin = 24i32;
		const top = TOP_H + 20i32;
		let th = H - top - DOCK_H - DOCK_BOTTOM - 20i32;
		if (th < 240i32) th = 240i32;
		const tw = W - 2i32 * margin;
		set_restore(&wins[0], margin, top, tw, th);
		let mh = th - 30i32;
		if (mh > 340i32) mh = 340i32;
		set_restore(&wins[1], margin + 18i32, top + 18i32, tw - 36i32, mh);
		let fh = th - 52i32;
		if (fh > 300i32) fh = 300i32;
		set_restore(&wins[2], margin + 36i32, top + 36i32, tw - 72i32, fh);
	};
	z = [2, 1, 0];
	focus = 0i32;
};

export fn init(token: caps::handle) bool = {
	if (!caps::check(token, caps::CAP_UI) ||
		!caps::check(token, caps::CAP_GFX) ||
		!caps::check(token, caps::CAP_INPUT) ||
		!caps::check(token, caps::CAP_TIMER)) {
		return false;
	};
	const c = gfx::screen_canvas();
	W = c.w;
	H = c.h;
	if (W < 640i32 || H < 480i32) return false;
	mouse_x = W / 2i32;
	mouse_y = H / 2i32;
	layout_windows();
	build_wallpaper();
	if (len(wallpaper) == 0) return false;
	hover_key = compute_hover(mouse_x, mouse_y);
	klog::line("ui: wallpaper built, compositor ready");
	return true;
};

// ---- wallpaper -----------------------------------------------------------

fn wal_blend(x: i32, y: i32, sr: i64, sg: i64, sb: i64, alpha: i64) void = {
	if (x < 0i32 || y < 0i32 || x >= W || y >= H) return;
	const idx = (y: size) * (W: size) + (x: size);
	const old = wallpaper[idx];
	let r: i64 = 0, g: i64 = 0, b: i64 = 0;
	if (gfx::format() == 1) {
		r = ((old >> 16) & 0xff): i64;
		g = ((old >> 8) & 0xff): i64;
		b = (old & 0xff): i64;
	} else {
		b = ((old >> 16) & 0xff): i64;
		g = ((old >> 8) & 0xff): i64;
		r = (old & 0xff): i64;
	};
	const inv = 255i64 - alpha;
	r = (sr * alpha + r * inv) / 255i64;
	g = (sg * alpha + g * inv) / 255i64;
	b = (sb * alpha + b * inv) / 255i64;
	wallpaper[idx] = gfx::pack(r: u32, g: u32, b: u32);
};

fn draw_rune(rune_idx: size, x: i32, y: i32, scale: i32, alpha: i64) void = {
	for (let row = 0i32; row < 7i32; row += 1) {
		const bits = runes[rune_idx][row: size];
		for (let col = 0i32; col < 8i32; col += 1) {
			if (bits & (1: u8 << col: u8) == 0) continue;
			for (let dy = 0i32; dy < scale; dy += 1) {
				for (let dx = 0i32; dx < scale; dx += 1) {
					wal_blend(x + col * scale + dx, y + row * scale + dy, 255i64, 179i64, 71i64, alpha);
				};
			};
		};
	};
};

fn build_wallpaper() void = {
	const total = (W * H): size;
	wallpaper = alloc([0u32...], total)!;
	// Warm amber bloom top-right, ember-red bloom bottom-left.
	const g1x = (W * 74i32 / 100i32): i64;
	const g1y = (H * 6i32 / 100i32): i64;
	const g1r = (W * 46i32 / 100i32): i64;
	const g2x = (W * 6i32 / 100i32): i64;
	const g2y = (H * 98i32 / 100i32): i64;
	const g2r = (W * 40i32 / 100i32): i64;
	const r1sq = g1r * g1r;
	const r2sq = g2r * g2r;
	for (let y = 0i32; y < H; y += 1) {
		const y28 = y % 28i32 == 0;
		const y112 = y % 112i32 == 0;
		const dy1 = (y: i64) - g1y;
		const dy2 = (y: i64) - g2y;
		for (let x = 0i32; x < W; x += 1) {
			let r: i64 = 5, g: i64 = 4, b: i64 = 3;
			const dx1 = (x: i64) - g1x;
			const d1 = dx1 * dx1 + dy1 * dy1;
			if (d1 < r1sq) {
				const f = (r1sq - d1) * 100i64 / r1sq;
				r += f * 12i64 / 100i64;
				g += f * 8i64 / 100i64;
				b += f * 3i64 / 100i64;
			};
			const dx2 = (x: i64) - g2x;
			const d2 = dx2 * dx2 + dy2 * dy2;
			if (d2 < r2sq) {
				const f = (r2sq - d2) * 100i64 / r2sq;
				r += f * 22i64 / 100i64;
				g += f * 3i64 / 100i64;
				b += f * 6i64 / 100i64;
			};
			// Blueprint grid: amber lines every 28 px, stronger every 112 px.
			if (y112 || x % 112i32 == 0) {
				r += 9;
				g += 6;
				b += 3;
			} else if (y28 || x % 28i32 == 0) {
				r += 13;
				g += 9;
				b += 3;
			};
			if (r > 255) r = 255;
			if (g > 255) g = 255;
			if (b > 255) b = 255;
			wallpaper[(y: size) * (W: size) + (x: size)] = gfx::pack(r: u32, g: u32, b: u32);
		};
	};
	// Faint elder marks scattered across the blueprint substrate.
	draw_rune(0, W * 5i32 / 100i32, H * 20i32 / 100i32, 3i32, 92);
	draw_rune(3, W * 30i32 / 100i32, H * 7i32 / 100i32, 2i32, 70);
	draw_rune(1, W * 35i32 / 100i32, H * 86i32 / 100i32, 3i32, 84);
	draw_rune(4, W * 61i32 / 100i32, H * 73i32 / 100i32, 2i32, 62);
	draw_rune(2, W * 90i32 / 100i32, H * 82i32 / 100i32, 3i32, 88);
	draw_rune(0, W * 94i32 / 100i32, H * 44i32 / 100i32, 2i32, 72);
	draw_rune(4, W * 14i32 / 100i32, H * 54i32 / 100i32, 2i32, 56);
	draw_rune(1, W * 70i32 / 100i32, H * 5i32 / 100i32, 2i32, 60);
};

// ---- top bar -------------------------------------------------------------

fn draw_topbar(c: *gfx::canvas, now_ms: u64) void = {
	gfx::fill_rect(c, 0i32, 0i32, W, TOP_H, col_bar());
	gfx::fill_rect(c, 0i32, TOP_H - 1i32, W, 1i32, col_line());
	const rule_w: i32 = 260i32;
	gfx::fill_rect(c, W / 2i32 - rule_w / 2i32, TOP_H - 1i32, rule_w, 1i32, col_line_mid());
	gfx::fill_rect(c, W / 2i32 - 44i32, TOP_H - 1i32, 88i32, 1i32, col_amber());

	// Amber sigil tile and wordmark.
	gfx::fill_round_rect(c, 18i32, 8i32, 24i32, 24i32, 6i32, col_amber());
	gfx::draw_text(c, 22i32, 12i32, 2i32, col_void(), "V");
	gfx::draw_text_tracked(c, 50i32, 12i32, 2i32, col_amber_hi(), "VELA", 1i32);
	if (W >= 760i32) {
		const vw = gfx::text_width_tracked("VELA", 2i32, 1i32);
		gfx::draw_text_tracked(c, 50i32 + vw + 10i32, 16i32, 1i32, col_text_dim(), "OS 0.1", 1i32);
	};

	// Center status pill.
	if (W >= 1080i32) {
		const pill = "HARE + QBE / SINGLE ADDRESS SPACE";
		const tw = gfx::text_width_tracked(pill, 1i32, 1i32);
		const pw = tw + 38i32;
		const px = W / 2i32 - pw / 2i32;
		const py: i32 = 9i32;
		gfx::fill_round_rect(c, px, py, pw, 22i32, 11i32, col_line_mid());
		gfx::fill_round_rect(c, px + 1i32, py + 1i32, pw - 2i32, 20i32, 10i32, col_dock());
		const pulse = if (now_ms / 700 % 2 == 0) col_amber() else col_dim_amber();
		gfx::fill_circle(c, px + 15i32, py + 11i32, 2i32, pulse);
		gfx::draw_text_tracked(c, px + 25i32, py + 7i32, 1i32, col_amber_soft(), pill, 1i32);
	};

	// Date and wall clock from the CMOS RTC.
	const (day, month, year) = dev::rtc_date();
	const months: [_]str = [
		"JAN", "FEB", "MAR", "APR", "MAY", "JUN",
		"JUL", "AUG", "SEP", "OCT", "NOV", "DEC",
	];
	let db: [24]u8 = [0...];
	let dn = 0z;
	text::dec_pad(db[..], &dn, day: u64, 2);
	text::putc(db[..], &dn, ' ');
	if (month >= 1 && month <= 12) text::put(db[..], &dn, months[(month - 1): size]);
	text::putc(db[..], &dn, ' ');
	text::dec(db[..], &dn, year: u64);
	const date_s = as_str(db[..dn]);

	const (hh, mm, ss) = dev::rtc_time();
	let tb: [16]u8 = [0...];
	let tn = 0z;
	text::dec_pad(tb[..], &tn, hh: u64, 2);
	text::putc(tb[..], &tn, ':');
	text::dec_pad(tb[..], &tn, mm: u64, 2);
	text::putc(tb[..], &tn, ':');
	text::dec_pad(tb[..], &tn, ss: u64, 2);
	const clock_s = as_str(tb[..tn]);
	const clock_w = 8i32 * 16i32;
	const cx = W - 22i32 - clock_w;
	gfx::draw_text(c, cx, 12i32, 2i32, col_amber_hi(), clock_s);
	const pulse_c = if (now_ms / 800 % 2 == 0) col_amber() else col_line_mid();
	gfx::fill_circle(c, cx - 14i32, 20i32, 3i32, pulse_c);
	if (W >= 940i32) {
		const dw = gfx::text_width_tracked(date_s, 1i32, 1i32);
		gfx::draw_text_tracked(c, cx - 28i32 - dw, 16i32, 1i32, col_text_dim(), date_s, 1i32);
	};
};

// ---- dock ----------------------------------------------------------------

fn dock_x() i32 = W / 2i32 - DOCK_W / 2i32;
fn dock_y() i32 = H - DOCK_BOTTOM - DOCK_H;
fn icon_x(i: size) i32 = if (i < 3) dock_x() + 14i32 + (i: i32) * 56i32 else dock_x() + 196i32;
fn icon_y() i32 = dock_y() + 11i32;

fn dock_item_at(mx: i32, my: i32) i32 = {
	if (mx < dock_x() || mx >= dock_x() + DOCK_W || my < dock_y() || my >= dock_y() + DOCK_H) {
		return -1i32;
	};
	for (let i = 0z; i < 4; i += 1) {
		const ix = icon_x(i);
		if (mx >= ix - 4i32 && mx < ix + ICON_SIZE + 4i32) return i: i32;
	};
	return -1i32;
};

fn draw_dock_icon(c: *gfx::canvas, i: size, ix: i32, iy: i32, ink: u32, tile: u32) void = {
	if (i == 0) {
		gfx::draw_text(c, ix + 5i32, iy + 13i32, 2i32, ink, ">_");
	} else if (i == 1) {
		gfx::fill_rect(c, ix + 11i32, iy + 25i32, 4i32, 7i32, ink);
		gfx::fill_rect(c, ix + 18i32, iy + 20i32, 4i32, 12i32, ink);
		gfx::fill_rect(c, ix + 25i32, iy + 14i32, 4i32, 18i32, ink);
		gfx::fill_rect(c, ix + 9i32, iy + 32i32, 24i32, 1i32, ink);
	} else if (i == 2) {
		gfx::fill_round_rect(c, ix + 8i32, iy + 13i32, 13i32, 5i32, 2i32, ink);
		gfx::fill_round_rect(c, ix + 8i32, iy + 16i32, 26i32, 15i32, 2i32, ink);
		gfx::fill_rect(c, ix + 12i32, iy + 22i32, 18i32, 2i32, tile);
	} else {
		gfx::fill_circle(c, ix + 21i32, iy + 23i32, 9i32, ink);
		gfx::fill_circle(c, ix + 21i32, iy + 23i32, 6i32, tile);
		gfx::fill_rect(c, ix + 19i32, iy + 10i32, 5i32, 10i32, tile);
		gfx::fill_rect(c, ix + 20i32, iy + 11i32, 3i32, 12i32, ink);
	};
};

fn draw_dock(c: *gfx::canvas, now_ms: u64) void = {
	const _ = now_ms;
	const dx = dock_x();
	const dy = dock_y();
	// Soft stacked shadow under the floating dock.
	gfx::fill_round_rect_alpha(c, dx + 4i32, dy + 9i32, DOCK_W, DOCK_H, 22i32, 0x000000, 110);
	gfx::fill_round_rect_alpha(c, dx + 1i32, dy + 5i32, DOCK_W - 2i32, DOCK_H, 21i32, 0x000000, 90);
	gfx::fill_round_rect(c, dx, dy, DOCK_W, DOCK_H, 20i32, col_line_mid());
	gfx::fill_round_rect(c, dx + 1i32, dy + 1i32, DOCK_W - 2i32, DOCK_H - 2i32, 19i32, col_dock());
	gfx::fill_rect(c, dx + 26i32, dy + 1i32, DOCK_W - 52i32, 1i32, col_line_hot());
	gfx::fill_rect(c, dx + 183i32, dy + 16i32, 1i32, DOCK_H - 32i32, col_line());

	const labels: [_]str = ["TERMINAL", "MONITOR", "FILES", "POWER"];
	const hov = dock_item_at(mouse_x, mouse_y);
	for (let i = 0z; i < 4; i += 1) {
		const ix = icon_x(i);
		const iy = icon_y();
		const hovered = hov == i: i32;
		const is_power = i == 3;
		const running = !is_power && wins[i].open;
		const focused = !is_power && wins[i].open && focus == i: i32;
		let tile = col_tile();
		let border = col_line();
		let ink = col_icon();
		if (hovered) {
			tile = if (is_power) gfx::rgb(0x1E0A0C) else col_tile_hot();
			border = if (is_power) col_red() else col_line_hot();
			ink = if (is_power) col_red_hi() else col_amber();
		} else if (focused) {
			tile = col_tile_hot();
			border = col_amber_dim();
			ink = col_amber();
		};
		gfx::fill_round_rect(c, ix, iy, ICON_SIZE, ICON_SIZE, 11i32, border);
		gfx::fill_round_rect(c, ix + 1i32, iy + 1i32, ICON_SIZE - 2i32, ICON_SIZE - 2i32, 10i32, tile);
		draw_dock_icon(c, i, ix, iy, ink, tile);
		if (running) {
			if (focused) {
				gfx::fill_round_rect(c, ix + 11i32, dy + 54i32, 20i32, 3i32, 1i32, col_amber());
			} else {
				gfx::fill_rect(c, ix + 18i32, dy + 54i32, 6i32, 3i32, col_amber_dim());
			};
		} else if (!is_power && wins[i].minimized) {
			gfx::fill_circle(c, ix + 21i32, dy + 55i32, 2i32, col_amber_dim());
			gfx::fill_circle(c, ix + 21i32, dy + 55i32, 1i32, tile);
		};
	};

	// Tracked tooltip above the hovered icon.
	if (hov >= 0) {
		const label = labels[hov: size];
		const tw = gfx::text_width_tracked(label, 1i32, 1i32);
		const twd = tw + 20i32;
		const tx = icon_x(hov: size) + 21i32 - twd / 2i32;
		const ty = dy - 28i32;
		gfx::fill_round_rect(c, tx, ty, twd, 20i32, 8i32, col_line_mid());
		gfx::fill_round_rect(c, tx + 1i32, ty + 1i32, twd - 2i32, 18i32, 7i32, col_inside());
		gfx::draw_text_tracked(c, tx + 10i32, ty + 6i32, 1i32, col_amber_soft(), label, 1i32);
	};
};

// ---- monitor window ------------------------------------------------------

fn draw_stat_tile(c: *gfx::canvas, x: i32, y: i32, w: i32, h: i32, label: str, value: str, value_col: u32, note: str) void = {
	gfx::fill_round_rect(c, x, y, w, h, 8i32, col_line());
	gfx::fill_round_rect(c, x + 1i32, y + 1i32, w - 2i32, h - 2i32, 7i32, col_raised());
	gfx::draw_text_tracked(c, x + 10i32, y + 8i32, 1i32, col_text_faint(), label, 1i32);
	gfx::draw_text(c, x + 10i32, y + 22i32, 2i32, value_col, value);
	if (len(note) > 0) {
		const nw = gfx::text_width_tracked(note, 1i32, 1i32);
		gfx::draw_text_tracked(c, x + w - 10i32 - nw, y + 29i32, 1i32, col_text_faint(), note, 1i32);
	};
};

fn draw_meter(c: *gfx::canvas, x: i32, y: i32, w: i32, label: str, used: u64, total: u64, unit: str) void = {
	gfx::draw_text_tracked(c, x, y, 1i32, col_text_faint(), label, 1i32);
	let b: [96]u8 = [0...];
	let n = 0z;
	text::dec(b[..], &n, used);
	text::put(b[..], &n, " / ");
	text::dec(b[..], &n, total);
	text::putc(b[..], &n, ' ');
	text::put(b[..], &n, unit);
	const vw = gfx::text_width(as_str(b[..n]), 1i32);
	gfx::draw_text(c, x + w - vw, y, 1i32, col_text_dim(), as_str(b[..n]));
	const by = y + 12i32;
	gfx::fill_round_rect(c, x, by, w, 6i32, 3i32, gfx::rgb(0x1D140C));
	let frac = 0i32;
	if (total > 0) frac = (w * (used: i32)) / (total: i32);
	if (frac < 6i32) frac = 6i32;
	if (frac > w) frac = w;
	gfx::fill_round_rect(c, x, by, frac, 6i32, 3i32, col_amber());
	if (frac >= 10i32) {
		gfx::fill_round_rect(c, x + frac - 6i32, by, 6i32, 6i32, 3i32, col_amber_hi());
	};
};

fn draw_monitor(c: *gfx::canvas, x: i32, y: i32, w: i32, h: i32) void = {
	gfx::set_clip(c, x, y, w, h);
	const px = x + 12i32;
	const py = y + 12i32;
	const pw = w - 24i32;
	const ph = h - 24i32;
	if (pw < 120i32 || ph < 80i32) {
		gfx::canvas_reset(c);
		return;
	};

	// Uptime and frame rate stat tiles.
	let ub: [24]u8 = [0...];
	let un = 0z;
	const up = dev::ticks_ms() / 1000;
	text::dec_pad(ub[..], &un, up / 3600, 2);
	text::putc(ub[..], &un, ':');
	text::dec_pad(ub[..], &un, (up / 60) % 60, 2);
	text::putc(ub[..], &un, ':');
	text::dec_pad(ub[..], &un, up % 60, 2);
	let fb: [16]u8 = [0...];
	let fn_ = 0z;
	text::dec(fb[..], &fn_, fps: u64);
	const gap: i32 = 10i32;
	const tw = (pw - gap) / 2i32;
	const th: i32 = 48i32;
	draw_stat_tile(c, px, py, tw, th, "UPTIME", as_str(ub[..un]), col_amber_hi(), "");
	draw_stat_tile(c, px + tw + gap, py, pw - tw - gap, th, "FRAMES / SEC", as_str(fb[..fn_]), col_amber(), "COMPOSITOR");

	// Heap and RAM meters.
	const heap_used = rt::heap_arena_used(): u64 / 1024;
	const heap_total = rt::heap_arena_size(): u64 / 1024;
	const ram_total = mem::usable_mib();
	const ram_used = ram_total - mem::free_mib();
	let my = py + th + 12i32;
	draw_meter(c, px, my, pw, "KERNEL HEAP (ARENA)", heap_used, heap_total, "KiB");
	my += 30i32;
	draw_meter(c, px, my, pw, "PHYSICAL RAM USED", ram_used, ram_total, "MiB");
	my += 24i32;
	gfx::fill_rect(c, px, my, pw, 1i32, col_line());
	my += 8i32;

	// Display and paging spec columns.
	const sy = my;
	const colw = (pw - 16i32) / 2i32;
	const sx2 = px + colw + 16i32;
	gfx::draw_text_tracked(c, px, sy, 1i32, col_text_faint(), "DISPLAY", 1i32);
	gfx::draw_text_tracked(c, sx2, sy, 1i32, col_text_faint(), "PAGING", 1i32);
	let b: [96]u8 = [0...];
	let n = 0z;
	text::dec(b[..], &n, W: u64);
	text::putc(b[..], &n, 'x');
	text::dec(b[..], &n, H: u64);
	text::put(b[..], &n, " ");
	text::put(b[..], &n, if (gfx::format() == 1) "BGRX" else "RGBX");
	gfx::draw_text(c, px, sy + 11i32, 1i32, col_text(), as_str(b[..n]));
	n = 0z;
	text::put(b[..], &n, "STRIDE ");
	text::dec(b[..], &n, gfx::stride(): u64);
	text::put(b[..], &n, " / 32-BIT");
	gfx::draw_text(c, px, sy + 22i32, 1i32, col_text_faint(), as_str(b[..n]));
	n = 0z;
	text::put(b[..], &n, "4-LEVEL  ");
	text::put(b[..], &n, if (mem::has_nx()) "NX ON" else "NX OFF");
	gfx::draw_text(c, sx2, sy + 11i32, 1i32, col_text(), as_str(b[..n]));
	n = 0z;
	text::put(b[..], &n, "PAT ");
	text::put(b[..], &n, if (mem::has_pat()) "WC" else "OFF");
	text::put(b[..], &n, "  CR3 ");
	text::hex(b[..], &n, x86::rdcr3(), 8);
	gfx::draw_text(c, sx2, sy + 22i32, 1i32, col_text_faint(), as_str(b[..n]));
	my = sy + 34i32;
	gfx::fill_rect(c, px, my, pw, 1i32, col_line());
	my += 8i32;

	// Capability counters and shell command count.
	gfx::draw_text_tracked(c, px, my, 1i32, col_text_faint(), "CAPABILITIES", 1i32);
	let cb: [96]u8 = [0...];
	let cn = 0z;
	text::dec(cb[..], &cn, caps::module_count(): u64);
	text::put(cb[..], &cn, " MODULES / ");
	text::dec(cb[..], &cn, caps::call_total());
	text::put(cb[..], &cn, " CALLS / ");
	text::dec(cb[..], &cn, caps::deny_total());
	text::put(cb[..], &cn, " DENIED");
	gfx::draw_text(c, px, my + 11i32, 1i32, col_text(), as_str(cb[..cn]));
	let shb: [32]u8 = [0...];
	let shn = 0z;
	text::dec(shb[..], &shn, shell::commands_run());
	text::put(shb[..], &shn, " CMDS");
	const cw2 = gfx::text_width(as_str(shb[..shn]), 1i32);
	gfx::draw_text(c, px + pw - cw2, my + 11i32, 1i32, col_amber_soft(), as_str(shb[..shn]));
	my += 26i32;
	gfx::fill_rect(c, px, my, pw, 1i32, col_line());
	my += 8i32;

	// Frame-rate history graph, newest sample on the right.
	gfx::draw_text_tracked(c, px, my, 1i32, col_text_faint(), "FRAME RATE / LAST 32 SAMPLES", 1i32);
	const gy = my + 12i32;
	const base_y = py + ph;
	if (base_y - gy >= 8i32) {
		gfx::fill_rect(c, px, base_y, pw, 1i32, col_line_mid());
		gfx::fill_rect(c, px, gy + (base_y - gy) / 2i32, pw, 1i32, col_line());
		const slot = pw / 32i32;
		let bar_w = slot - 3i32;
		if (bar_w > 12i32) bar_w = 12i32;
		if (bar_w < 2i32) bar_w = 2i32;
		const gh = base_y - gy - 2i32;
		for (let i = 0i32; i < 32i32; i += 1) {
			const hist_i = (fps_hist_pos + (i: size)) % 32;
			const v = fps_hist[hist_i];
			if (v == 0) continue;
			let bar = (v: i32) * gh / 16i32;
			if (bar > gh) bar = gh;
			if (bar < 2i32) bar = 2i32;
			const bx = px + i * slot + (slot - bar_w) / 2i32;
			const latest = i == 31i32;
			gfx::fill_round_rect(c, bx, base_y - bar - 1i32, bar_w, bar, 2i32,
				if (latest) col_amber_hi() else col_amber());
		};
	};
	gfx::canvas_reset(c);
};

// ---- files window --------------------------------------------------------

fn flush_wrap_line(c: *gfx::canvas, x: i32, y: i32, max_lines: i32, scale: i32, color: u32, lbuf: []u8, llen: *size, line: *i32) void = {
	const line_h = scale * 9i32 + 2i32;
	if (*line < max_lines) {
		gfx::draw_text(c, x, y + *line * line_h, scale, color, as_str(lbuf[..(*llen)]));
	};
	*line = *line + 1i32;
	*llen = 0z;
};

fn draw_wrapped(c: *gfx::canvas, x: i32, y: i32, max_cols: i32, max_lines: i32, scale: i32, color: u32, s: str) void = {
	const bytes = *(&s: *[]u8);
	let lbuf: [64]u8 = [0...];
	let n = 0z;
	let line = 0i32;
	for (let i = 0z; i < len(bytes); i += 1) {
		const ch = bytes[i];
		if (ch == '\r') continue;
		if (ch == '\n') {
			flush_wrap_line(c, x, y, max_lines, scale, color, lbuf[..], &n, &line);
			if (line >= max_lines) return;
			continue;
		};
		lbuf[n] = ch;
		n += 1;
		if ((n: i32) >= max_cols) {
			// Prefer breaking at the last space for readable prose.
			let cut = n;
			for (let k = n; k > 0z; k -= 1) {
				if (lbuf[k - 1] == ' ') {
					cut = k - 1;
					break;
				};
			};
			if (cut == 0z) cut = n;
			const tail_n = n - cut;
			let tail: [64]u8 = [0...];
			for (let k = 0z; k < tail_n; k += 1) tail[k] = lbuf[cut + k];
			let cutn = cut;
			flush_wrap_line(c, x, y, max_lines, scale, color, lbuf[..], &cutn, &line);
			if (line >= max_lines) return;
			n = 0z;
			for (let k = 0z; k < tail_n; k += 1) {
				const tc = tail[k];
				if (n == 0z && tc == ' ') continue;
				lbuf[n] = tc;
				n += 1;
			};
		};
	};
	if (n > 0 && line < max_lines) {
		gfx::draw_text(c, x, y + line * (scale * 9i32 + 2i32), scale, color, as_str(lbuf[..n]));
	};
};

fn draw_files(c: *gfx::canvas, x: i32, y: i32, w: i32, h: i32) void = {
	gfx::set_clip(c, x, y, w, h);
	const count = fs::count();
	const list_x = x + 12i32;
	const list_w = FILE_LIST_W;
	gfx::draw_text_tracked(c, list_x, y + 10i32, 1i32, col_text_faint(), "RAMFS", 1i32);
	let cb: [8]u8 = [0...];
	let cn = 0z;
	text::dec(cb[..], &cn, count: u64);
	const cnw = gfx::text_width(as_str(cb[..cn]), 1i32);
	gfx::draw_text(c, list_x + list_w - cnw, y + 10i32, 1i32, col_text_faint(), as_str(cb[..cn]));
	gfx::fill_rect(c, list_x + list_w + 8i32, y + 8i32, 1i32, h - 16i32, col_line());

	for (let i = 0z; i < count; i += 1) {
		const f = fs::get(i);
		const ry = y + FILE_ROW_Y0 + (i: i32) * FILE_ROW_STEP;
		if (ry + FILE_ROW_H > y + h - 6i32) break;
		const selected = i == files_selected;
		if (selected) {
			gfx::fill_round_rect(c, list_x, ry, list_w, FILE_ROW_H, 6i32, col_select());
			gfx::fill_round_rect(c, list_x, ry + 4i32, 2i32, FILE_ROW_H - 8i32, 1i32, col_amber());
		};
		gfx::fill_circle(c, list_x + 11i32, ry + 11i32, 3i32,
			if (selected) col_amber() else col_text_faint());
		gfx::draw_text(c, list_x + 20i32, ry + 3i32, 2i32,
			if (selected) col_amber_hi() else col_text(), f.name);
	};
	if (count == 0) {
		gfx::draw_text(c, list_x, y + 34i32, 1i32, col_text_dim(), "(no files)");
		gfx::canvas_reset(c);
		return;
	};

	const px = list_x + list_w + 20i32;
	const pw = w - (list_w + 44i32);
	if (pw < 40i32) {
		gfx::canvas_reset(c);
		return;
	};
	let sel = files_selected;
	if (sel >= count) sel = count - 1;
	const f = fs::get(sel);
	gfx::draw_text_tracked(c, px, y + 8i32, 2i32, col_amber_hi(), f.name, 1i32);
	let sb: [64]u8 = [0...];
	let sn = 0z;
	text::dec(sb[..], &sn, fs::size_of(f): u64);
	text::put(sb[..], &sn, " bytes / ");
	text::put(sb[..], &sn, f.kind);
	text::put(sb[..], &sn, " / read-only");
	gfx::draw_text(c, px, y + 28i32, 1i32, col_text_faint(), as_str(sb[..sn]));
	gfx::fill_rect(c, px, y + 40i32, pw, 1i32, col_line());

	const max_cols = pw / 8i32;
	const max_lines = (h - 48i32) / 11i32;
	if (max_cols > 1i32 && max_lines > 1i32) {
		draw_wrapped(c, px, y + 48i32, min_i(max_cols, 60i32), max_lines, 1i32, col_text_soft(), f.content);
	};
	gfx::canvas_reset(c);
};

fn files_row_at(w: *window, mx: i32, my: i32) size = {
	const count = fs::count();
	const cx = content_x(w);
	const cy = content_y(w);
	const cw = content_w(w);
	const ch = content_h(w);
	if (mx < cx + 8i32 || mx >= cx + 12i32 + FILE_LIST_W + 4i32) return count;
	const _ = cw;
	for (let i = 0z; i < count; i += 1) {
		const top = cy + FILE_ROW_Y0 + (i: i32) * FILE_ROW_STEP;
		if (top + FILE_ROW_H > cy + ch - 6i32) break;
		if (my >= top && my < top + FILE_ROW_H) return i;
	};
	return count;
};

// ---- window chrome -------------------------------------------------------

fn content_x(w: *window) i32 = w.x + 13i32;
fn content_y(w: *window) i32 = w.y + TITLE_H + 11i32;
fn content_w(w: *window) i32 = w.w - 26i32;
fn content_h(w: *window) i32 = w.h - TITLE_H - 22i32;

fn window_title(idx: size) str = {
	if (idx == 0) return "TERMINAL / VELA";
	if (idx == 1) return "SYSTEM MONITOR";
	return "FILES / RAMFS";
};

fn figure_label(idx: size) str = {
	if (idx == 0) return "FIG. 01 / SHELL";
	if (idx == 1) return "FIG. 02 / SYSTEM";
	return "FIG. 03 / RAMFS";
};

fn win_control_at(w: *window, mx: i32, my: i32) i32 = {
	for (let ctrl = 0i32; ctrl < 3; ctrl += 1) {
		const cx = w.x + 22i32 + ctrl * 18i32;
		const cy = w.y + 18i32;
		const dx = mx - cx;
		const dy = my - cy;
		if (dx * dx + dy * dy <= 81i32) return ctrl;
	};
	return -1i32;
};

fn draw_ctrl_glyph(c: *gfx::canvas, ctrl: i32, cx: i32, cy: i32) void = {
	const ink = gfx::rgb(0x1A0A05);
	if (ctrl == 0) {
		gfx::draw_text(c, cx - 4i32, cy - 4i32, 1i32, ink, "x");
	} else if (ctrl == 1) {
		gfx::fill_rect(c, cx - 3i32, cy - 1i32, 6i32, 2i32, ink);
	} else {
		gfx::fill_rect(c, cx - 3i32, cy - 3i32, 6i32, 1i32, ink);
		gfx::fill_rect(c, cx - 3i32, cy + 2i32, 6i32, 1i32, ink);
		gfx::fill_rect(c, cx - 3i32, cy - 3i32, 1i32, 6i32, ink);
		gfx::fill_rect(c, cx + 2i32, cy - 3i32, 1i32, 6i32, ink);
	};
};

fn draw_window(c: *gfx::canvas, idx: size, focused: bool, now_ms: u64) void = {
	const _ = now_ms;
	const w = &wins[idx];
	if (!w.open) return;
	const x = w.x, y = w.y, ww = w.w, hh = w.h;
	if (x >= W || y >= H || x + ww <= 0i32 || y + hh <= 0i32) return;

	// Cheap layered shadow strips below and right of the frame.
	gfx::fill_round_rect_alpha(c, x + 4i32, y + hh, ww - 8i32, 10i32, 5i32, 0x000000, 60);
	gfx::fill_round_rect_alpha(c, x + 8i32, y + hh, ww - 16i32, 8i32, 4i32, 0x000000, 110);
	gfx::fill_rect_alpha(c, x + ww, y + 12i32, 7i32, hh - 20i32, 0x000000, 48);
	gfx::fill_rect_alpha(c, x + ww + 4i32, y + 22i32, 6i32, hh - 36i32, 0x000000, 38);
	if (focused) {
		gfx::fill_rect_alpha(c, x + 24i32, y - 2i32, ww - 48i32, 2i32, 0xFFB347, 32);
	};

	const border = if (focused) col_line_hot() else col_line();
	const body = col_panel();
	gfx::fill_round_rect(c, x, y, ww, hh, 14i32, border);
	gfx::fill_round_rect(c, x + 1i32, y + 1i32, ww - 2i32, hh - 2i32, 13i32, body);

	// Title bar.
	const title_col = if (focused) col_title() else col_panel();
	gfx::fill_round_rect(c, x + 1i32, y + 1i32, ww - 2i32, TITLE_H, 12i32, title_col);
	gfx::fill_rect(c, x + 1i32, y + 13i32, ww - 2i32, TITLE_H - 12i32, title_col);
	gfx::fill_rect(c, x + 1i32, y + TITLE_H, ww - 2i32, 1i32, if (focused) col_line_mid() else col_line());
	if (focused) {
		gfx::fill_rect(c, x + 24i32, y, ww - 48i32, 2i32, col_amber_dim());
		if (ww > 280i32) {
			gfx::fill_rect(c, x + ww / 2i32 - 80i32, y, 160i32, 2i32, col_amber());
		};
	};

	// Traffic dots: close (red), minimise (amber), maximise (gold).
	const ctrl_hover = hover_key >= 200i32 && hover_key < 300i32 && ((hover_key - 200i32) / 4i32) == idx: i32;
	const which = if (ctrl_hover) (hover_key - 200i32) % 4i32 else -1i32;
	const dot_y = y + 18i32;
	for (let ctrl = 0i32; ctrl < 3i32; ctrl += 1) {
		const cx = x + 22i32 + ctrl * 18i32;
		let base = col_amber();
		let hot = col_amber_hi();
		if (ctrl == 0) {
			base = col_red();
			hot = col_red_hi();
		} else if (ctrl == 2) {
			base = col_gold();
			hot = gfx::rgb(0xFFF0A8);
		};
		if (ctrl_hover && which == ctrl) {
			gfx::fill_circle(c, cx, dot_y, 7i32, hot);
		};
		gfx::fill_circle(c, cx, dot_y, 6i32, base);
		if (ctrl_hover) draw_ctrl_glyph(c, ctrl, cx, dot_y);
	};

	// Title and figure index.
	gfx::draw_text_tracked(c, x + 78i32, y + 10i32, 2i32,
		if (focused) col_amber_hi() else col_text_dim(), window_title(idx), 1i32);
	if (ww >= 520i32) {
		const fig = figure_label(idx);
		const fw = gfx::text_width_tracked(fig, 1i32, 1i32);
		gfx::draw_text_tracked(c, x + ww - 16i32 - fw, y + 14i32, 1i32, col_text_faint(), fig, 1i32);
	};

	// Inner content frame.
	const cx = content_x(w);
	const cy = content_y(w);
	const cw = content_w(w);
	const ch = content_h(w);
	if (cw <= 4i32 || ch <= 4i32) return;
	gfx::fill_round_rect(c, cx - 1i32, cy - 1i32, cw + 2i32, ch + 2i32, 9i32, col_line());
	gfx::fill_round_rect(c, cx, cy, cw, ch, 8i32, col_inside());
	if (idx == 0) {
		shell::draw(c, cx, cy, cw, ch, now_ms, focused);
	} else if (idx == 1) {
		draw_monitor(c, cx, cy, cw, ch);
	} else {
		draw_files(c, cx, cy, cw, ch);
	};

	// Resize grip in the bottom-right corner.
	if (!w.maximized) {
		const grip_hot = hover_key == 300i32 + idx: i32;
		const grip_col = if (grip_hot) col_amber() else col_line_mid();
		for (let i = 0i32; i < 3i32; i += 1) {
			for (let j = 0i32; j <= i; j += 1) {
				gfx::fill_rect(c, x + ww - 6i32 - j * 4i32, y + hh - 6i32 - (i - j) * 4i32, 2i32, 2i32, grip_col);
			};
		};
	};
};

// ---- cursor --------------------------------------------------------------

fn cursor_draw(c: *gfx::canvas) void = {
	gfx::canvas_reset(c);
	if (mouse_x < 0i32 || mouse_y < 0i32 || mouse_x >= c.w || mouse_y >= c.h) {
		cursor_saved = false;
		return;
	};
	for (let yy = 0i32; yy < CUR_H; yy += 1) {
		for (let xx = 0i32; xx < CUR_W; xx += 1) {
			const px = mouse_x + xx;
			const py = mouse_y + yy;
			if (px < 0i32 || py < 0i32 || px >= c.w || py >= c.h) continue;
			cursor_bg[(yy: size) * (CUR_W: size) + (xx: size)] = c.px[(py: size) * (c.w: size) + (px: size)];
		};
	};
	const shadow = gfx::rgb(0x0A0603);
	const white = gfx::rgb(0xFFF4E4);
	for (let row = 0i32; row < 18i32; row += 1) {
		const bits = cursor_bitmap[row: size];
		for (let col = 0i32; col < 12i32; col += 1) {
			if (bits & (1: u16 << col: u16) == 0) continue;
			put_px(c, mouse_x + col + 1i32, mouse_y + row + 1i32, shadow);
		};
	};
	for (let row = 0i32; row < 18i32; row += 1) {
		const bits = cursor_bitmap[row: size];
		for (let col = 0i32; col < 12i32; col += 1) {
			if (bits & (1: u16 << col: u16) == 0) continue;
			put_px(c, mouse_x + col, mouse_y + row, white);
		};
	};
	cursor_old_x = mouse_x;
	cursor_old_y = mouse_y;
	cursor_saved = true;
};

fn cursor_erase(c: *gfx::canvas) void = {
	if (!cursor_saved) return;
	for (let yy = 0i32; yy < CUR_H; yy += 1) {
		for (let xx = 0i32; xx < CUR_W; xx += 1) {
			const px = cursor_old_x + xx;
			const py = cursor_old_y + yy;
			if (px < 0i32 || py < 0i32 || px >= c.w || py >= c.h) continue;
			c.px[(py: size) * (c.w: size) + (px: size)] = cursor_bg[(yy: size) * (CUR_W: size) + (xx: size)];
		};
	};
	cursor_saved = false;
};

fn move_cursor(nx: i32, ny: i32) void = {
	const c = gfx::screen_canvas();
	const ox = cursor_old_x;
	const oy = cursor_old_y;
	cursor_erase(c);
	gfx::present_rect(c, ox - 2i32, oy - 2i32, CUR_W + 4i32, CUR_H + 4i32);
	mouse_x = nx;
	mouse_y = ny;
	cursor_draw(c);
	gfx::present_rect(c, nx - 2i32, ny - 2i32, CUR_W + 4i32, CUR_H + 4i32);
};

// ---- interaction ---------------------------------------------------------

fn compute_hover(mx: i32, my: i32) i32 = {
	const di = dock_item_at(mx, my);
	if (di >= 0) return 100i32 + di;
	for (let kk = 0z; kk < 3; kk += 1) {
		const idx = z[2 - kk];
		const w = &wins[idx];
		if (!w.open) continue;
		// Only the front-most window under the pointer can own hover state.
		if (mx < w.x || mx >= w.x + w.w || my < w.y || my >= w.y + w.h) continue;
		const ctrl = win_control_at(w, mx, my);
		if (ctrl >= 0) return 200i32 + (idx: i32) * 4i32 + ctrl;
		if (!w.maximized && mx >= w.x + w.w - 22i32 && my >= w.y + w.h - 22i32) {
			return 300i32 + idx: i32;
		};
		return -1i32;
	};
	return -1i32;
};

fn render_full() void = {
	hover_key = compute_hover(mouse_x, mouse_y);
	const c = gfx::screen_canvas();
	gfx::canvas_reset(c);
	rt::memcpy(&c.px[0]: *opaque, &wallpaper[0]: *opaque, (W * H): size * 4);
	const now = dev::ticks_ms();
	draw_topbar(c, now);
	for (let k = 0z; k < 3; k += 1) {
		const idx = z[k];
		draw_window(c, idx, focus == idx: i32, now);
	};
	draw_dock(c, now);
	cursor_saved = false;
	cursor_draw(c);
	gfx::present_all(c);
};

fn focus_window(idx: size) void = {
	let at = 0z;
	for (let i = 0z; i < 3; i += 1) {
		if (z[i] == idx) at = i;
	};
	for (let i = at; i < 2; i += 1) z[i] = z[i + 1];
	z[2] = idx;
	focus = idx: i32;
};

fn pick_focus() void = {
	focus = -1i32;
	for (let k = 0z; k < 3; k += 1) {
		const idx = z[2 - k];
		if (wins[idx].open) {
			focus = idx: i32;
			break;
		};
	};
};

fn toggle_maximize(idx: size) void = {
	const w = &wins[idx];
	if (!w.maximized) {
		w.rx = w.x;
		w.ry = w.y;
		w.rw = w.w;
		w.rh = w.h;
		w.x = 12i32;
		w.y = TOP_H + 10i32;
		w.w = W - 24i32;
		w.h = dock_y() - 12i32 - w.y;
		if (w.h < MIN_H) w.h = MIN_H;
		w.maximized = true;
	} else {
		w.x = w.rx;
		w.y = w.ry;
		w.w = w.rw;
		w.h = w.rh;
		w.maximized = false;
	};
};

fn on_mouse_down(mx: i32, my: i32) bool = {
	// Dock first: it floats above the desktop.
	const di = dock_item_at(mx, my);
	if (di >= 0) {
		if (di == 3) {
			klog::line("ui: reboot requested from dock");
			if (acpi::reset()) {
				for (true) x86::hlt();
			};
			x86::reboot();
		};
		const idx = di: size;
		if (!wins[idx].open) {
			wins[idx].open = true;
			wins[idx].minimized = false;
		};
		focus_window(idx);
		return true;
	};

	// Windows, front to back.
	for (let kk = 0z; kk < 3; kk += 1) {
		const idx = z[2 - kk];
		const w = &wins[idx];
		if (!w.open) continue;
		if (mx < w.x || mx >= w.x + w.w || my < w.y || my >= w.y + w.h) continue;
		if (my < w.y + TITLE_H) {
			const ctrl = win_control_at(w, mx, my);
			const now = dev::ticks_ms();
			if (ctrl == 0) {
				w.open = false;
				w.minimized = false;
				drag_win = -1i32;
				resize_win = -1i32;
				last_title_ms = 0;
				if (focus == idx: i32) pick_focus();
				return true;
			} else if (ctrl == 1) {
				w.open = false;
				w.minimized = true;
				drag_win = -1i32;
				resize_win = -1i32;
				last_title_ms = 0;
				if (focus == idx: i32) pick_focus();
				return true;
			} else if (ctrl == 2) {
				focus_window(idx);
				toggle_maximize(idx);
				drag_win = -1i32;
				last_title_ms = 0;
				return true;
			};
			focus_window(idx);
			if (last_title_idx == idx: i32 && now - last_title_ms <= 450) {
				toggle_maximize(idx);
				drag_win = -1i32;
				last_title_ms = 0;
				last_title_idx = -1i32;
				return true;
			};
			last_title_ms = now;
			last_title_idx = idx: i32;
			if (w.maximized) {
				// Maximised frames are not draggable; a second click restores them.
				drag_win = -1i32;
				return true;
			};
			drag_win = idx: i32;
			drag_dx = mx - w.x;
			drag_dy = my - w.y;
			return true;
		};
		focus_window(idx);
		// Resize grip at the bottom-right corner of the focused window.
		if (!w.maximized && mx >= w.x + w.w - 22i32 && my >= w.y + w.h - 22i32) {
			resize_win = idx: i32;
			resize_mx = mx;
			resize_my = my;
			resize_w0 = w.w;
			resize_h0 = w.h;
			return true;
		};
		if (idx == 2) {
			const hit = files_row_at(w, mx, my);
			if (hit < fs::count()) files_selected = hit;
		};
		return true;
	};
	return false;
};

export fn run() never = {
	frames_second = 0;
	fps_hist_pos = 0;
	fps_hist_n = 0;
	render_full();
	frames_second = 1;
	let last_tick = dev::ticks_ms();
	let fps_mark = last_tick;
	for (true) {
		let need_render = false;
		let ev: dev::event = dev::event { kind = 0, a = 0, b = 0, c = 0 };
		for (dev::poll_event(&ev)) {
			if (ev.kind == dev::EV_KEY) {
				if (focus == 0i32 && wins[0].open) {
					if (shell::handle_key(ev.a, ev.b)) need_render = true;
				};
			} else if (ev.kind == dev::EV_MOUSE_MOVE) {
				let nx = mouse_x + ev.a;
				let ny = mouse_y + ev.b;
				nx = clamp_i(nx, 0i32, W - 1i32);
				ny = clamp_i(ny, 0i32, H - 1i32);
				if (drag_win >= 0i32) {
					const wi = drag_win: size;
					const min_x = -(wins[wi].w - 140i32);
					const max_x = W - 140i32;
					wins[wi].x = clamp_i(nx - drag_dx, min_x, max_x);
					wins[wi].y = clamp_i(ny - drag_dy, TOP_H, H - 60i32);
					mouse_x = nx;
					mouse_y = ny;
					need_render = true;
				} else if (resize_win >= 0i32) {
					const wi = resize_win: size;
					let nw = resize_w0 + (nx - resize_mx);
					let nh = resize_h0 + (ny - resize_my);
					if (nw < MIN_W) nw = MIN_W;
					if (nh < MIN_H) nh = MIN_H;
					const max_w = W - wins[wi].x;
					const max_h = H - wins[wi].y;
					if (nw > max_w) nw = max_w;
					if (nh > max_h) nh = max_h;
					wins[wi].w = nw;
					wins[wi].h = nh;
					wins[wi].maximized = false;
					mouse_x = nx;
					mouse_y = ny;
					need_render = true;
				} else if (nx != mouse_x || ny != mouse_y) {
					move_cursor(nx, ny);
					if (compute_hover(nx, ny) != hover_key) need_render = true;
				};
			} else if (ev.kind == dev::EV_MOUSE_BUTTON) {
				if (ev.a == 1) {
					if (ev.b == 1) {
						if (on_mouse_down(mouse_x, mouse_y)) need_render = true;
					} else {
						drag_win = -1i32;
						resize_win = -1i32;
					};
				};
			};
		};

		const now = dev::ticks_ms();
		if (need_render || now - last_tick >= 250) {
			last_tick = now;
			render_full();
			frames_second += 1;
		};
		if (now - fps_mark >= 1000) {
			fps = frames_second;
			frames_second = 0;
			fps_mark = now;
			fps_hist[fps_hist_pos] = fps;
			fps_hist_pos = (fps_hist_pos + 1) % 32;
			if (fps_hist_n < 32) fps_hist_n += 1;
		};
		x86::hlt();
	};
};
