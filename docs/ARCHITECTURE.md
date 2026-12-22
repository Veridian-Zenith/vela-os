# Vela OS Architecture

This document describes the system that is actually implemented and tested in
this repository. Planned work is marked as planned. For the reasoning and
alternatives behind these choices, see [`RESEARCH.md`](RESEARCH.md).

## 1. Boot chain

```text
UEFI firmware (OVMF or a PC firmware)
  |
  |  reads \EFI\BOOT\BOOTX64.EFI from the FAT ESP
  |  verifies Authenticode signature when Secure Boot is on
  v
BOOTX64.EFI  (boot/loader.c + boot/embed.S, PE32+ EFI application)
  |  .text   ~4 KiB loader code
  |  .rdata  loader strings/tables + embedded kernel.elf (one real PE section)
  |  .data   static buffers (raw memory map 128 KiB, BootInfo, normalized map)
  |
  |  1. locate GOP, query modes, select largest 32-bit RGB/BGRX <= 1920x1080
  |     and >= 800x600 (chosen on OVMF: 1920x1080 BGRX, stride 1920)
  |  2. validate embedded ELF64, require first segment at 0x04000000,
  |     AllocatePages(AllocateAddress, EfiLoaderCode) for the whole memory image
  |  3. copy PT_LOAD segments and zero BSS (heap arena, bitmap, page tables, stacks)
  |  4. GetMemoryMap, normalize up to 1024 entries to {base, pages, type, reserved};
  |     fail with a serial error if the map does not fit
  |  5. find the ACPI RSDP in the UEFI configuration tables, fill BootInfo v2
  |     (including RSDP address and GOP pixel masks), SetWatchdogTimer(0,...),
  |     ExitBootServices(image_handle, map_key)
  |  6. cli; jump to ELF entry with BootInfo pointer in RDI
  v
kernel.elf entry _start (kernel/rt/start.s)
  |  save RDI, set RSP = _kernel_stack_top, call rt.start_hare(bootinfo)
  |  run Hare init array, call @symbol("kmain")(bootinfo)
  v
kmain (kernel/kmain/main.ha)
```

The loader is a single freestanding C file compiled with clang
(`--target=x86_64-unknown-windows -ffreestanding -mno-sse -mno-red-zone`) and
linked with `lld-link` as `/subsystem:efi_application`. There is no libc, no
GNU-EFI and no firmware calls after `ExitBootServices`.

`embed.S` places `build/kernel.elf` into `.rdata` with `.incbin`. Because it is
a real section with raw data in the PE section table, UEFI Authenticode hashes
it as part of the signed image. (Section hashing and post-section overlay
behaviour is discussed in `SECURE-BOOT.md`; we chose not to depend on overlay
handling.)

### BootInfo ABI

The C struct in `boot/loader.c` and the Hare struct in `kernel/boot/boot.ha`
must match byte for byte. Both sides assert/assume 144 bytes:

| Fields | Size |
|---|---|
| `magic` = `0x56454c41424f4f54` ("VELABOOT"), `version` = 2 | 8 + 4 |
| `fb_width`, `fb_height`, `fb_stride`, `fb_format` | 16 |
| `fb_red_mask`, `fb_green_mask`, `fb_blue_mask` | 12 |
| `fb_base`, `fb_size` | 16 |
| `kernel_phys`, `kernel_size` | 16 |
| `mmap_addr`, `mmap_count`, `mmap_entry_size` | 24 |
| `loader_sig` ("VELA"), `runtime_services` | 16 |
| `rsdp_addr` | 8 |
| `reserved[3]` | 24 |

`fb_format` is the UEFI GOP format: 0 = RGBX, 1 = BGRX. Other formats are
rejected by the loader with a serial error. The loader fills the three
`fb_*_mask` fields from the selected GOP mode; the kernel carries them in
BootInfo but `gfx` still derives its packing from `fb_format` because only
RGBX/BGRX are accepted. Each normalized memory-map entry is 24 bytes:
`base: u64`, `pages: u64`, `type: u32`, `reserved: u32`. Raw UEFI types are
collapsed as: conventional (7) and loader/boot-services reclaimable types
(1,2,3,4) -> 1 usable; memory-mapped I/O (11) -> 3 MMIO; everything else -> 2
reserved. `EfiPersistentMemory`, ACPI reclaim, runtime services and reserved
regions remain reserved. The loader caps the normalized map at 1024 entries
and fails with a serial error instead of truncating it; `mem::init` checks the
count again and fails if it is over 1024 or the entry size is not 24. The
loader searches the UEFI configuration table for the ACPI 1.0 RSDP GUID
(`eb9d2d30-2d88-11d3-9a16-0090273fc14d`) and the ACPI 2.0+ RSDP GUID
(`8868e871-e4f1-11d3-bc22-0080c73c8881`) and passes the address as `rsdp_addr`.

The loader keeps `g_boot` and `g_mmap` in its own `.data`/`.bss`, and the kernel
copies the memory map into its own BSS (`kernel/mem/mem.ha`) before doing any
heap allocation or touching loader memory. That ordering is required because
reclaimable loader pages become available after handoff.

## 2. Memory subsystem

### Memory map and frame allocator

`mem::init(info)`:

1. Validates `mmap_entry_size == 24` and copies up to `MAX_MMAP = 1024`
   normalized entries from `info.mmap_addr` into a static BSS array; it fails
   if the map is larger. OVMF supplies about 103 entries at 512 MiB and 106 at
   6 GiB.
2. Initializes a 4 MiB bitmap with two bits per 4 KiB page for a 64 GiB
   window (`0..0x1000000000`), all in the PINNED state (`0x55` bytes). States
   are `ST_FREE = 0`, `ST_PINNED = 1`, `ST_ALLOC = 2`. Usable entries below
   64 GiB become FREE for every page except:
   - the first 1 MiB (`0x0..0x100000`), kept reserved for legacy structures;
   - the kernel memory image `[kernel_phys, kernel_phys + kernel_size)`.
3. Counts `usable_bytes`, `free_pages` and `high_free_pages` (pages at or
   above 4 GiB) for the monitor, shell and self-test.
4. Detects PAT and NX, programs the PAT MSR and EFER.NXE, builds the page
   tables (identity plus direct map), enables CR0.WP, clears CR0.CD/NW, sets
   CR4.PGE and loads CR3.
5. Runs the frame allocator self-test:
   - allocates a low frame, writes and verifies 512 u64 values, frees it,
     and checks that a second free and a free of physical page 0 are refused;
   - when `high_free_pages > 0`, allocates a frame above 4 GiB with
     `page_alloc_high()`, writes and verifies it through the direct map (the
     first 6 GiB run used physical `0x100000000`), converts its address with
     `virt_to_phys`, frees it, and logs the address;
   - returns false if any check fails, so `kmain` halts instead of running on
     a broken allocator.

`page_alloc()` scans a moving hint over the whole 64 GiB window and marks a
free page ALLOC. `page_alloc_high()` scans only pages at or above 4 GiB.
`page_free()` accepts only ALLOC pages; freeing a pinned, reserved,
out-of-range or already-free page increments `bad_frees` and returns false.
Both allocators return virtual addresses through `mem::phys_to_virt()`
(identity below 4 GiB, direct map above), and `virt_to_phys()` reverses that.
The `memtest` shell command exercises 16 pages, the bad-free checks, and a
high frame when present.

### Page tables

`kernel/mem/pagetables.s` reserves six zero-initialized structures in BSS:
`k_pml4` (one 4 KiB page), `k_pdpt` (one page), `k_pds` (four pages, 16 KiB),
`k_high_pdpt` (one page) and `k_high_pds` (64 pages, 256 KiB).

- `pml4[0]` -> `k_pdpt`; `pdpt[0..3]` -> `k_pds[0..3]`; each of the 4 x 512
  PDEs maps one 2 MiB page with `P|W|PS`: identity map of physical
  `0x0..0xffffffff`.
- `pml4[256]` -> `k_high_pdpt`; `high_pdpt[0..63]` -> `k_high_pds[0..63]`;
  each of the 64 x 512 PDEs maps one 2 MiB page with `P|W|PS` and, when NX is
  available, `XD`: a 64 GiB direct map of physical `0..0x1000000000` at
  virtual `0xFFFF800000000000`. PML4 index 256 covers that base address.
- Framebuffer: for `fb_base < 64 GiB`, every 2 MiB page overlapping
  `[fb_base, fb_base + fb_size)` gets the 2 MiB PAT bit (bit 12) in both maps
  where it is in range; low-map framebuffer PDEs also get XD when NX is
  available, and high-map PDEs are already NX. `gfx::init` translates
  `fb_base` with `mem::phys_to_virt()`, so a framebuffer above 4 GiB is used
  through the direct map.
- MMIO: every UEFI MMIO descriptor below 64 GiB is marked UC (PCD+PWT, PAT
  clear) with NX in the low map, except that framebuffer WC pages keep
  priority. The IOAPIC (`0xfec00000`), HPET (`0xfed00000`) and LAPIC
  (`0xfee00000`) pages are marked UC explicitly even if firmware does not
  list them as MMIO; the IOAPIC and HPET share one 2 MiB PDE.
- The PAT MSR is programmed as octets `[WB, WC, UC-, UC, WC, WT, UC-, UC]`:

```text
IA32_PAT (0x277) = 0x0007040100070106
entry 0 = 0x06 WB, 1 = 0x01 WC, 2 = 0x07 UC-, 3 = 0x00 UC,
entry 4 = 0x01 WC, 5 = 0x04 WT, 6 = 0x07 UC-, 7 = 0x00 UC
```

For a 2 MiB PDE, the PAT index is `4*PAT + 2*PCD + PWT`, so PAT bit 1 selects
entry 4 (WC), while PCD+PWT with PAT clear selects entry 3 (UC). Normal RAM
PDEs clear PAT/PCD/PWT and select entry 0 (WB). CPUID leaf 1 EDX bit 16
checks PAT; CPUID leaf `0x80000001` EDX bit 20 checks NX. If NX is present,
EFER.NXE is set before loading CR3. The high direct map, the framebuffer PDEs
and UC MMIO low-map PDEs are NX; kernel text, data, heap and stack remain
executable in the coarse 2 MiB identity map.

At 1920x1080 the framebuffer is 4 x 2 MiB pages (`fb-wc-pages=4`); at
1600x900 it is 3 (`fb-wc-pages=3`). The normal OVMF log shows
`cr3=0x0000000004432000 pat=1 nx=1 fb-wc-pages=4 mmio-uc-pages=4`; the
Secure Boot run shows `mmio-uc-pages=2` because its UEFI map lists fewer MMIO
entries (the core IOAPIC/HPET and LAPIC PDEs are still marked). The CR3 value
is inside the kernel image, confirming our tables are active.

Limits of the current memory design:

- Only the first 64 GiB of physical memory are managed and mapped; RAM or
  framebuffers above 64 GiB are ignored/rejected.
- One static 4 MiB bitmap; no NUMA, memory hotplug or zones.
- 2 MiB pages only; no 4 KiB split mappings for guard pages or fine W^X yet.
- No KASLR; the kernel is linked at a fixed physical address.
- The kernel heap is a fixed 24 MiB BSS arena, not backed by the frame
  allocator. This is deliberate for bring-up: `rt.malloc` works before any
  virtual memory manager exists. Large allocations (backbuffer, wallpaper,
  benchmark buffers) come from it; exhausting it triggers the Hare runtime
  abort on COM1.
- `mem::page_alloc` and `page_alloc_high` are tested by the boot self-test and
  `memtest`; the main desktop does not yet use frames for drivers or user
data.

### Hare runtime and heap

`kernel/rt/` contains:

- `start.s`: `_start`, stack switch, early COM1 helpers, halt loop.
- `start.ha`: runs `.data.hare_init_array` entries, calls `kmain`, provides
  `rt.abort` diagnostics over COM1.
- `hare.sc`: links at `0x04000000`, places `_start` first, defines
  `_heap_start/_heap_end` (24 MiB) and a 64 KiB stack, discards debug/comment
  sections from the load view.
- `alloc.ha`: `pagealloc/pagefree` hooks that carve 4 KiB-aligned chunks from
  the BSS arena and never unmap them.
- Unmodified upstream Hare runtime sources copied from the local toolchain:
  `malloc.ha`, `heap.ha`, `ensure.ha`, `memfunc_ptr.ha`, `memcpy.ha`,
  `memmove.ha`, `memset.ha`, `strcmp.ha`.

The heap arena is zeroed by the loader as part of BSS. `alloc([0u32...], n)!`
uses the upstream allocator, which takes pages from the arena.

## 3. CPU, interrupts and time

### GDT, TSS and IDT

`kernel/cpu/cpu.ha` defines a five-slot GDT:

- null;
- kernel code `0x00af9a000000ffff` (P=1, DPL=0, S=1, type=0x9A, L=1, G=1);
- kernel data `0x00cf92000000ffff` (P=1, DPL=0, S=1, type=0x92, D/B=1, G=1);
- a 64-bit available TSS descriptor in slots 3 and 4 (selector `0x18`, type
  `0x89`, limit 103) whose base is the packed 104-byte TSS in BSS.

`lgdt` is followed by a far return to reload CS, DS/ES/SS/FS/GS are reloaded
with selector `0x10`, and `ltr(0x18)` loads the task register. The `cpu`
command reads TR with `str` (observed `0x0018` in QEMU).

The TSS has zero RSP0/RSP1/RSP2 (there is no ring transition) and IST1, IST2
and IST3 pointing to the top of three 8 KiB stacks in `kernel/cpu/tss.s`. The
IDT maps NMI (vector 2) to IST2, #DF (vector 8) to IST1 and #MC (vector 18) to
IST3, so a double fault, NMI or machine check gets a fresh stack instead of
triple-faulting on a broken one.

The IDT has 256 64-bit interrupt gates (flags `0x8e`, selector `0x08`).
Vectors 0-48 have individual stubs in `kernel/cpu/isr.s` (including the timer
vector 48); vectors 49-255 use the default stub. Error-code exceptions (8,
10-14, 17, 21, 29, 30) push their hardware error code; the others push a
synthetic zero. The common stub saves all 15 general registers, aligns RSP to
16 bytes, calls `cpu.isr_dispatch(vec, err, frame)`, restores registers and
executes `iretq`.

`cpu.isr_dispatch` routes vector 48 to `dev::on_irq(0)` plus LAPIC EOI, and
vectors 32-47 to `dev::on_irq(vec - 32)`. When the IOAPIC is active it sends
LAPIC EOI only; otherwise it skips spurious PIC IRQ7/IRQ15 without EOI and
sends PIC EOI for real IRQs. LAPIC EOI is also sent for IRQ vectors when the
APIC is active without an IOAPIC. Every other vector enters the exception
panic path.

### Exception panic and log ring

`cpu.panic_report` writes through `klog::line`, so each line goes to COM1 and
into the 96-line ring (96 bytes per line). It logs the named exception with
vector and error code, RIP/CS/RFLAGS/RSP, CR2/CR3, four groups of general
registers, and for #PF a decode of the error bits (protection vs not-present,
write vs read, user, reserved-bit, instruction-fetch). Then, when `gfx::ready()`
is true, it draws a full-screen KERNEL PANIC page on the framebuffer: title,
exception line, RIP/CS/RFLAGS, RSP/CR2/CR3, 15 registers in four columns (two
below 1000 px wide), the last eight kernel log lines and a halt footer, then
presents it and halts forever. There is no stack unwinding, no recovery and no
way to continue except reset.

The `fault` shell command triggers deliberate faults through
`x86::debug_fault`: no argument executes `ud2` (#UD), `pf` writes to the
unmapped address `0x0000700000000000` (#PF), and `div` divides by zero (#DE).
The #UD and #PF paths were tested; see the verification log.

`dmesg` prints the last 12 ring lines to the terminal. The ring survives from
early boot, so it also holds loader-independent boot messages during a panic.

### ACPI and platform timers

`kernel/acpi/acpi.ha` (called after `mem::init`, before the capability
registration, `gfx`, `cpu` and `dev`) parses the tables needed by the kernel,
following ACPI 6.6:

- **RSDP**: uses the `rsdp_addr` hint from the loader when the `RSD PTR `
signature and both checksums (20 bytes, and for revision >= 2 the full
extended length) are valid; otherwise it scans the EBDA pointer at `0x40e`
(first 1 KiB) and `0xe0000..0xfffff` in 16-byte steps. An invalid hint falls
back to the scan.
- **RSDT/XSDT**: uses the XSDT when the RSDP revision is >= 2 and its length
and checksum are valid, otherwise the RSDT. It walks up to 64 entries and
validates each table length (36..1 MiB) and checksum before parsing.
- **FADT** (`FACP`): Preferred PM profile at 45, PM1a/PM1b control block at
64/68, century index at 108, flags at 112; when bit 10 (`RESET_REG_SUP`) is
set and the table is at least 129 bytes, the reset GAS space at 116, address
at 120 and value at 128. These offsets match ACPI 6.6 Table 5.9 and Linux
`include/acpi/actbl.h`.
- **MADT** (`APIC`): LAPIC address at 36, flags at 40, then entries: type 0
processor count, type 1 IOAPIC address/GSI (up to 8), type 2 interrupt source
override (up to 16; source, GSI, flags), type 5 LAPIC address override. If no
LAPIC address is found, `0xfee00000` is used.
- **HPET** (`HPET`): base address at 44; reads the capability register through
  the direct map to log the period in femtoseconds (10000000 fs = 100 MHz on
  OVMF) and timer count (3). The HPET is parsed and logged only, not used as a
  timer.

`shutdown()` writes `0x2000` (SLP_TYP 0, SLP_EN) to PM1a control and, when
present, PM1b control. It prefers the extended X_PM1a_CNT_BLK/X_PM1b_CNT_BLK
GAS blocks when present and usable (System Memory or System I/O), and falls
back to the legacy 32-bit FADT port fields. This is the QEMU/Bochs S5
encoding; the DSDT `\_S5` package is not parsed, so other firmware may ignore
the write. `reset()` writes the FADT reset value to the reset register for
address space 1 (System I/O, 8-bit `outb`) or space 0 (System Memory, mapped
through `phys_to_virt`) and logs only after a supported write; PCI
configuration space reset (space 2) is not handled. `reboot` tries
`acpi::reset()` and then falls back to the 8042 controller pulse. No power
button, sleep, lid, battery, EC or AML path exists.

### LAPIC, IOAPIC and fallback

`kernel/cpu/apic.ha` runs from `cpu::init()`:

- Checks CPUID leaf 1 EDX bit 9 (APIC) and a parsed MADT; otherwise it returns
  false and `cpu::init` logs `cpu: APIC unavailable; using 8259 PIC and PIT`.
- Uses the MADT LAPIC address, unless the APIC_BASE MSR has a non-zero base
  (bits 31..12), which then wins; sets bit 11 (enable) if clear. Enables the
  xAPIC through SVR (`0x1ff`: enable bit 8 set, spurious vector 0xFF), masks
  LINT0, LINT1, error and timer LVTs, and reads the ID register; `0xffffffff`
  is treated as a dead LAPIC. No x2APIC mode is entered.
- Calibrates the LAPIC timer against PIT channel 2: mode 0, divisor 59659
  (50 ms at 1.193182 MHz), LAPIC divide-by-16, one-shot init `0xffffffff`,
  waits for the PIT output (port `0x61` bit 5) with a bounded spin, and
  computes ticks per millisecond. If the elapsed count is zero, invalid or
  outside 100..0x3fffffff, it disables the LAPIC (writes SVR `0` to clear the
  software-enable bit and spurious vector, then clears APIC_BASE enable) and
  returns false.
- Programs periodic mode on vector 48 with `ticks_per_ms` as the initial
  count, giving 1 kHz. Vector 48's handler calls `dev::on_irq(0)` and sends
  the LAPIC EOI. PIT channel 0 is still programmed at 1 kHz by `dev::init` as
  the calibration reference, but when the LAPIC timer is active the 8259 IRQ0
  is not unmasked.
- If MADT lists an IOAPIC, takes the first one (up to 8 are recorded), reads
  its version and maximum redirection entry, masks every redirection entry,
  then routes ISA IRQ1 to vector 33 and IRQ12 to vector 44 using the MADT
  interrupt source override (subtracting the IOAPIC's MADT GSI base for the
  redirection index, and applying active-low and level-triggered flags when
  the override says so). `dev::set_apic_mode(true, true)` tells `dev::init`
  not to unmask the 8259; the 8259 stays fully masked. Only a single IOAPIC,
  ISA IRQs 1 and 12, no MSI/MSI-X and no IRQ sharing are supported.
- If no IOAPIC is available or routing fails, the LAPIC timer still runs and
  LINT0 is set to ExtINT (`0x700`), so the 8259 delivers IRQ1/IRQ12 through
  the LAPIC; `dev::init` unmasks IRQ1, IRQ2 and IRQ12 on the 8259.
- If the LAPIC is missing or calibration fails, the kernel uses the 8259 PIC
  and PIT exactly as a non-ACPI machine: `dev::init` unmasks IRQ0, IRQ1,
  IRQ2 and IRQ12.

The 8259 pair is remapped to vectors 32-39 (master) and 40-47 (slave), all
IRQs masked at init, with `dev::init()` unmasking only the lines that still
belong to the 8259. PIT channel 0 is programmed with command `0x36` and
divisor 1193, about 1000.15 Hz, for the fallback timer and as the calibration
reference. `dev::ticks_ms()` returns the tick counter incremented by the timer
IRQ handler; the UI uses it for the 250 ms redisplay, 500 ms cursor blink and
1000 ms FPS sampling; `uptime` and the monitor use ticks; `date` and the top
bar use the CMOS RTC. `uptime` prints `ms at 1 kHz` because both timer paths
tick at 1 kHz.

No x2APIC, TSC-deadline timer, HPET timer mode, MSI/MSI-X, SMP startup or
affinity exists. TSC (`rdtsc`) is used only for cycle counts in `bench`;
CPUID leaf `0x80000007` EDX bit 8 (invariant TSC) is reported by `cpu` but not
required by any code.

### Interrupt safety

Interrupt gates clear IF on entry; the CPU does not preempt the single kernel
execution context except at those gates. The main loop runs with IF=1 and uses
`hlt` to wait for the next interrupt (timer at 1 kHz). The input queue takes a
short `cli`/`sti` window on pop; queue pushes happen in IRQ context.

## 4. Device service (`kernel/dev`)

### PS/2 controller, keyboard and mouse

`dev::init()` runs with interrupts disabled:

1. Disable both ports (`0xAD`, `0xA7`), flush up to 64 bytes.
2. Read the controller configuration byte (`0x20` to port `0x64`).
3. Set bits 0 and 1 (IRQ1 and IRQ12 enable), set bit 6 (set-1 translation),
   clear bits 4 and 5 (enable both clocks), and write it back with `0x60`.
4. Enable keyboard and auxiliary ports (`0xAE`, `0xA8`).
5. Send `0xF4` (enable scanning) to the keyboard and consume its ACK.
6. Send `0xF6` (defaults) then `0xF4` (enable reporting) to the mouse with
   `0xD4` prefix commands, retrying up to three times.

A subtle bring-up bug is worth recording: the first version sent `0xF4` without
draining the ACK and then read the controller config byte. It read `0xFA` (the
ACK) instead of the real configuration byte and wrote back a byte with bit 0
(IRQ1 enable) clear, so the timer and desktop worked but no key ever arrived.
The fix drains ACKs and sets the configuration bits explicitly. A second
detail: `dev::on_irq(1 or 12)` drains all pending bytes and routes each byte by
the status bit 5 (AUX data), so either vector can service a burst safely.

Keyboard handling:

- Scancode set 1 after translation; `0xE0` prefix marks extended keys.
- Shift make/release (`0x2A`, `0x36`) tracked; Caps Lock (`0x3A`) toggles.
- US layout for letters, digits and punctuation; Enter, Space, Tab, Backspace,
  Esc and arrows are mapped to events. Other keys are ignored.
- Events are queued as `{kind=EV_KEY, a=ASCII, b=special_code}`.
- There is no keymap selection, AltGr, dead keys, Unicode input, key repeat
  (the PS/2 typematic rate is the firmware/QEMU default) or LED control.

Mouse handling:

- 3-byte standard PS/2 packets. Byte 0 must have bit 3 set; bytes are
  resynchronised by dropping out-of-place first bytes. Overflow packets
  (`0xC0` set) are dropped.
- X/Y deltas are sign-extended. Screen delta is `dx*2, -dy*2`; PS/2 Y is
  positive up and the factor 2 is kept for the 1600x900 and 1920x1080
  desktops. Wheel/4th/5th button packets (Intellimouse 4-byte) are not
  negotiated.
- Left button edge pushes `EV_MOUSE_BUTTON`; right button edge is decoded but
  the UI ignores it.

### Event queue

`kernel/dev/queue.ha` holds a 256-entry ring of `event { kind: u32, a: i32,
b: i32, c: i32 }` with drop counting. `poll_event` returns false when empty;
the UI drains it in a loop before sleeping. The queue is filled from IRQs.

### CMOS clock

`cmos_read(reg)` writes the index to port `0x70` (with an I/O wait) and reads
`0x71`. `snapshot()` waits for the update-in-progress bit (reg A bit 7) to
clear, reads seconds, minutes, hours, day, month, year and status B, waits
again and retries up to four times until the seconds value is stable and
status B bit 7 (SET) is clear; a final plain read avoids returning zeros on a
stuck RTC. Register B bit 2 selects binary vs BCD; bit 1 selects 24-hour vs
12-hour mode (both BCD and binary 12-hour values convert with the PM bit). The
century byte comes from the FADT century index when ACPI supplies one,
otherwise CMOS index `0x32`; values 19..99 are accepted and the fallback is
2000 + year. Results are returned as `(hour, min, sec)` and
`(day, month, year)`. The date is treated as UTC in the shell (`date` prints
`UTC (CMOS)`); there is no timezone database, DST rule, leap-second policy or
NTP.

## 5. Capability registry

`kernel/caps/caps.ha` keeps a table of up to 16 modules. Each entry stores
`used`, `name`, `version`, `rights`, `calls` and `denied`. Rights bits are:

```text
SERIAL  0x001   GFX     0x002   INPUT   0x004   TIMER   0x008
MEMORY  0x010   FS      0x020   UI      0x040   SHELL   0x080
IRQ     0x100   ALL     (1<<9)-1
```

Modules registered at boot:

| Handle | Name | Version | Rights |
|---|---|---|---|
| 1 | `kernel` | 0.1 | `ALL` |
| 2 | `mem` | 0.1 | `MEMORY` |
| 3 | `gfx` | 0.1 | `GFX` |
| 4 | `cpu` | 0.1 | `IRQ | SERIAL` |
| 5 | `dev` | 0.1 | `INPUT | TIMER | IRQ` |
| 6 | `fs` | 0.1 | `FS` |
| 7 | `shell` | 0.1 | `SHELL | FS | MEMORY | TIMER | GFX | INPUT` |
| 8 | `ui` | 0.1 | `UI | GFX | INPUT | TIMER | SHELL` |

`caps::check(handle, right)` rejects invalid handles and missing rights,
increments `denied` on refusal and `calls` on success. Current service checks:

- `gfx::init(info, handle)` requires `CAP_GFX`.
- `fs::init(handle)` requires `CAP_FS`; `fs::get` checks `CAP_FS` on every
  retrieval (so the `calls` counter reflects reads).
- `shell::init(handle)` requires `CAP_SHELL`.
- `ui::init(handle)` requires `UI`, `GFX`, `INPUT` and `TIMER`.

The monitor and `caps` command show module count, call total, deny total and
per-module rights. The `modules` command shows the short list.

**Important honesty:** in a single address space every module is linked into
the same privilege level and page tables. A capability handle does not stop
malicious linked code from calling any function or writing any address. It is
a module-boundary API contract and accounting mechanism. Real isolation would
need hardware domains (ring 3/paging, EPT/VM, CHERI, etc.) which this project
deliberately does not use. The protection mechanisms that do apply against
accidental bugs are Hare's bounds checks, non-null pointers, tagged unions and
explicit casts, plus page write-protect/NX. Hare's runtime is not formally
verified; bugs in unsafe code or assembly are still possible.

Planned capability work: per-resource handles (not just module rights), a
single entry point per service that validates arguments, audit ring buffer,
and a capability manifest embedded in the signed loader image.

## 6. Filesystem service

`kernel/fs/fs.ha` is a read-only in-memory "ramfs" of five statically linked
strings: `README`, `DESIGN`, `MOTD`, `VERSION`, `LICENSE`. Each file has
`name`, `kind` and `content`. `find` is case-insensitive ASCII; `size_of`
returns the byte length. Contents are single string literals in `.rodata`.
There is no block layer, no write path, no directories, no permissions and no
persistence across reboot. The Files window and `cat` both read through
`fs::get`, which checks `CAP_FS`.

## 7. Graphics service (`kernel/gfx`)

`gfx::init(info, token)`:

- Requires `CAP_GFX`; rejects formats above 1 (only RGBX/BGRX), dimensions
  that are non-positive or above 8192, stride below width or above 16384, and
  a framebuffer range that is zero, above 64 GiB or wraps the limit.
- Translates `fb_base` through `mem::phys_to_virt()`; below 4 GiB this is the
  identity address, above 4 GiB it is `0xFFFF800000000000 + fb_base` from the
  direct map. `fb_virt()` returns that address.
- Allocates `back` (`[]u32`, width*height) through the Hare heap. For
  1920x1080 this is 8,294,400 bytes; for 1600x900 it is 5,760,000 bytes.
- Keeps the global `screen` canvas with the hardware pixel format, width,
  height, slice and clip rectangle. `gfx::ready()` is true once the backbuffer
  exists; the panic path uses it to decide whether it can draw.

Pixel values in the backbuffer and wallpaper are stored in the **hardware's
native 32-bit layout** (BGRX for `fb_format == 1`, RGBX for 0), so presenting
is a straight copy with no per-pixel conversion. `rgb(0xRRGGBB)` converts a
canonical colour once; `pack(r,g,b)` converts components; alpha blending reads
components according to `fb_format`, blends and repacks.

Primitives:

- clip rectangle on the canvas; `set_clip` replaces the current clip with a new rectangle clamped to the canvas, and `canvas_reset` restores the full-canvas clip.
- `fill_rect`, `fill_rect_alpha` (integer 255-based blend).
- `isqrt` (integer Newton), `corner_inset` for rounded corners.
- `fill_round_rect`, `fill_round_rect_alpha`, `fill_circle`.
- `draw_text` / `text_width` and `draw_text_tracked` / `text_width_tracked`
  using `font` (`[95][8]u8`, ASCII 32..126, public-domain font8x8); clipping
  is applied per pixel; newlines reset x; tracked text adds fixed letter
  spacing for the uppercase labels.
- `present_rect` copies each row with `rt.memcpy` to the framebuffer at
  `fb_stride`; `present_all` does the full width and increments `frames`.
- `presented_bytes` accumulates bytes copied for diagnostics.

Damage-rect presentation in practice:

- **Cursor-only movement**: the UI saved the 14x20 backbuffer region under the
  cursor before drawing it. On a move it restores that background, presents the
  old cursor rectangle (18x24), draws the cursor at the new position after
  saving the new background, and presents the new 18x24 rectangle. Only two
  small rectangles cross into the framebuffer. No full window recomposition is
  needed for pointer motion.
- **Input/focus/typing/timer**: the UI does a full composition. It copies the
  cached wallpaper into the backbuffer with one `memcpy` (8.29 MB at
  1920x1080, 5.76 MB at 1600x900), draws the top bar, every open window and
  the dock, redraws the cursor, and calls `present_all`. This is not a general
  damage-tracking compositor; only the cursor path is incremental. Window
  dragging and resizing recompose fully on mouse-move batches. A hover change
  over the dock or window controls also triggers one full recompose.
- Idle redraw happens every 250 ms because the clock and monitor values are
  refreshed on that cadence; FPS sampling happens every 1 s.

Why not use the full screen as a blit with GPU? The firmware GOP gives only a
linear framebuffer and a Blt function we do not use. All composition is CPU
side. Planned work: region-based damage tracking for window updates, partial
wallpaper redraw, and later hardware acceleration through a native GPU path.

## 8. Desktop UI (`kernel/ui`)

### Visual language

The desktop uses the Veridian Zenith forge theme: warm void black, amber
(`#FFB347`), ember red (`#D72638`) and gold (`#FFD700`) on near-black warm
panels, thin amber-brown hairlines, letterspaced uppercase labels with
`FIG. nn` indices, and small amber highlights. All colours pass through
`gfx::rgb`, so the layout is identical in RGBX and BGRX modes.

### Layout and state

A window is stored as
`{x, y, w, h, rx, ry, rw, rh, open, minimized, maximized}`; the `r*` fields
keep the restored geometry for maximise toggling. `z[3]` is the back-to-front
order `[2, 1, 0]` (files, monitor, terminal) so the terminal starts focused.
The loader picks 1920x1080 on OVMF; the UI lays out from actual `W`/`H`:

- Top bar: 40 px tall.
- 1920x1080: terminal `x=230, y=140, 880x740`; monitor
  `x=1190, y=140, 500x368`; files `x=1190, y=526, 500x354`; dock 260x64
  centered at `y=1000`.
- 1600x900: terminal `x=103, y=68, 848x704`; monitor
  `x=1017, y=68, 480x366`; files `x=1017, y=452, 480x320`; dock at `y=820`.
- Width below 1366 px or height below 720 px falls back to a single-column
  overlapping cascade (terminal in front). That fallback is not visually
  checked.

The side-by-side layout formula: terminal width is 52% of W clamped to
848..880; right column width is 30% of W clamped to 340..500; the gap is W/24
clamped to 24..120; the block is centered horizontally. Vertically the
terminal height is the free height minus 24 px clamped to 300..740 px; when
more than 24 px of height is left over the block is centered with a 12 px
upward offset. The monitor takes 52% of that height (capped at 368 px) and
the files window takes the rest below an 18 px gap.

The wallpaper is built once into a heap slice at boot and copied into the
backbuffer on full recomposition. It is a warm-black field (`#050403`) with:
two radial blooms (amber top-right, ember red bottom-left), a blueprint grid
of 1 px amber-tinted lines every 28 px with stronger lines every 112 px (in
the spirit of the reference site's blueprint substrate), and eight faint
elder-mark runes (Tiwaz, Algiz, Fehu, Gebo, Sowilo) drawn from small 8x7
bitmaps at 2x or 3x with alpha blending. At 1920x1080 the backbuffer and
wallpaper are 8,294,400 bytes each, about 15.8 MiB (16.6 MB) of the 24 MiB
heap arena; the monitor reports 16,208 KiB used at idle (29 MiB of 505 MiB
RAM reported used in the 512 MiB OVMF machine).

### Top bar

Opaque warm-black bar (`#070504`) with a hairline and a short amber rule at
the center of its bottom edge. Left: amber rounded tile with a dark "V" and
the tracked "VELA" wordmark plus "OS 0.1". Center (when W >= 1080): an
amber-hairline pill with a pulsing dot and "HARE + QBE / SINGLE ADDRESS
SPACE". Right: tracked date ("22 DEC 2026"), a pulsing amber dot and a 2x
24-hour clock from the CMOS RTC. The clock is refreshed by the 250 ms redraw,
not by wall-clock drift compensation. The bar is not interactive yet.

### Windows

`draw_window(idx, focused, now)` draws:

- layered shadow strips below and right of the frame and a thin amber glow
  above the focused frame (cheap alpha strips, not a full blur);
- rounded outer border (focused bronze-amber `0x8F6026`, unfocused
  `0x2B1E11`) and warm-black body;
- title bar (`#100B07` when focused) with an amber top rule on the focused
  window, tracked 2x title (`TERMINAL / VELA`, `SYSTEM MONITOR`,
  `FILES / RAMFS`) and a right-aligned tracked figure label (`FIG. 01 /
  SHELL`, etc.) when the window is at least 520 px wide;
- three circular dots: close (red `0xD72638`), minimise (amber `0xFFB347`) and
  maximise (gold `0xFFD700`). Hovering any dot reveals the `x`, `-` and
  square glyphs on all three and draws a brighter ring on the hovered dot;
- an inner 1 px framed content panel holding the terminal, monitor or files
  view;
- on non-maximised windows, a three-step diagonal resize grip in the
  bottom-right corner that turns amber on hover.

Hit testing walks z-order from front to back. A title-bar click checks the
three controls first (9 px radius): close clears `open`, minimise clears
`open` and sets `minimized`, maximise toggles a work area inset 12 px from
the sides, 10 px below the top bar and stopping above the dock. Any other
title-bar click focuses the window, records the click time, and either starts
a drag (`drag_win`, `drag_dx/dy`) or, for a second click within 450 ms on the
same window (including a maximised one), toggles maximise. Maximised windows
are not draggable. Dragging clamps the title bar between at least 140 px
visible horizontally and between the top bar and `H - 60` vertically.

Body clicks focus the window; a click in the 22x22 px bottom-right corner of a
non-maximised window starts a resize drag. Resizing has a 400x300 minimum and
stops at the right/bottom screen edge; it clears the maximised flag. Files
clicks hit-test the file rows using the same geometry as `draw_files`.

### Monitor window

Two stat tiles at the top show UPTIME (from the 1 kHz timer tick counter,
LAPIC or PIT) and FRAMES / SEC
(composed frames in the last ~1 s, not a display refresh rate; labelled
"COMPOSITOR"). Below are two meters: KERNEL HEAP used/total (from
`rt.heap_arena_*`) and PHYSICAL RAM used/usable (from `mem`). Each meter is a
rounded dark track, an amber fill and a pale 6 px tip. A two-column spec block
shows DISPLAY (`1920x1080 BGRX`, stride, 32-bit) and PAGING (`4-LEVEL NX ON`,
`PAT WC  CR3 ...` using `mem::has_pat/has_nx` and `x86::rdcr3`). Then
CAPABILITIES shows module/call/denied counts left-aligned and the shell
command count right-aligned. At the bottom a 32-sample frame-rate graph
(newest sample on the right, amber bars with a pale newest bar, scaled so
16 fps fills the graph) sits above a baseline and a faint midpoint guide.
The graph grows with the window height; content is clipped to the inner
panel.

### Files window

Left pane: a tracked "RAMFS" label with the file count, a vertical hairline,
and file rows (selected row: dark amber fill, 2 px amber bar, amber dot,
amber-pale text; others: faint dot and warm text). Right pane: selected file
name in tracked 2x amber-pale, a `bytes / kind / read-only` line, a hairline
and the word-wrapped content. `draw_wrapped` breaks on explicit newlines and
prefers breaking at the last space within a 64-byte line buffer, trimming one
leading space on the continuation; it clips by maximum lines and keeps at
most 60 columns so long previews stay readable when the window is wide.
Clicking a row updates `files_selected`. There is no scrolling; all five
files fit at the checked sizes.

### Dock and cursor

The dock is a floating 260x64 px warm-black rounded panel (`#0B0806`) with a
bronze hairline, amber top highlight, stacked alpha shadow and a vertical
separator before the power button. Four 42x42 px rounded tiles are drawn from
primitives in warm ink: terminal `>_`, monitor bars, folder and power symbol.
Hovering a tile lifts it to a hot black-amber fill and amber border (the power
tile uses ember red instead) and shows a tracked tooltip above the dock
("TERMINAL", "MONITOR", "FILES", "POWER"). The focused window's tile has an
amber border and amber icon; running state is shown below the tiles as an
amber bar for the focused window, a small dot for other open windows, and a
hollow dot for a minimised window. Clicking an app icon opens, restores or
focuses that window; clicking power calls `acpi::reset()` and falls back to
`x86::reboot()`. The dock stays above windows, including maximised ones.

The cursor is a 12x18 bit pattern (warm white fill with a 1 px dark shadow)
drawn on top of the backbuffer. `cursor_draw` saves the 14x20 background
under it; `cursor_erase` restores exactly those pixels. `cursor_bitmap` rows
are the arrow triangle followed by its tail. Cursor position is clamped to
`0..W-1`, `0..H-1`. Plain pointer motion only moves the cursor rectangles;
if the hover target changes (dock item, window control or resize grip), one
full recomposition also runs.

### Event loop

`ui::run()` is an infinite loop with interrupts enabled except inside queue
pop:

1. Drain all pending events.
   - Key event: only when the terminal is focused and open,
     `shell::handle_key` updates input lines/history; changed => full
     recompose.
   - Mouse move: add deltas, clamp; if dragging a window, move it (clamped)
     and recompose; if resizing a window, update its size (clamped) and
     recompose; otherwise `move_cursor` presents only the two cursor rects
     and schedules a recompose if the hover key changed.
   - Left button down: hit-test dock, then windows, update
     focus/drag/resize/selected file/window controls; recompose. Left button
     up: end drag and resize.
2. If state changed or 250 ms passed since last full render, `render_full()`
   and increment the frame counter.
3. Every 1 s, record `fps` in the 32-entry ring.
4. `hlt` until the next interrupt (timer at ~1 kHz ensures the loop wakes at
   least every millisecond).

`FRAMES / SEC` is therefore the number of full compositions per second; idle
is about 4 (250 ms refresh), typing and dragging increase it.

## 9. Terminal (`kernel/shell`)

The terminal keeps a 40-line scrollback buffer of 50-byte lines and 8 command
history entries of up to 50 bytes. Input length is capped at 72 bytes.
`add_line` splits on newlines and wraps at 50 columns, shifting the scrollback
up by memmove when full. The window renders the last rows at 2x font scale
(16 px glyphs, 20 px line height), draws the prompt `vela>` and echoed
`vela> ` lines with an amber prompt and pale input text, and outlines output
in warm tan. When the terminal has focus its block cursor blinks on a 500 ms
phase from the timer tick counter; when another window is focused it shows a thin amber
caret that does not blink, and key presses do not reach the terminal.

Keys: printable ASCII 32..126 inserts, Backspace removes, Esc clears the input
line, Tab (`KEY_TAB`) inserts two spaces, Enter executes, and Up/Down walk the
8-entry ring history from newest to oldest. Consecutive duplicate commands are
suppressed; when full, the ring overwrites the oldest entry and advances
`hist_start`. Tab is insertion only, not command completion. `reboot` and
`shutdown` were exercised on the final ISO (see the verification log).

Commands are executed by `run_command` after trimming and splitting on the
first space. Implemented commands:

| Command | Behaviour |
|---|---|
| `help` | lists command names |
| `about` | short design summary and limits |
| `version` | OS/kernel/toolchain versions |
| `fetch` | compact system information block |
| `mem` | usable/free RAM, mmap entries, heap arena use, paging, PAT, NX, kernel end, 64 GiB direct map/high free, MMIO UC pages |
| `uptime` | timer milliseconds and seconds (1 kHz, LAPIC or PIT) |
| `date` | CMOS date/time printed as UTC |
| `ls` | ramfs files with byte sizes and kind |
| `cat <name>` | prints a file; case-insensitive name lookup |
| `caps` | per-module rights/calls/denied plus totals |
| `modules` | short module/version list plus totals |
| `bench` | allocates two 1 MiB buffers, fills them, ping-pongs 32 copies (32 MiB total) between them, measures PIT ms and `rdtsc` cycles, prints ms, MiB/s and cycles/byte with two decimals, frees buffers |
| `memtest` | allocates 16 frames with `mem::page_alloc`, writes/verifies a per-page u64 pattern over all 4 KiB, frees them; checks that a double free and freeing page 0 are refused; when RAM above 4 GiB exists, allocates a high frame through `page_alloc_high`, verifies it through the direct map and prints its physical address |
| `cpu` | CPUID vendor/brand/family/model/stepping/threads, feature tokens (TSC, APIC, PAT, SSE, SSE2, x2APIC, AVX, NX, LM, invariant TSC), timer and IRQ mode, TSS task register (`str`) |
| `acpi` | RSDP revision, XSDT/RSDT and table count, FADT PM1a and reset register, MADT CPU/IOAPIC counts and addresses, HPET base/period/timers, active IRQ mode |
| `dmesg` | last 12 lines of the 96-line kernel log ring |
| `fault [pf\|div]` | deliberate fault: no argument executes `ud2` (#UD), `pf` writes the unmapped address `0x0000700000000000` (#PF), `div` divides by zero (#DE); triggers the panic path |
| `echo <text>` | prints text |
| `clear` | clears scrollback |
| `reboot` | logs the request, resets through the FADT reset register when ACPI provides one, otherwise pulses reset through the 8042 controller |
| `shutdown` | writes S5 (SLP_TYP 0) to the FADT PM1 control block; prints `shutdown: no FADT PM1a block` when ACPI has none |

`bench` uses a cached 2 MiB working set; its number is a fast-path memory
bandwidth indicator, not sequential DRAM bandwidth. One QEMU/OVMF run printed
`memcpy 32 MiB in 48 ms` and `throughput: 666 MiB/s, 3.56 cycles/byte`. It has
not been calibrated across hardware or QEMU accelerators.

## 10. Module map and sizes

Measured in this build (Linux host, Hare 0.26.3 + QBE 1.3 from Arch packages,
whether using the pinned `.toolchain/root` copy or the host Hare 0.26.3):

- `build/kernel.elf`: 317,488 bytes (~310 KiB), 2 LOAD segments, entry
  `0x04000000`, 29,962,240-byte memory image including the 24 MiB BSS heap
  arena, 4 MiB bitmap, 282 KiB page tables, IST stacks and boot stack.
- `build/BOOTX64.EFI`: 324,096 bytes (~317 KiB), 3 PE sections; `.text`
  `0x100E` bytes, `.rdata` `0x4DB94` bytes (318,356 bytes) containing loader
  data and the kernel ELF blob.
- `build/BOOTX64.SIGNED.EFI`: 325,568 bytes (~318 KiB).
- `build/esp.img`: 16,777,216 bytes (16 MiB FAT16 ESP with
  `EFI/BOOT/BOOTX64.EFI` = the signed loader).
- `build/vela.iso`: 17,154,048 bytes (~16.4 MiB), one 16 MiB FAT16 ESP copy
  as the El Torito EFI boot image at `/esp.img` plus boot catalog and ISO 9660
  metadata. There is no appended GPT partition and no second ESP copy; the ISO
  was previously 33,998,848 bytes because the ESP was stored twice. It is a
  CD-ROM El Torito image only, not a hybrid disk image; USB boot needs a
  separate FAT ESP/stick path (for example writing `build/esp.img` to a stick
  or copying the signed loader to a FAT32 stick).
- `tools/setup-toolchain.sh` stages pinned Arch Linux x86_64 packages
  (hare 0.26.3-1, harec 0.26.3-1, qbe 1.3-1) from `archive.archlinux.org`
  and verifies their SHA-256 digests.
- Kernel + desktop source excluding the 8 copied Hare runtime files: about
  6,300 lines across Hare, assembly, the C loader, linker script, Makefile and
  scripts (about 6,960 lines including the 8 runtime files), with the OSL-3.0
  headers included in each file.
- Toolchain staged in `.toolchain/root`: `hare` 1,498,464 bytes, `harec`
  359,264 bytes, `qbe` 286,544 bytes.

Boot order in `kmain`: serial init -> validate BootInfo -> `mem::init` ->
`acpi::init` (from the BootInfo RSDP hint) -> register capabilities ->
`gfx::init` -> `fs::init` -> `cpu::init` (CPU info, TSS/GDT/IDT, APIC/IOAPIC
or fallback) -> `dev::init` -> `shell::init` -> `ui::init` -> `ui::run`.

## 11. Testing status and known gaps

Verified under QEMU 11.2.0/OVMF (headless `-display none`, serial log, monitor
socket, framebuffer dumps converted to PNG):

- build: `make image` produces `kernel.elf` 317,488 bytes, `BOOTX64.EFI`
  324,096 bytes, `BOOTX64.SIGNED.EFI` 325,568 bytes, the 16 MiB ESP and
  `vela.iso` 17,154,048 bytes; `sbverify` passes; a second `make image` is a
  no-op; `xorriso` lists one El Torito image at `/esp.img` and no system area
  (no appended GPT partition), so the ISO has one ESP copy; the ISO is a
  CD-ROM El Torito image only, not a hybrid disk image;
- final single-ESP ISO boot with normal OVMF: loader `display 1920x1080
  stride=1920 format=1`, `embedded kernel loaded ... size=29962240 bytes`,
  `acpi rsdp=0x1fe6b014`; kernel `paging: own 4-level map, low 4 GiB + 64 GiB
  direct map`, `cr3=0x0000000004432000 pat=1 nx=1 fb-wc-pages=4
  mmio-uc-pages=4`, `memory: usable=505 MiB free=476 MiB high-free=0 MiB`,
  `mem: selftest low frame OK, bad-free rejected`, ACPI `reset space=1
  reg=0x0000000000000cf9 val=0x0f`, `cpu: LAPIC timer 1 kHz on vec 48; IOAPIC
  drives IRQ1/12`, `dev: PS/2 on IOAPIC IRQ1/12, CMOS clock ready`,
  `ui: wallpaper built, compositor ready`, `entering desktop event loop`;
  fresh 1920x1080 screendump in `docs/screenshot.png`;
- final ISO with Secure Boot and lab PK/KEK/db: signed ISO boots at 1920x1080
  (`mmio-uc-pages=2` in that firmware map, loader kernel `size=29962240
  bytes`, `acpi rsdp=0x1beef014`, desktop reached, screendump checked); a
  separate ISO with the same ESP but the unsigned loader is rejected with
  `Access Denied -- rejected probably by Secure Boot` and `No bootable option
  or device was found` (no Vela serial lines);
- 6 GiB RAM run (final build): `usable=6137 MiB free=6108 MiB
  high-free=4096 MiB`, `mem: selftest high frame 0x0100000000 OK`; a viewed
  screendump shows `memtest` 16 pages OK, bad-free rejected OK and `high page
  0x100000000 OK`; `mem` shows 106 mmap entries, direct map 64 GiB and high
  free 4096 MiB; `cpu` shows `irqs: IOAPIC` and `tss: TR=0x0018 IST
  stacks=3`; the boot log shows `acpi: lapic=0xfee00000 ioapic=0xfec00000
  pm1a=0x0604`, the reset line and the HPET line;
- keyboard under IOAPIC: `help`, `cpu`, `acpi`, `dmesg`, `memtest` and `mem`
  were typed through IRQ1 on the expansion build; the final build typed
  `memtest`, `mem`, `cpu` at 6 GiB and `fault`, `shutdown` and `reboot`;
  mouse movement under IRQ12 moved the cursor (pixel check on the expansion
  build); LAPIC timer drove uptime and redraws;
- faults: on the final ISO `fault` logs `PANIC #UD invalid opcode vec=6
  err=0x0000`, RIP/CS/RFLAGS/RSP, CR2/CR3 and register groups, renders the
  KERNEL PANIC page (viewed) and halts; `fault pf` logs `PANIC #PF page fault
  vec=14 err=0x0002`, `cr2=0x700000000000` and `PANIC #PF not-present,
  write`, and its panic screenshot was captured;
- power on the final ISO: `shutdown` logs `acpi: S5 power-off requested` and
  exits QEMU; `reboot` logs `acpi: reset through FADT register` and exits QEMU
  under `-no-reboot`;
- PIC/PIT fallback in a temporary build without `acpi::init` (source
  restored afterwards): `cpu: APIC unavailable; using 8259 PIC and PIT`,
  `dev: PIC remapped, PIT 1000 Hz, CMOS clock`, keyboard and mouse worked,
  `cpu` showed `timer: PIT 1000 Hz` and `irqs: 8259 PIC`;
- desktop layout at 1920x1080 and 1600x900 (the latter was checked on an
  earlier build with the loader cap temporarily set to 1600x1000,
  `fb-wc-pages=3`; the final image selects 1920x1080 on OVMF);
- mouse and window-manager checks from the earlier desktop build (monitor
  screendumps): dock hover tooltip, control glyph hover, close and reopen the
  monitor from the dock, minimise the terminal and files windows and restore
  them from the dock, maximise with the gold dot and by double-click, restore
  by double-clicking a maximised title bar, drag the monitor, drag the
  terminal to the far right edge and confirm the window stops at x=1780
  (140 px visible), resize the files window from its corner grip, select the
  LICENSE row, and confirm that a key pressed while Files was focused did not
  reach the terminal; typing `help` and `version` produced the expected
  output;
- earlier keyboard runs confirmed `help`, `about`, `version`, `fetch`, `mem`,
  `uptime`, `date`, `ls`, `cat`, `caps`, `modules`, `echo`, `clear`, `memtest`,
  `bench`, Backspace, Tab, Esc, Shift/Caps and newest-entry recall after 14
  commands (8-slot ring);
- `bench` output about 666 MiB/s and 3.56 cycles/byte in one earlier 1600x900
  QEMU run (not a native hardware measurement);
- license check passes (33 OSL-3.0 project files, 8 MPL-2.0 runtime files,
  public-domain font8x8); serial logs show no unexpected panic/abort during
  normal, Secure Boot and high-memory boots.

Not verified or not implemented:

- real hardware, any firmware other than OVMF 4M (first target: this HP
  ProBook 450 G9, see [`HARDWARE-TARGET.md`](HARDWARE-TARGET.md));
- Secure Boot on real firmware or with OEM/Microsoft keys;
- RAM above 6 GiB in QEMU, managed RAM above 64 GiB, framebuffers above 64 GiB,
  or a memory map above 1024 normalized entries on real firmware;
- GOP RGBX (format 0), 24/8-bit modes, other resolutions; UI rejects
  dimensions below 640x480, layout is checked at 1600x900 and 1920x1080, and
  the overlapping fallback layout below 1366x720 is not visually checked;
- x2APIC, TSC-deadline timer, HPET timer mode, MSI/MSI-X, multiple IOAPICs,
  IRQ sharing, IRQs other than ISA 1 and 12 through the IOAPIC, SMP startup or
  affinity;
- DSDT/AML parsing, a real S5 SLP_TYP value from `\_S5`, PCI config-space
  reset, power button, lid, sleep states, battery, thermal or EC access;
- right mouse button, wheel, multiple mice, touchpads/USB HID;
- keyboard layouts other than US, key repeat timing, LEDs;
- terminal word-wrap splitting a long word across lines, and scrollback
  navigation beyond clearing;
- memory pressure, heap exhaustion behavior, frame-backed heap, 4 KiB W^X,
  guard pages, KASLR, arbitrary `page_free` of valid unallocated frames beyond
  the ALLOC-state rule;
- stress/soak testing, scheduler/timekeeping drift, non-QEMU RTC behavior;
- audio, networking, storage, writable files, TPM, updates, applications.

The next engineering phases and their exit criteria are in
[`RESEARCH.md`](RESEARCH.md) section 13. The first real-hardware target and
its bring-up plan are in [`HARDWARE-TARGET.md`](HARDWARE-TARGET.md).

---

Copyright (C) 2026 Vela OS contributors. Licensed under the Open Software License version 3.0 (OSL-3.0); SPDX-License-Identifier: OSL-3.0. This documentation is licensed under the same terms; see [`NOTICE`](../NOTICE).
