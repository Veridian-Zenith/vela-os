// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Interactive terminal for Vela OS. Keeps a scrollback buffer, command
// history, and implements native commands over real kernel services.
use acpi;
use caps;
use cpu;
use dev;
use fs;
use gfx;
use klog;
use mem;
use rt;
use text;
use x86;

def MAX_LINES: size = 40;
def MAX_COLS: size = 50;
def INPUT_MAX: size = 72;
def HIST_MAX: size = 8;

let token: caps::handle = 0;
let lines: [MAX_LINES * MAX_COLS]u8 = [0...];
let line_len: [MAX_LINES]size = [0...];
let line_count: size = 0;
let input: [INPUT_MAX]u8 = [0...];
let input_len: size = 0;
let cmd_count: u64 = 0;

let hist_buf: [HIST_MAX * MAX_COLS]u8 = [0...];
let hist_len: [HIST_MAX]size = [0...];
let hist_count: size = 0;
let hist_start: size = 0;
let hist_pos: size = 0;

let bench_mbs: u64 = 0;
let bench_ms: u64 = 0;
let bench_cb100: u64 = 0;

fn as_str(b: []u8) str = *(&b: *str);

fn slice_str(b: []u8, start: size, end: size) str = {
	const sub = b[start..end];
	return *(&sub: *str);
};

export fn init(h: caps::handle) bool = {
	if (!caps::check(h, caps::CAP_SHELL)) return false;
	token = h;
	add_line("VELA OS 0.1  |  First Light");
	add_line("Hare + QBE  /  single address space");
	add_line("owned UEFI loader  /  no VM, no sandbox");
	add_line("type 'help' for commands");
	add_line("try: help, about, fetch, mem, caps, bench, ls");
	add_line("try: cat README, date, uptime, memtest");
	add_line("");
	return true;
};

fn add_line(s: str) void = {
	const bytes = *(&s: *[]u8);
	let cur: [MAX_COLS]u8 = [0...];
	let cur_len = 0z;
	let produced = false;
	for (let i = 0z; i < len(bytes); i += 1) {
		const ch = bytes[i];
		if (ch == '\r') continue;
		if (ch == '\n') {
			push_line(cur[..], cur_len);
			produced = true;
			cur_len = 0z;
			continue;
		};
		cur[cur_len] = ch;
		cur_len += 1;
		if (cur_len >= MAX_COLS) {
			push_line(cur[..], cur_len);
			produced = true;
			cur_len = 0z;
		};
	};
	if (cur_len > 0 || !produced) {
		push_line(cur[..], cur_len);
	};
};

fn push_line(src: []u8, n: size) void = {
	if (line_count >= MAX_LINES) {
		const bytes = (MAX_LINES - 1) * MAX_COLS;
		rt::memmove(&lines[0]: *opaque, &lines[MAX_COLS]: *opaque, bytes);
		for (let i = 0z; i < MAX_LINES - 1; i += 1) {
			line_len[i] = line_len[i + 1];
		};
		line_count = MAX_LINES - 1;
	};
	const idx = line_count;
	const base = idx * MAX_COLS;
	let count = n;
	if (count > MAX_COLS) count = MAX_COLS;
	for (let i = 0z; i < count; i += 1) {
		lines[base + i] = src[i];
	};
	line_len[idx] = count;
	line_count += 1;
};

export fn line_total() size = line_count;
export fn commands_run() u64 = cmd_count;
export fn last_bench_mbs() u64 = bench_mbs;
export fn last_bench_ms() u64 = bench_ms;
export fn last_bench_cb100() u64 = bench_cb100;

export fn draw(c: *gfx::canvas, x: i32, y: i32, w: i32, h: i32, now_ms: u64, focused: bool) void = {
	const bg = gfx::rgb(0x070504);
	gfx::fill_round_rect(c, x, y, w, h, 8i32, bg);
	gfx::set_clip(c, x + 6i32, y + 4i32, w - 12i32, h - 8i32);
	const lh: i32 = 20i32;
	let rows = (h - 8i32) / lh;
	if (rows < 2i32) rows = 2i32;
	const text_rows = rows - 1i32;
	let start = 0z;
	if (line_count > (text_rows: size)) {
		start = line_count - text_rows: size;
	};
	const normal = gfx::rgb(0xdcc7a8);
	const prompt_c = gfx::rgb(0xffb347);
	const input_c = gfx::rgb(0xfff3df);
	const tx = x + 10i32;
	for (let r = 0i32; r < text_rows; r += 1) {
		const idx = start + r: size;
		if (idx >= line_count) break;
		const llen = line_len[idx];
		if (llen == 0) continue;
		const base = idx * MAX_COLS;
		const ly = y + 6i32 + r * lh;
		if (llen >= 6 && lines[base] == 'v' && lines[base + 1] == 'e' &&
			lines[base + 2] == 'l' && lines[base + 3] == 'a' &&
			lines[base + 4] == '>' && lines[base + 5] == ' ') {
			gfx::draw_text(c, tx, ly, 2i32, prompt_c, as_str(lines[base..base + 5]));
			const tb = base + 6;
			gfx::draw_text(c, tx + 6i32 * 16i32, ly, 2i32, input_c, as_str(lines[tb..tb + llen - 6]));
		} else {
			gfx::draw_text(c, tx, ly, 2i32, normal, as_str(lines[base..base + llen]));
		};
	};

	// Prompt line with editable input and block cursor.
	const prompt = "vela>";
	const py = y + 6i32 + text_rows * lh;
	gfx::draw_text(c, tx, py, 2i32, prompt_c, prompt);
	const ix = tx + 5i32 * 16i32;
	if (input_len > 0) {
		gfx::draw_text(c, ix, py, 2i32, input_c, as_str(input[..input_len]));
	};
	const cur_x = ix + (input_len: i32) * 16i32;
	if (focused) {
		if (now_ms / 500 % 2 == 0) {
			gfx::fill_rect(c, cur_x, py + 2i32, 10i32, 14i32, prompt_c);
		};
	} else {
		// Unfocused windows show a thin caret that does not blink.
		gfx::fill_rect(c, cur_x, py + 2i32, 2i32, 14i32, gfx::rgb(0x8f6a3e));
	};
	gfx::canvas_reset(c);
};

fn hist_slot(pos: size) size = {
	return (hist_start + pos) % HIST_MAX;
};

fn history_push(s: []u8) void = {
	if (len(s) == 0) return;
	let n = len(s);
	if (n > (MAX_COLS: size)) n = MAX_COLS: size;
	if (hist_count > 0) {
		const last = hist_slot(hist_count - 1);
		const lb = last * MAX_COLS;
		if (hist_len[last] == n) {
			let same = true;
			for (let i = 0z; i < n; i += 1) {
				if (hist_buf[lb + i] != s[i]) {
					same = false;
					break;
				};
			};
			if (same) {
				hist_pos = hist_count;
				return;
			};
		};
	};
	let slot: size = 0;
	if (hist_count < HIST_MAX) {
		slot = hist_slot(hist_count);
		hist_count += 1;
	} else {
		// Full ring: overwrite the oldest entry and advance the start.
		slot = hist_start;
		hist_start = (hist_start + 1) % HIST_MAX;
	};
	const base = slot * MAX_COLS;
	for (let i = 0z; i < n; i += 1) hist_buf[base + i] = s[i];
	hist_len[slot] = n;
	hist_pos = hist_count;
};

fn history_load_back() void = {
	if (hist_count == 0 || hist_pos == 0) return;
	if (hist_pos > hist_count) hist_pos = hist_count;
	hist_pos -= 1;
	const slot = hist_slot(hist_pos);
	const base = slot * MAX_COLS;
	const n = hist_len[slot];
	for (let i = 0z; i < n; i += 1) input[i] = hist_buf[base + i];
	input_len = n;
};

fn history_load_forward() void = {
	if (hist_pos >= hist_count) return;
	hist_pos += 1;
	if (hist_pos == hist_count) {
		input_len = 0z;
		return;
	};
	const slot = hist_slot(hist_pos);
	const base = slot * MAX_COLS;
	const n = hist_len[slot];
	for (let i = 0z; i < n; i += 1) input[i] = hist_buf[base + i];
	input_len = n;
};

fn insert_two_spaces() void = {
	if (input_len + 2 <= INPUT_MAX) {
		input[input_len] = ' ';
		input[input_len + 1] = ' ';
		input_len += 2;
	};
};

export fn handle_key(ascii: i32, special: i32) bool = {
	if (special != 0) {
		if (special == dev::KEY_BACKSPACE) {
			if (input_len > 0) input_len -= 1;
			return true;
		} else if (special == dev::KEY_ESC) {
			input_len = 0;
			return true;
		} else if (special == dev::KEY_UP) {
			history_load_back();
			return true;
		} else if (special == dev::KEY_DOWN) {
			history_load_forward();
			return true;
		} else if (special == dev::KEY_TAB) {
			insert_two_spaces();
			return true;
		};
		return false;
	};
	if (ascii == '\n') {
		execute_current();
		return true;
	};
	if (ascii == '\t') {
		insert_two_spaces();
		return true;
	};
	if (ascii >= 32 && ascii <= 126) {
		if (input_len < INPUT_MAX) {
			input[input_len] = ascii: u8;
			input_len += 1;
		};
		return true;
	};
	return false;
};

fn echo_line(s: []u8) void = {
	let buf: [96]u8 = [0...];
	let n = 0z;
	text::put(buf[..], &n, "vela> ");
	for (let i = 0z; i < len(s) && n < len(buf); i += 1) {
		buf[n] = s[i];
		n += 1;
	};
	add_line(as_str(buf[..n]));
};

fn execute_current() void = {
	let raw: [INPUT_MAX]u8 = [0...];
	const raw_len = input_len;
	for (let i = 0z; i < raw_len; i += 1) raw[i] = input[i];
	history_push(raw[..raw_len]);
	echo_line(raw[..raw_len]);
	input_len = 0;
	const trimmed = text::trim(as_str(raw[..raw_len]));
	if (len(trimmed) == 0) return;
	cmd_count += 1;
	run_command(trimmed);
};

fn run_command(whole: str) void = {
	const tb = *(&whole: *[]u8);
	let sp = len(tb);
	for (let i = 0z; i < len(tb); i += 1) {
		if (tb[i] == ' ') {
			sp = i;
			break;
		};
	};
	const cmd = slice_str(tb, 0, sp);
	const rest = if (sp < len(tb)) text::trim(slice_str(tb, sp + 1, len(tb))) else "";

	if (text::equal(cmd, "help")) {
		add_line("help about version fetch mem uptime date");
		add_line("ls cat caps modules bench memtest echo");
		add_line("cpu acpi dmesg shutdown");
		add_line("fault [pf|div] clear reboot");
	} else if (text::equal(cmd, "about")) {
		cmd_about();
	} else if (text::equal(cmd, "version")) {
		add_line("Vela OS 0.1 \"First Light\"");
		add_line("Hare 0.26.3 + QBE 1.3; UEFI x86_64 loader; single address space");
	} else if (text::equal(cmd, "fetch")) {
		cmd_fetch();
	} else if (text::equal(cmd, "mem")) {
		cmd_mem();
	} else if (text::equal(cmd, "uptime")) {
		cmd_uptime();
	} else if (text::equal(cmd, "date")) {
		cmd_date();
	} else if (text::equal(cmd, "ls")) {
		cmd_ls();
	} else if (text::equal(cmd, "cat")) {
		cmd_cat(rest);
	} else if (text::equal(cmd, "caps")) {
		cmd_caps(false);
	} else if (text::equal(cmd, "modules")) {
		cmd_caps(true);
	} else if (text::equal(cmd, "bench")) {
		cmd_bench();
	} else if (text::equal(cmd, "memtest")) {
		cmd_memtest();
	} else if (text::equal(cmd, "echo")) {
		add_line(rest);
	} else if (text::equal(cmd, "cpu")) {
		cmd_cpu();
	} else if (text::equal(cmd, "acpi")) {
		cmd_acpi();
	} else if (text::equal(cmd, "dmesg")) {
		cmd_dmesg();
	} else if (text::equal(cmd, "fault")) {
		cmd_fault(rest);
	} else if (text::equal(cmd, "shutdown")) {
		cmd_shutdown();
	} else if (text::equal(cmd, "clear")) {
		line_count = 0;
	} else if (text::equal(cmd, "reboot")) {
		add_line("rebooting...");
		klog::line("shell: reboot requested");
		if (acpi::reset()) {
			for (true) x86::hlt();
		};
		x86::reboot();
	} else {
		let b: [128]u8 = [0...];
		let n = 0z;
		text::put(b[..], &n, "unknown command: ");
		text::put(b[..], &n, cmd);
		text::put(b[..], &n, " (try help)");
		add_line(as_str(b[..n]));
	};
};

fn cmd_about() void = {
	add_line("Vela is a native desktop OS made from the boot up.");
	add_line("Boot: own UEFI PE loader embeds the kernel in .rdata.");
	add_line("Kernel: Hare + QBE, direct calls, one address space.");
	add_line("Memory: own 4-level map, 64 GiB direct map, PAT WC for GOP.");
	add_line("UI: damage-rect software compositor; PS/2 input.");
	add_line("No Linux ABI, no VM, no microkernel IPC, no ring-3.");
	add_line("Limits: single CPU, read-only ramfs, no network/GPU yet.");
};

fn cmd_fetch() void = {
	add_line("OS      Vela 0.1 First Light");
	add_line("Kernel  Hare 0.26.3 + QBE 1.3");
	add_line("Space   single address space");
	add_line("Boot    owned UEFI PE loader");
	add_line("Display damage-rect compositor");
	add_line("Input   PS/2 keyboard + mouse");
	add_line("Files   read-only ramfs");
};

fn cmd_mem() void = {
	let b: [160]u8 = [0...];
	let n = 0z;
	text::put(b[..], &n, "RAM: ");
	text::dec(b[..], &n, mem::usable_mib());
	text::put(b[..], &n, " MiB usable, ");
	text::dec(b[..], &n, mem::free_mib());
	text::put(b[..], &n, " MiB free in ");
	text::dec(b[..], &n, mem::mmap_count(): u64);
	text::put(b[..], &n, " mmap entries");
	add_line(as_str(b[..n]));
	n = 0;
	text::put(b[..], &n, "heap: ");
	text::dec(b[..], &n, rt::heap_arena_used(): u64 / 1024);
	text::put(b[..], &n, " KiB used of ");
	text::dec(b[..], &n, rt::heap_arena_size(): u64 / 1024);
	text::put(b[..], &n, " KiB arena");
	add_line(as_str(b[..n]));
	n = 0;
	text::put(b[..], &n, "paging: 4-level, low identity + high direct map");
	add_line(as_str(b[..n]));
	n = 0;
	text::put(b[..], &n, "PAT: ");
	text::put(b[..], &n, if (mem::has_pat()) "on, framebuffer WC" else "off");
	text::put(b[..], &n, "  NX: ");
	text::put(b[..], &n, if (mem::has_nx()) "on" else "off");
	add_line(as_str(b[..n]));
	n = 0;
	text::put(b[..], &n, "kernel end: 0x");
	text::hex(b[..], &n, mem::kernel_end(), 8);
	add_line(as_str(b[..n]));
	n = 0;
	text::put(b[..], &n, "direct map: 64 GiB, high free ");
	text::dec(b[..], &n, mem::high_free_mib());
	text::put(b[..], &n, " MiB");
	add_line(as_str(b[..n]));
	n = 0;
	text::put(b[..], &n, "mmio UC 2M pages: ");
	text::dec(b[..], &n, mem::mmio_uc_page_count());
	add_line(as_str(b[..n]));
};

fn cmd_uptime() void = {
	let b: [128]u8 = [0...];
	let n = 0z;
	const ms = dev::ticks_ms();
	text::put(b[..], &n, "uptime: ");
	text::dec(b[..], &n, ms / 1000);
	text::put(b[..], &n, " s (");
	text::dec(b[..], &n, ms);
	text::put(b[..], &n, " ms at 1 kHz)");
	add_line(as_str(b[..n]));
};

fn cmd_date() void = {
	const (h, m, s) = dev::rtc_time();
	const (day, month, year) = dev::rtc_date();
	let b: [96]u8 = [0...];
	let n = 0z;
	text::dec_pad(b[..], &n, year: u64, 4);
	text::putc(b[..], &n, '-');
	text::dec_pad(b[..], &n, month: u64, 2);
	text::putc(b[..], &n, '-');
	text::dec_pad(b[..], &n, day: u64, 2);
	text::putc(b[..], &n, ' ');
	text::dec_pad(b[..], &n, h: u64, 2);
	text::putc(b[..], &n, ':');
	text::dec_pad(b[..], &n, m: u64, 2);
	text::putc(b[..], &n, ':');
	text::dec_pad(b[..], &n, s: u64, 2);
	text::put(b[..], &n, " UTC (CMOS)");
	add_line(as_str(b[..n]));
};

fn cmd_ls() void = {
	const count = fs::count();
	for (let i = 0z; i < count; i += 1) {
		const f = fs::get(i);
		let b: [128]u8 = [0...];
		let n = 0z;
		text::put(b[..], &n, "  ");
		text::put(b[..], &n, f.name);
		text::put(b[..], &n, "  (");
		text::dec(b[..], &n, fs::size_of(f): u64);
		text::put(b[..], &n, " B, ");
		text::put(b[..], &n, f.kind);
		text::putc(b[..], &n, ')');
		add_line(as_str(b[..n]));
	};
	if (count == 0) add_line("  (filesystem unavailable)");
};

fn cmd_cat(name: str) void = {
	if (len(name) == 0) {
		add_line("usage: cat <name>  (try ls)");
		return;
	};
	const idx = fs::find(name);
	if (idx >= fs::count()) {
		let b: [128]u8 = [0...];
		let n = 0z;
		text::put(b[..], &n, "cat: no such file: ");
		text::put(b[..], &n, name);
		add_line(as_str(b[..n]));
		return;
	};
	const f = fs::get(idx);
	add_line(f.content);
};

fn cmd_caps(brief: bool) void = {
	const count = caps::module_count();
	for (let i = 0z; i < count; i += 1) {
		const r = caps::get(i);
		let b: [160]u8 = [0...];
		let n = 0z;
		text::put(b[..], &n, "  ");
		text::put(b[..], &n, r.name);
		if (!brief) {
			text::putc(b[..], &n, ' ');
			text::put(b[..], &n, r.version);
			text::put(b[..], &n, " rights=0x");
			text::hex(b[..], &n, r.rights, 3);
			text::put(b[..], &n, " calls=");
			text::dec(b[..], &n, r.calls);
			text::put(b[..], &n, " denied=");
			text::dec(b[..], &n, r.denied);
		} else {
			text::put(b[..], &n, " ");
			text::put(b[..], &n, r.version);
		};
		add_line(as_str(b[..n]));
	};
	let b: [160]u8 = [0...];
	let n = 0z;
	text::put(b[..], &n, "grants=");
	text::dec(b[..], &n, caps::grant_count());
	text::put(b[..], &n, " calls=");
	text::dec(b[..], &n, caps::call_total());
	text::put(b[..], &n, " denied=");
	text::dec(b[..], &n, caps::deny_total());
	add_line(as_str(b[..n]));
};

fn cmd_bench() void = {
	const MB: size = 1024 * 1024;
	const src = alloc([0u8...], MB)!;
	const dst = alloc([0u8...], MB)!;
	rt::memset(&src[0]: *opaque, 0x5a, MB);
	rt::memset(&dst[0]: *opaque, 0xa5, MB);
	const t0 = dev::ticks_ms();
	const c0 = x86::rdtsc();
	for (let i = 0u32; i < 32u32; i += 1) {
		if (i % 2 == 0) {
			rt::memcpy(&dst[0]: *opaque, &src[0]: *opaque, MB);
		} else {
			rt::memcpy(&src[0]: *opaque, &dst[0]: *opaque, MB);
		};
	};
	const c1 = x86::rdtsc();
	const t1 = dev::ticks_ms();
	const total: u64 = 32 * 1024 * 1024;
	let ms = t1 - t0;
	if (ms == 0) ms = 1;
	bench_ms = ms;
	bench_mbs = 32 * 1000 / ms;
	bench_cb100 = (c1 - c0) * 100 / total;
	let b: [160]u8 = [0...];
	let n = 0z;
	text::put(b[..], &n, "memcpy 32 MiB in ");
	text::dec(b[..], &n, ms);
	text::put(b[..], &n, " ms");
	add_line(as_str(b[..n]));
	n = 0;
	text::put(b[..], &n, "throughput: ");
	text::dec(b[..], &n, bench_mbs);
	text::put(b[..], &n, " MiB/s, ");
	text::dec(b[..], &n, bench_cb100 / 100);
	text::putc(b[..], &n, '.');
	text::dec_pad(b[..], &n, bench_cb100 % 100, 2);
	text::put(b[..], &n, " cycles/byte");
	add_line(as_str(b[..n]));
	free(src);
	free(dst);
};

fn feat_tok(b: []u8, n: *size, label: str, on: bool) void = {
	if (!on) return;
	text::putc(b, n, ' ');
	text::put(b, n, label);
};

fn cmd_cpu() void = {
	add_line(cpu::vendor());
	if (len(cpu::brand()) > 0) add_line(cpu::brand());
	let b: [208]u8 = [0...];
	let n = 0z;
	text::put(b[..], &n, "family=");
	text::dec(b[..], &n, cpu::family(): u64);
	text::put(b[..], &n, " model=");
	text::dec(b[..], &n, cpu::model(): u64);
	text::put(b[..], &n, " step=");
	text::dec(b[..], &n, cpu::stepping(): u64);
	text::put(b[..], &n, " threads=");
	text::dec(b[..], &n, cpu::logical_threads(): u64);
	add_line(as_str(b[..n]));
	const ecx = cpu::feature_ecx();
	const edx = cpu::feature_edx();
	const ext = cpu::feature_ext_edx();
	n = 0;
	text::put(b[..], &n, "feat:");
	feat_tok(b[..], &n, "TSC", edx & (1 << 4) != 0);
	feat_tok(b[..], &n, "APIC", edx & (1 << 9) != 0);
	feat_tok(b[..], &n, "PAT", edx & (1 << 16) != 0);
	feat_tok(b[..], &n, "SSE", edx & (1 << 25) != 0);
	feat_tok(b[..], &n, "SSE2", edx & (1 << 26) != 0);
	feat_tok(b[..], &n, "x2APIC", ecx & (1 << 21) != 0);
	feat_tok(b[..], &n, "AVX", ecx & (1 << 28) != 0);
	feat_tok(b[..], &n, "NX", ext & (1 << 20) != 0);
	feat_tok(b[..], &n, "LM", ext & (1 << 29) != 0);
	feat_tok(b[..], &n, "INV-TSC", cpu::invariant_tsc());
	add_line(as_str(b[..n]));
	add_line(if (cpu::timer_active()) "timer: LAPIC 1 kHz" else "timer: PIT 1000 Hz");
	add_line(if (cpu::ioapic_active()) "irqs: IOAPIC" else "irqs: 8259 PIC");
	n = 0;
	text::put(b[..], &n, "tss: TR=0x");
	text::hex(b[..], &n, x86::str_reg(): u64, 4);
	text::put(b[..], &n, " IST stacks=3");
	add_line(as_str(b[..n]));
};

fn cmd_acpi() void = {
	if (!acpi::present()) {
		add_line("ACPI: no RSDP/tables");
		return;
	};
	let b: [160]u8 = [0...];
	let n = 0z;
	text::put(b[..], &n, "ACPI rev ");
	text::dec(b[..], &n, acpi::revision(): u64);
	text::put(b[..], &n, " ");
	text::put(b[..], &n, if (acpi::xsdt_used()) "XSDT" else "RSDT");
	text::put(b[..], &n, " tables=");
	text::dec(b[..], &n, acpi::table_count(): u64);
	add_line(as_str(b[..n]));
	n = 0;
	text::put(b[..], &n, "FADT pm1a=0x");
	text::hex(b[..], &n, acpi::pm1a_control(): u64, 4);
	if (acpi::has_reset_register()) {
		text::put(b[..], &n, " reset=");
		text::put(b[..], &n, if (acpi::reset_space_id() == 1) "io:" else "mem:");
		text::hex(b[..], &n, acpi::reset_register() & 0xffff, 4);
	};
	add_line(as_str(b[..n]));
	n = 0;
	text::put(b[..], &n, "MADT cpus=");
	text::dec(b[..], &n, acpi::madt_cpu_count(): u64);
	if (acpi::madt_ioapic_count() > 0) {
		text::put(b[..], &n, " ioapic=0x");
		text::hex(b[..], &n, acpi::madt_ioapic_addr(0), 8);
	};
	add_line(as_str(b[..n]));
	if (acpi::has_hpet_table()) {
		n = 0;
		text::put(b[..], &n, "HPET 0x");
		text::hex(b[..], &n, acpi::hpet_base(), 8);
		text::put(b[..], &n, " ");
		text::dec(b[..], &n, acpi::hpet_period(): u64);
		text::put(b[..], &n, " fs, ");
		text::dec(b[..], &n, acpi::hpet_timer_count(): u64);
		text::put(b[..], &n, " timers");
		add_line(as_str(b[..n]));
	};
	add_line(if (cpu::ioapic_active()) "IRQ: LAPIC timer + IOAPIC" else
		(if (cpu::timer_active()) "IRQ: LAPIC timer + 8259 PIC" else "IRQ: 8259 PIC + PIT"));
};

fn cmd_dmesg() void = {
	const total = klog::log_count();
	if (total == 0) {
		add_line("(log empty)");
		return;
	};
	let start = 0z;
	if (total > 12) start = total - 12;
	for (let i = start; i < total; i += 1) add_line(klog::log_line(i));
};

fn cmd_fault(rest: str) void = {
	let kind: u32 = 0;
	if (text::equal(rest, "pf")) {
		kind = 1;
	} else if (text::equal(rest, "div")) {
		kind = 2;
	};
	if (kind == 1) {
		add_line("fault: page fault test");
		klog::line("shell: test page fault requested");
	} else if (kind == 2) {
		add_line("fault: divide error test");
		klog::line("shell: test divide error requested");
	} else {
		add_line("fault: invalid opcode test");
		klog::line("shell: test invalid opcode requested");
	};
	x86::debug_fault(kind);
};

fn cmd_shutdown() void = {
	if (!acpi::shutdown()) add_line("shutdown: no FADT PM1a block");
};

fn cmd_memtest() void = {
	let addrs: [16]uintptr = [0...];
	let ok = true;
	let n_alloc = 0z;
	for (let i = 0z; i < 16; i += 1) {
		const a = mem::page_alloc();
		if (a == 0) {
			ok = false;
			break;
		};
		addrs[i] = a;
		n_alloc += 1;
		const p = a: *[*]u64;
		for (let j = 0z; j < 512; j += 1) {
			p[j] = 0x5a5a000000000000 ^ ((i: u64) << 32) ^ (j: u64);
		};
	};
	if (ok) {
		for (let i = 0z; i < 16; i += 1) {
			const p = addrs[i]: *[*]u64;
			for (let j = 0z; j < 512; j += 1) {
				const want = 0x5a5a000000000000 ^ ((i: u64) << 32) ^ (j: u64);
				if (p[j] != want) ok = false;
			};
		};
	};
	for (let i = 0z; i < n_alloc; i += 1) {
		const _ = mem::page_free(addrs[i]);
	};
	if (ok) {
		add_line("memtest: 16 pages alloc/verify/free OK");
	} else {
		add_line("memtest: 16-page test FAILED");
	};

	// Ownership checks: double free and freeing a reserved page must fail.
	const p = mem::page_alloc();
	let own = p != 0;
	if (own) {
		if (!mem::page_free(p)) own = false;
		if (mem::page_free(p)) own = false;
	};
	if (mem::page_free(0: uintptr)) own = false;
	if (own) {
		add_line("memtest: bad-free rejected OK");
	} else {
		add_line("memtest: ownership check FAILED");
	};

	// High memory through the direct map (present when RAM goes above 4 GiB).
	if (mem::free_high_page_count() == 0) {
		add_line("memtest: no RAM above 4 GiB");
	} else {
		const h = mem::page_alloc_high();
		let hok = h != 0;
		let phys: u64 = 0;
		if (hok) {
			phys = mem::virt_to_phys(h: u64);
			if (phys < 0x100000000) hok = false;
			const hp = h: *[*]u64;
			for (let j = 0z; j < 512; j += 1) hp[j] = 0x1234000000000000 ^ (j: u64);
			for (let j = 0z; j < 512; j += 1) {
				if (hp[j] != (0x1234000000000000 ^ (j: u64))) hok = false;
			};
			if (!mem::page_free(h)) hok = false;
		};
		let b: [64]u8 = [0...];
		let bn = 0z;
		if (hok) {
			text::put(b[..], &bn, "memtest: high page 0x");
			text::hex(b[..], &bn, phys, 9);
			text::put(b[..], &bn, " OK");
		} else {
			text::put(b[..], &bn, "memtest: high page FAILED");
		};
		add_line(as_str(b[..bn]));
	};
};
