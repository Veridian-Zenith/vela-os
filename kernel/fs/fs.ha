// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Read-only in-memory filesystem. Every file is a statically linked string in
// the kernel image; reads are zero-copy slices guarded by a CAP_FS handle.
use caps;

export type file = struct {
	name: str,
	kind: str,
	content: str,
};

const files: [_]file = [
	file {
		name = "README",
		kind = "text",
		content = "Vela OS is a native desktop operating system.\nIt uses a single address space with direct calls.\nThe kernel and desktop are written in Hare 0.26.3.\nThere is no Linux ABI, no VM, and no ring-3 sandbox.\nType help in the terminal to see commands.\n",
	},
	file {
		name = "DESIGN",
		kind = "text",
		content = "Design notes\n------------\nKernel: Hare + QBE, own UEFI PE loader, UEFI only.\nMemory: 4-level identity map, 2 MiB pages, PAT WC framebuffer.\nInput: PS/2 keyboard and mouse on IRQ1 and IRQ12.\nTime: PIT at 1000 Hz, CMOS wall clock for the top bar.\nDisplay: software compositor with damage-rect presentation.\nFiles: read-only ramfs of statically linked documents.\n",
	},
	file {
		name = "MOTD",
		kind = "text",
		content = "Welcome to Vela.\nA small desktop built directly on the hardware.\nTry: about, mem, caps, modules, ls, cat README, bench, date.\n",
	},
	file {
		name = "VERSION",
		kind = "text",
		content = "Vela OS 0.1 \"First Light\"\nHare 0.26.3\nQBE 1.3\nUEFI x86_64, single address space\n",
	},
	file {
		name = "LICENSE",
		kind = "text",
		content = "Vela project code is licensed under OSL-3.0.\nCopyright (C) 2026 Vela OS contributors.\nSee the repository LICENSE file for the full license text.\nfont8x8 is public domain; copied Hare runtime files keep MPL-2.0.\n",
	},
];

let fs_handle: caps::handle = 0;

export fn init(h: caps::handle) bool = {
	if (!caps::check(h, caps::CAP_FS)) return false;
	fs_handle = h;
	return true;
};

export fn count() size = {
	if (fs_handle == 0) return 0;
	return len(files);
};

export fn get(i: size) file = {
	if (fs_handle == 0 || i >= len(files)) return file { name = "", kind = "", content = "" };
	if (!caps::check(fs_handle, caps::CAP_FS)) return file { name = "", kind = "", content = "" };
	return files[i];
};

export fn find(name: str) size = {
	for (let i = 0z; i < len(files); i += 1) {
		if (equal_name(files[i].name, name)) return i;
	};
	return len(files);
};

fn equal_name(a: str, b: str) bool = {
	if (len(a) != len(b)) return false;
	const ab = *(&a: *[]u8), bb = *(&b: *[]u8);
	for (let i = 0z; i < len(ab); i += 1) {
		let ca = ab[i], cb = bb[i];
		if (ca >= 'a' && ca <= 'z') ca -= 32;
		if (cb >= 'a' && cb <= 'z') cb -= 32;
		if (ca != cb) return false;
	};
	return true;
};

export fn size_of(f: file) size = len(f.content);
