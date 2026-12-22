// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Software framebuffer canvas, primitives and clipped presentation.
// Backbuffer pixels are stored in the hardware's native 32-bit layout, so
// presentation is a straight memcpy of damage rectangles into the GOP buffer.
use boot;
use caps;
use klog;
use mem;
use rt;
use text;

export type canvas = struct {
	px: []u32,
	w: i32,
	h: i32,
	clip_x0: i32,
	clip_y0: i32,
	clip_x1: i32,
	clip_y1: i32,
};

let screen: canvas = canvas {
	px = [], w = 0i32, h = 0i32,
	clip_x0 = 0i32, clip_y0 = 0i32, clip_x1 = 0i32, clip_y1 = 0i32,
};
let back: []u32 = [];
let fb_addr: uintptr = 0;
let fb_stride: u32 = 0;
let fb_format: u32 = 0;
let fb_w: i32 = 0i32;
let fb_h: i32 = 0i32;
let frames: u64 = 0;
let bytes_presented: u64 = 0;

export fn init(info: *boot::bootinfo, h: caps::handle) bool = {
	if (!caps::check(h, caps::CAP_GFX)) return false;
	if (info.fb_format > 1) return false;
	fb_w = info.fb_width: i32;
	fb_h = info.fb_height: i32;
	fb_stride = info.fb_stride;
	fb_format = info.fb_format;
	if (fb_w <= 0i32 || fb_h <= 0i32 || fb_w > 8192i32 || fb_h > 8192i32 ||
		fb_stride < info.fb_width || fb_stride > 16384) {
		return false;
	};
	if (info.fb_size == 0 || info.fb_base >= mem::phys_limit() ||
		info.fb_size > mem::phys_limit() - info.fb_base) {
		return false;
	};
	const v = mem::phys_to_virt(info.fb_base);
	if (v == 0) return false;
	fb_addr = v: uintptr;
	const n = fb_w * fb_h;
	back = alloc([0u32...], n: size)!;
	screen = canvas {
		px = back,
		w = fb_w,
		h = fb_h,
		clip_x0 = 0i32,
		clip_y0 = 0i32,
		clip_x1 = fb_w,
		clip_y1 = fb_h,
	};
	let lb: [128]u8 = [0...];
	let ln = 0z;
	text::put(lb[..], &ln, "gfx: display ");
	text::dec(lb[..], &ln, fb_w: u64);
	text::putc(lb[..], &ln, 'x');
	text::dec(lb[..], &ln, fb_h: u64);
	text::put(lb[..], &ln, " stride=");
	text::dec(lb[..], &ln, fb_stride: u64);
	text::put(lb[..], &ln, " format=");
	text::dec(lb[..], &ln, fb_format: u64);
	text::put(lb[..], &ln, if (fb_format == 1) " BGRX" else " RGBX");
	const ls = lb[..ln];
	klog::line(*(&ls: *str));
	ln = 0;
	text::put(lb[..], &ln, "gfx: backbuffer ");
	text::dec(lb[..], &ln, n: u64 * 4);
	text::put(lb[..], &ln, " bytes in kernel heap");
	const ls2 = lb[..ln];
	klog::line(*(&ls2: *str));
	return true;
};

export fn ready() bool = len(back) > 0;

export fn width() i32 = screen.w;
export fn fb_virt() uintptr = fb_addr;
export fn height() i32 = screen.h;
export fn present_frames() u64 = frames;
export fn presented_bytes() u64 = bytes_presented;
export fn format() u32 = fb_format;
export fn stride() u32 = fb_stride;

export fn rgb(hex: u32) u32 = {
	const r = (hex >> 16) & 0xff;
	const g = (hex >> 8) & 0xff;
	const b = hex & 0xff;
	if (fb_format == 1) {
		return (r << 16) | (g << 8) | b;
	};
	return (b << 16) | (g << 8) | r;
};

export fn pack(r: u32, g: u32, b: u32) u32 = {
	if (fb_format == 1) return (r << 16) | (g << 8) | b;
	return (b << 16) | (g << 8) | r;
};

export fn canvas_reset(c: *canvas) void = {
	c.clip_x0 = 0i32;
	c.clip_y0 = 0i32;
	c.clip_x1 = c.w;
	c.clip_y1 = c.h;
};

export fn set_clip(c: *canvas, x: i32, y: i32, w: i32, h: i32) void = {
	const x0: i32 = if (x < 0i32) 0i32 else x;
	const y0: i32 = if (y < 0i32) 0i32 else y;
	const x1: i32 = if (x + w > c.w) c.w else x + w;
	const y1: i32 = if (y + h > c.h) c.h else y + h;
	if (x1 <= 0i32 || y1 <= 0i32 || x0 >= c.w || y0 >= c.h || x1 <= x0 || y1 <= y0) {
		c.clip_x0 = 0i32;
		c.clip_y0 = 0i32;
		c.clip_x1 = 0i32;
		c.clip_y1 = 0i32;
		return;
	};
	c.clip_x0 = x0;
	c.clip_y0 = y0;
	c.clip_x1 = x1;
	c.clip_y1 = y1;
};

export fn clear(c: *canvas, color: u32) void = {
	canvas_reset(c);
	fill_rect(c, 0i32, 0i32, c.w, c.h, color);
};

export fn fill_rect(c: *canvas, x: i32, y: i32, w: i32, h: i32, color: u32) void = {
	if (w <= 0i32 || h <= 0i32) return;
	const y0: i32 = if (y < c.clip_y0) c.clip_y0 else y;
	const y1: i32 = if (y + h > c.clip_y1) c.clip_y1 else y + h;
	const x0: i32 = if (x < c.clip_x0) c.clip_x0 else x;
	const x1: i32 = if (x + w > c.clip_x1) c.clip_x1 else x + w;
	if (x1 <= x0 || y1 <= y0) return;
	for (let yy = y0; yy < y1; yy += 1) {
		const base = (yy: size) * (c.w: size);
		for (let xx = x0; xx < x1; xx += 1) {
			c.px[base + xx: size] = color;
		};
	};
};

export fn fill_rect_alpha(c: *canvas, x: i32, y: i32, w: i32, h: i32, hex: u32, alpha: u32) void = {
	if (w <= 0i32 || h <= 0i32) return;
	const y0: i32 = if (y < c.clip_y0) c.clip_y0 else y;
	const y1: i32 = if (y + h > c.clip_y1) c.clip_y1 else y + h;
	const x0: i32 = if (x < c.clip_x0) c.clip_x0 else x;
	const x1: i32 = if (x + w > c.clip_x1) c.clip_x1 else x + w;
	if (x1 <= x0 || y1 <= y0) return;
	const sr = (hex >> 16) & 0xff;
	const sg = (hex >> 8) & 0xff;
	const sb = hex & 0xff;
	const inv = 255 - alpha;
	for (let yy = y0; yy < y1; yy += 1) {
		const base = (yy: size) * (c.w: size);
		for (let xx = x0; xx < x1; xx += 1) {
			const old = c.px[base + xx: size];
			let r = 0u32, g = 0u32, b = 0u32;
			if (fb_format == 1) {
				r = (old >> 16) & 0xff;
				g = (old >> 8) & 0xff;
				b = old & 0xff;
			} else {
				b = (old >> 16) & 0xff;
				g = (old >> 8) & 0xff;
				r = old & 0xff;
			};
			r = (sr * alpha + r * inv) / 255;
			g = (sg * alpha + g * inv) / 255;
			b = (sb * alpha + b * inv) / 255;
			c.px[base + xx: size] = pack(r, g, b);
		};
	};
};

fn isqrt(n: u64) u64 = {
	if (n == 0) return 0;
	let x = n;
	let y = (x + 1) / 2;
	for (y < x) {
		x = y;
		y = (x + n / x) / 2;
	};
	return x;
};

fn corner_inset(yy: i32, r: i32) i32 = {
	if (yy >= r) return 0i32;
	const rr: u64 = r: u64;
	const two_r = 2 * rr;
	const d: i64 = (2 * (yy: i64) + 1) - (two_r: i64);
	const d2: u64 = (d * d): u64;
	const rem = 4 * rr * rr - d2;
	const inset = (two_r - isqrt(rem)) / 2;
	return inset: i32;
};

export fn fill_round_rect(c: *canvas, x: i32, y: i32, w: i32, h: i32, r: i32, color: u32) void = {
	if (w <= 0i32 || h <= 0i32) return;
	let rad = r;
	if (rad > w / 2) rad = w / 2;
	if (rad > h / 2) rad = h / 2;
	if (rad <= 0i32) {
		fill_rect(c, x, y, w, h, color);
		return;
	};
	for (let yy = 0i32; yy < h; yy += 1) {
		let inset = 0i32;
		if (yy < rad) {
			inset = corner_inset(yy, rad);
		} else if (yy >= h - rad) {
			inset = corner_inset(h - 1i32 - yy, rad);
		};
		fill_rect(c, x + inset, y + yy, w - 2 * inset, 1i32, color);
	};
};

export fn fill_round_rect_alpha(c: *canvas, x: i32, y: i32, w: i32, h: i32, r: i32, hex: u32, alpha: u32) void = {
	if (w <= 0i32 || h <= 0i32) return;
	let rad = r;
	if (rad > w / 2) rad = w / 2;
	if (rad > h / 2) rad = h / 2;
	if (rad <= 0i32) {
		fill_rect_alpha(c, x, y, w, h, hex, alpha);
		return;
	};
	for (let yy = 0i32; yy < h; yy += 1) {
		let inset = 0i32;
		if (yy < rad) {
			inset = corner_inset(yy, rad);
		} else if (yy >= h - rad) {
			inset = corner_inset(h - 1i32 - yy, rad);
		};
		fill_rect_alpha(c, x + inset, y + yy, w - 2 * inset, 1i32, hex, alpha);
	};
};

export fn fill_circle(c: *canvas, cx: i32, cy: i32, radius: i32, color: u32) void = {
	if (radius <= 0i32) return;
	const rr: u64 = radius: u64;
	const r2 = rr * rr;
	for (let dy = -radius; dy <= radius; dy += 1) {
		const d = (dy: i64) * (dy: i64);
		const rem = r2 - d: u64;
		const half = isqrt(rem): i32;
		fill_rect(c, cx - half, cy + dy, 2 * half + 1i32, 1i32, color);
	};
};

export fn text_width(s: str, scale: i32) i32 = {
	const bytes = *(&s: *[]u8);
	let n = 0i32;
	for (let i = 0z; i < len(bytes); i += 1) {
		if (bytes[i] != '\n') n += 1;
	};
	return n * 8i32 * scale;
};

export fn text_width_tracked(s: str, scale: i32, spacing: i32) i32 = {
	const bytes = *(&s: *[]u8);
	let n = 0i32;
	for (let i = 0z; i < len(bytes); i += 1) {
		if (bytes[i] != '\n') n += 1;
	};
	if (n == 0) return 0;
	return n * 8i32 * scale + (n - 1i32) * spacing;
};

export fn draw_text(c: *canvas, x: i32, y: i32, scale: i32, color: u32, s: str) void = {
	draw_text_tracked(c, x, y, scale, color, s, 0i32);
};

export fn draw_text_tracked(c: *canvas, x: i32, y: i32, scale: i32, color: u32, s: str, spacing: i32) void = {
	const bytes = *(&s: *[]u8);
	let cx = x;
	let cy = y;
	for (let i = 0z; i < len(bytes); i += 1) {
		const ch = bytes[i];
		if (ch == '\n') {
			cx = x;
			cy += 8i32 * scale;
			continue;
		};
		if (ch < 32 || ch > 126) {
			cx += 8i32 * scale + spacing;
			continue;
		};
		const gi = (ch - 32): size;
		for (let row = 0i32; row < 8i32; row += 1) {
			const bits = font[gi][row: size];
			for (let col = 0i32; col < 8i32; col += 1) {
				if (bits & (1: u8 << col: u8) == 0) continue;
				const px = cx + col * scale;
				const py = cy + row * scale;
				if (px + scale <= c.clip_x0 || px >= c.clip_x1 ||
					py + scale <= c.clip_y0 || py >= c.clip_y1) continue;
				fill_rect(c, px, py, scale, scale, color);
			};
		};
		cx += 8i32 * scale + spacing;
	};
};

export fn present_all(c: *canvas) void = {
	present_rect(c, 0i32, 0i32, c.w, c.h);
	frames += 1;
};

export fn present_rect(c: *canvas, x: i32, y: i32, w: i32, h: i32) void = {
	const x0: i32 = if (x < 0i32) 0i32 else x;
	const y0: i32 = if (y < 0i32) 0i32 else y;
	let x1: i32 = x + w;
	let y1: i32 = y + h;
	if (x1 > fb_w) x1 = fb_w;
	if (y1 > fb_h) y1 = fb_h;
	if (x1 <= x0 || y1 <= y0 || x0 >= fb_w || y0 >= fb_h) return;
	const fb = (fb_addr: uintptr): *[*]u32;
	const rw = x1 - x0;
	const row_bytes = (rw: size) * 4;
	for (let yy = y0; yy < y1; yy += 1) {
		const src = (yy: size) * (c.w: size) + (x0: size);
		const dst = (yy: u32) * (fb_stride: size) + (x0: size);
		rt::memcpy(&fb[dst]: *opaque, &c.px[src]: *opaque, row_bytes);
	};
	bytes_presented += (rw: u64) * ((y1 - y0): u64) * 4;
};

export fn screen_canvas() *canvas = &screen;
