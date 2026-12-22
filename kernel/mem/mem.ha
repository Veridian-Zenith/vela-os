// Copyright (C) 2026 Vela OS contributors
// Licensed under the Open Software License version 3.0 (OSL-3.0).
// SPDX-License-Identifier: OSL-3.0
// Physical memory registry, owned-frame allocator and our own x86_64 page
// tables. Low 4 GiB are identity-mapped (2 MiB pages); physical 0..64 GiB is
// also direct-mapped at 0xFFFF800000000000 for RAM and MMIO above 4 GiB.
// The frame bitmap has two bits per page: free, pinned, allocated. Only
// allocated frames can be freed, so reserved and kernel memory stay protected.
use boot;
use klog;
use text;
use x86;

@symbol("k_pml4") let pml4: [512]u64;
@symbol("k_pdpt") let pdpt: [512]u64;
@symbol("k_pds") let pds: [4][512]u64;
@symbol("k_high_pdpt") let high_pdpt: [512]u64;
@symbol("k_high_pds") let high_pds: [64][512]u64;
@symbol("_kernel_end") const kernel_end_sym: [*]u8;

def MAX_MMAP: size = 1024;
def PAGE_SIZE: u64 = 4096;
def LOW_RESERVED: u64 = 0x100000;
def LOW_WINDOW: u64 = 0x100000000; // 4 GiB identity-mapped window
def PHYS_LIMIT: u64 = 0x1000000000; // 64 GiB managed/direct-mapped window
def HIGH_PDS_COUNT: size = 64;
def BITMAP_BYTES: size = 4194304; // 2 bits per page for 64 GiB
def DIRECT_BASE: u64 = 0xffff800000000000;

def PTE_P: u64 = 1 << 0;
def PTE_W: u64 = 1 << 1;
def PTE_PWT: u64 = 1 << 3;
def PTE_PCD: u64 = 1 << 4;
def PTE_PS: u64 = 1 << 7;
def PTE_PAT: u64 = 1 << 12;
def PTE_NX: u64 = 1 << 63;

def ST_FREE: u8 = 0;
def ST_PINNED: u8 = 1;
def ST_ALLOC: u8 = 2;

let entries: [MAX_MMAP]boot::mmap_entry = [boot::mmap_entry {
	base = 0, pages = 0, typ = 0, reserved = 0,
}...];
let entry_count: size = 0;
let bitmap: [BITMAP_BYTES]u8 = [0...];
let search_hint: u64 = 0;
let high_hint: u64 = LOW_WINDOW / PAGE_SIZE;

let usable_bytes: u64 = 0;
let free_pages: u64 = 0;
let high_free_pages: u64 = 0;
let pat_ok = false;
let nx_ok = false;
let fb_wc_pages: u64 = 0;
let mmio_uc_pages: u64 = 0;
let bad_frees: u64 = 0;

export fn init(info: *boot::bootinfo) bool = {
	if (info.mmap_entry_size != 24 || info.mmap_addr == 0) {
		klog::line("mem: malformed memory map from loader");
		return false;
	};
	if (info.mmap_count > MAX_MMAP: u64) {
		klog::puts("[vela] mem: memory map too large: ");
		klog::dec(info.mmap_count);
		klog::puts(" entries, max ");
		klog::dec(MAX_MMAP: u64);
		klog::putc('\n');
		return false;
	};
	const src = (info.mmap_addr: uintptr): *[*]boot::mmap_entry;
	const n = info.mmap_count: size;
	entry_count = n;
	for (let i = 0z; i < entry_count; i += 1) {
		entries[i] = src[i];
	};

	// Start with every page pinned (0x55 = four PINNED two-bit states).
	for (let i = 0z; i < BITMAP_BYTES; i += 1) bitmap[i] = 0x55;

	const kernel_start = info.kernel_phys;
	const kernel_stop = info.kernel_phys + info.kernel_size;
	for (let i = 0z; i < entry_count; i += 1) {
		const e = &entries[i];
		if (e.typ != boot::MMAP_USABLE) continue;
		if (e.base >= PHYS_LIMIT) continue;
		let start = e.base;
		if (start < LOW_RESERVED) start = LOW_RESERVED;
		start = (start + PAGE_SIZE - 1) & ~(PAGE_SIZE - 1);
		const max_pages = (PHYS_LIMIT - e.base) / PAGE_SIZE;
		let pages = e.pages;
		if (pages > max_pages) pages = max_pages;
		const stop = (e.base + pages * PAGE_SIZE) & ~(PAGE_SIZE - 1);
		if (stop <= start) continue;
		usable_bytes += stop - start;
		let page = start / PAGE_SIZE;
		const end_page = stop / PAGE_SIZE;
		for (page < end_page) {
			const addr = page * PAGE_SIZE;
			if (addr < kernel_start || addr >= kernel_stop) {
				if (page_state(page) != ST_FREE) {
					set_page_state(page, ST_FREE);
					free_pages += 1;
					if (addr >= LOW_WINDOW) high_free_pages += 1;
				};
			};
			page += 1;
		};
	};

	// Detect PAT and NX.
	let leaf: [4]u32 = [0...];
	x86::cpuid(1, &leaf);
	pat_ok = leaf[3] & (1 << 16) != 0;
	x86::cpuid(0x80000001, &leaf);
	nx_ok = leaf[3] & (1 << 20) != 0;

	if (pat_ok) {
		// PAT0 WB, PAT1 WC, PAT2 UC-, PAT3 UC, PAT4 WC, PAT5 WT, PAT6 UC-, PAT7 UC.
		// 2 MiB PDEs select PAT4 with the PAT bit (WC) or PAT3 with PCD+PWT (UC).
		x86::wrmsr(x86::MSR_PAT, 0x0007040100070106);
	};
	if (nx_ok) {
		let efer = x86::rdmsr(x86::MSR_EFER);
		efer |= x86::EFER_NX;
		x86::wrmsr(x86::MSR_EFER, efer);
	};

	build_page_tables(info);

	// Enable write protection and make sure caches are not disabled.
	let cr0 = x86::rdcr0();
	cr0 = (cr0 | x86::CR0_WP) & ~(x86::CR0_CD | x86::CR0_NW);
	x86::wrcr0(cr0);
	x86::wrcr4(x86::rdcr4() | x86::CR4_PGE);

	const table_addr = &pml4[0]: uintptr: u64;
	x86::wrcr3(table_addr);

	klog::line("paging: own 4-level map, low 4 GiB + 64 GiB direct map");
	let pb: [144]u8 = [0...];
	let pn = 0z;
	text::put(pb[..], &pn, "paging: cr3=0x");
	text::hex(pb[..], &pn, table_addr, 16);
	text::put(pb[..], &pn, " pat=");
	text::dec(pb[..], &pn, if (pat_ok) 1 else 0);
	text::put(pb[..], &pn, " nx=");
	text::dec(pb[..], &pn, if (nx_ok) 1 else 0);
	text::put(pb[..], &pn, " fb-wc-pages=");
	text::dec(pb[..], &pn, fb_wc_pages);
	text::put(pb[..], &pn, " mmio-uc-pages=");
	text::dec(pb[..], &pn, mmio_uc_pages);
	const ps = pb[..pn];
	klog::line(*(&ps: *str));

	let mb: [128]u8 = [0...];
	let mn = 0z;
	text::put(mb[..], &mn, "memory: usable=");
	text::dec(mb[..], &mn, usable_mib());
	text::put(mb[..], &mn, " MiB free=");
	text::dec(mb[..], &mn, free_mib());
	text::put(mb[..], &mn, " MiB high-free=");
	text::dec(mb[..], &mn, high_free_mib());
	text::put(mb[..], &mn, " MiB");
	klog::line(as_str(mb[..mn]));

	return selftest();
};

fn as_str(b: []u8) str = *(&b: *str);

fn page_state(page: u64) u8 = {
	const idx = (page / 4): size;
	const shift = ((page % 4): u8) * 2;
	return (bitmap[idx] >> shift) & 0x3;
};

fn set_page_state(page: u64, st: u8) void = {
	const idx = (page / 4): size;
	const shift = ((page % 4): u8) * 2;
	bitmap[idx] = (bitmap[idx] & ~(0x3u8 << shift)) | (st << shift);
};

fn mark_low(idx: u64, pde: u64) void = {
	const i = (idx / 512): size;
	const j = (idx % 512): size;
	pds[i][j] = pde;
};

fn mark_high(idx: u64, pde: u64) void = {
	const hi = (idx / 512): size;
	const hj = (idx % 512): size;
	if (hi < HIGH_PDS_COUNT) high_pds[hi][hj] = pde;
};

fn mark_wc(phys: u64) void = {
	const idx = phys / 0x200000;
	if (idx < LOW_WINDOW / 0x200000) {
		const i = (idx / 512): size;
		const j = (idx % 512): size;
		let p = pds[i][j];
		p = (p & ~(PTE_PCD | PTE_PWT)) | PTE_PAT;
		if (nx_ok) p |= PTE_NX;
		pds[i][j] = p;
		fb_wc_pages += 1;
	};
	const hi = (idx / 512): size;
	const hj = (idx % 512): size;
	if (hi < HIGH_PDS_COUNT) {
		let q = high_pds[hi][hj];
		q = (q & ~(PTE_PCD | PTE_PWT)) | PTE_PAT;
		high_pds[hi][hj] = q;
	};
};

fn mark_uc(phys: u64) void = {
	const idx = phys / 0x200000;
	if (idx < LOW_WINDOW / 0x200000) {
		const i = (idx / 512): size;
		const j = (idx % 512): size;
		let p = pds[i][j];
		if (p & PTE_PAT != 0) return; // framebuffer WC takes priority
		const uc_set = (p & (PTE_PCD | PTE_PWT)) == (PTE_PCD | PTE_PWT);
		if (!uc_set) {
			let q = (p | PTE_PCD | PTE_PWT) & ~PTE_PAT;
			if (nx_ok) q |= PTE_NX;
			pds[i][j] = q;
			mmio_uc_pages += 1;
		} else if (nx_ok && p & PTE_NX == 0) {
			pds[i][j] = p | PTE_NX;
		};
	};
	const hi = (idx / 512): size;
	const hj = (idx % 512): size;
	if (hi < HIGH_PDS_COUNT) {
		const q = high_pds[hi][hj];
		if (q & PTE_PAT == 0) {
			high_pds[hi][hj] = (q | PTE_PCD | PTE_PWT) & ~PTE_PAT;
		};
	};
};

fn build_page_tables(info: *boot::bootinfo) void = {
	const flags = PTE_P | PTE_W | PTE_PS;
	pml4[0] = (&pdpt[0]: uintptr: u64) | PTE_P | PTE_W;
	for (let i = 0u64; i < 4; i += 1) {
		pdpt[i: size] = (&pds[i: size][0]: uintptr: u64) | PTE_P | PTE_W;
		for (let j = 0u64; j < 512; j += 1) {
			pds[i: size][j: size] = ((i * 512 + j) * 0x200000) | flags;
		};
	};

	// High direct map: 64 GiB at 0xFFFF800000000000, NX when available.
	pml4[256] = (&high_pdpt[0]: uintptr: u64) | PTE_P | PTE_W;
	for (let i = 0u64; i < HIGH_PDS_COUNT: u64; i += 1) {
		high_pdpt[i: size] = (&high_pds[i: size][0]: uintptr: u64) | PTE_P | PTE_W;
		for (let j = 0u64; j < 512; j += 1) {
			let fl = flags;
			if (nx_ok) fl |= PTE_NX;
			high_pds[i: size][j: size] = ((i * 512 + j) * 0x200000) | fl;
		};
	};

	// Framebuffer: write-combining and non-executable, in both maps.
	if (info.fb_base != 0 && info.fb_size != 0 && info.fb_base < PHYS_LIMIT) {
		let start = info.fb_base & ~0x1fffff;
		let end = info.fb_base + info.fb_size;
		if (end > PHYS_LIMIT) end = PHYS_LIMIT;
		end = (end + 0x1fffff) & ~0x1fffff;
		for (start < end && start < PHYS_LIMIT) {
			mark_wc(start);
			start += 0x200000;
		};
	};

	// UEFI MMIO regions are uncached (and NX in the low map).
	for (let i = 0z; i < entry_count; i += 1) {
		const e = &entries[i];
		if (e.typ != boot::MMAP_MMIO || e.base >= PHYS_LIMIT) continue;
		const max_pages = (PHYS_LIMIT - e.base) / PAGE_SIZE;
		const pages = if (e.pages > max_pages) max_pages else e.pages;
		let start = e.base & ~0x1fffff;
		let stop = (e.base + pages * PAGE_SIZE + 0x1fffff) & ~0x1fffff;
		if (stop > PHYS_LIMIT) stop = PHYS_LIMIT;
		for (start < stop) {
			mark_uc(start);
			start += 0x200000;
		};
	};

	// Core platform MMIO pages in case firmware does not list them as MMIO.
	mark_uc(0xfec00000); // IOAPIC
	mark_uc(0xfed00000); // HPET
	mark_uc(0xfee00000); // local APIC
};

fn selftest() bool = {
	let ok = true;
	let high_ok = true;
	let high_addr: u64 = 0;
	const had_high = high_free_pages > 0;

	const a = page_alloc();
	if (a == 0) {
		ok = false;
	} else {
		const p = a: *[*]u64;
		for (let i = 0z; i < 512; i += 1) p[i] = 0xa5a5000000000000 ^ (i: u64);
		for (let i = 0z; i < 512; i += 1) {
			if (p[i] != (0xa5a5000000000000 ^ (i: u64))) ok = false;
		};
		if (!page_free(a)) ok = false;
		if (page_free(a)) ok = false; // double free must be refused
		if (page_free(0: uintptr)) ok = false; // reserved page must be refused
		bad_frees = 0;
	};

	if (had_high) {
		const h = page_alloc_high();
		if (h == 0) {
			high_ok = false;
		} else {
			high_addr = virt_to_phys(h: u64);
			const hp = h: *[*]u64;
			for (let i = 0z; i < 512; i += 1) hp[i] = 0x5a5a000000000000 ^ (i: u64);
			for (let i = 0z; i < 512; i += 1) {
				if (hp[i] != (0x5a5a000000000000 ^ (i: u64))) high_ok = false;
			};
			if (!page_free(h)) high_ok = false;
			bad_frees = 0;
		};
	};
	if (!high_ok) ok = false;

	let b: [128]u8 = [0...];
	let n = 0z;
	text::put(b[..], &n, "mem: selftest low frame ");
	text::put(b[..], &n, if (ok) "OK, bad-free rejected" else "FAILED");
	klog::line(as_str(b[..n]));
	if (had_high) {
		n = 0;
		text::put(b[..], &n, "mem: selftest high frame 0x");
		text::hex(b[..], &n, high_addr, 10);
		text::put(b[..], &n, if (high_ok) " OK" else " FAILED");
		klog::line(as_str(b[..n]));
	};
	return ok;
};

export fn page_alloc() uintptr = {
	if (free_pages == 0) return 0;
	const total = PHYS_LIMIT / PAGE_SIZE;
	for (let n = 0u64; n < total; n += 1) {
		const page = (search_hint + n) % total;
		if (page_state(page) == ST_FREE) {
			set_page_state(page, ST_ALLOC);
			free_pages -= 1;
			if (page >= LOW_WINDOW / PAGE_SIZE) high_free_pages -= 1;
			search_hint = (page + 1) % total;
			return phys_to_virt(page * PAGE_SIZE): uintptr;
		};
	};
	return 0;
};

export fn page_alloc_high() uintptr = {
	if (high_free_pages == 0) return 0;
	const first = LOW_WINDOW / PAGE_SIZE;
	const total = PHYS_LIMIT / PAGE_SIZE;
	const span = total - first;
	for (let n = 0u64; n < span; n += 1) {
		const page = first + ((high_hint - first + n) % span);
		if (page_state(page) == ST_FREE) {
			set_page_state(page, ST_ALLOC);
			free_pages -= 1;
			high_free_pages -= 1;
			high_hint = first + ((page - first + 1) % span);
			return phys_to_virt(page * PAGE_SIZE): uintptr;
		};
	};
	return 0;
};

export fn page_free(addr: uintptr) bool = {
	const phys = virt_to_phys(addr: u64);
	const page = phys / PAGE_SIZE;
	if (page >= PHYS_LIMIT / PAGE_SIZE || page_state(page) != ST_ALLOC) {
		bad_frees += 1;
		return false;
	};
	set_page_state(page, ST_FREE);
	free_pages += 1;
	if (page >= LOW_WINDOW / PAGE_SIZE) high_free_pages += 1;
	return true;
};

export fn phys_to_virt(phys: u64) u64 = {
	if (phys < LOW_WINDOW) return phys;
	if (phys < PHYS_LIMIT) return DIRECT_BASE + phys;
	return 0;
};

export fn virt_to_phys(virt: u64) u64 = {
	if (virt < LOW_WINDOW) return virt;
	if (virt >= DIRECT_BASE && virt - DIRECT_BASE < PHYS_LIMIT) return virt - DIRECT_BASE;
	return 0xffffffffffffffff;
};

export fn direct_base() u64 = DIRECT_BASE;
export fn phys_limit() u64 = PHYS_LIMIT;
export fn usable_mib() u64 = usable_bytes / (1024 * 1024);
export fn free_mib() u64 = free_pages * 4 / 1024;
export fn usable_pages() u64 = usable_bytes / PAGE_SIZE;
export fn free_page_count() u64 = free_pages;
export fn free_high_page_count() u64 = high_free_pages;
export fn high_free_mib() u64 = high_free_pages * 4 / 1024;
export fn mmap_count() size = entry_count;
export fn entry(i: size) boot::mmap_entry = entries[i];
export fn kernel_end() u64 = &kernel_end_sym: uintptr: u64;
export fn has_pat() bool = pat_ok;
export fn has_nx() bool = nx_ok;
export fn mmio_uc_page_count() u64 = mmio_uc_pages;
export fn bad_free_count() u64 = bad_frees;
