// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Vela OS kernel entry. Bootstraps memory, ACPI, capabilities, graphics, the
// CPU tables and APIC, input devices, read-only ramfs, terminal, and the loop.
use acpi;
use boot;
use caps;
use cpu;
use dev;
use fs;
use gfx;
use klog;
use mem;
use shell;
use ui;
use x86;

export @symbol("kmain") fn kmain(raw: *opaque) never = {
	klog::init();
	klog::line("Vela OS 0.1 \"First Light\" booting");
	if (raw == null) {
		klog::line("no boot info pointer");
		x86::halt_forever();
	};
	const src = raw: *boot::bootinfo;
	if (src.magic != boot::BOOT_MAGIC) {
		klog::line("bad boot magic");
		x86::halt_forever();
	};
	if (src.version != boot::BOOT_VERSION) {
		klog::line("boot info version mismatch");
		x86::halt_forever();
	};
	// Copy BootInfo into kernel BSS/stack before frame allocation can reuse the
	// loader's reclaimable pages.
	let info = *src;
	const infop = &info;

	if (!mem::init(infop)) {
		klog::line("memory init failed");
		x86::halt_forever();
	};
	const _ = acpi::init(info.rsdp_addr);

	const ktok = caps::register("kernel", "0.1", caps::CAP_ALL);
	const memtok = caps::register("mem", "0.1", caps::CAP_MEMORY);
	const gfxtok = caps::register("gfx", "0.1", caps::CAP_GFX);
	const cputok = caps::register("cpu", "0.1", caps::CAP_IRQ | caps::CAP_SERIAL);
	const devtok = caps::register("dev", "0.1", caps::CAP_INPUT | caps::CAP_TIMER | caps::CAP_IRQ);
	const fstok = caps::register("fs", "0.1", caps::CAP_FS);
	const shtok = caps::register("shell", "0.1", caps::CAP_SHELL | caps::CAP_FS | caps::CAP_MEMORY | caps::CAP_TIMER | caps::CAP_GFX | caps::CAP_INPUT);
	const uitok = caps::register("ui", "0.1", caps::CAP_UI | caps::CAP_GFX | caps::CAP_INPUT | caps::CAP_TIMER | caps::CAP_SHELL);
	const _ = ktok;
	const _ = memtok;
	const _ = cputok;
	const _ = devtok;

	if (!gfx::init(infop, gfxtok)) {
		klog::line("gfx init failed");
		x86::halt_forever();
	};
	if (!fs::init(fstok)) {
		klog::line("fs init failed");
		x86::halt_forever();
	};
	cpu::init();
	dev::init();
	if (!shell::init(shtok)) {
		klog::line("shell init failed");
		x86::halt_forever();
	};
	if (!ui::init(uitok)) {
		klog::line("ui init failed (need at least 640x480)");
		x86::halt_forever();
	};

	klog::line("entering desktop event loop");
	ui::run();
};
