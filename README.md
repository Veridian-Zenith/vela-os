# Vela OS

Vela OS is a desktop-first, UEFI-only operating system written from scratch in
**Hare 0.26.3** on **QBE 1.3**, with one small C UEFI loader of our own.

It is a **native single-address-space (SAS) kernel**: all kernel and desktop
modules share one address space and call each other directly. There is no Linux
ABI, no VM, no ring-3 sandbox, no microkernel IPC and no GRUB/Limine.

![Vela OS desktop](docs/screenshot.png)

The screenshot above is the real framebuffer captured from QEMU/OVMF at
1920x1080: blueprint-grid wallpaper with faint elder marks, top bar with the
CMOS clock, terminal, system monitor, read-only ramfs browser, floating dock
and software cursor. The amber-on-black look uses the Veridian Zenith design
language: void black, warm amber rules, tracked uppercase labels and figure
numbers.

## What works today

Verified in QEMU/OVMF (standard boot and Secure Boot with local lab keys):

- **Own UEFI PE/COFF loader** (`BOOTX64.EFI`, ~317 KiB). It selects the
  largest 32-bit RGBX/BGRX GOP mode between 800x600 and 1920x1080 (1920x1080
  on OVMF), loads the embedded kernel ELF at physical `0x04000000`, reads the
  UEFI memory map (up to 1024 normalized entries), finds the ACPI RSDP in the
  UEFI configuration tables, disables the firmware watchdog, calls
  `ExitBootServices`, and jumps to the Hare kernel.
- **Kernel inside the loader's `.rdata` section**, so UEFI Authenticode covers
  loader and kernel with one signature. An unsigned build is rejected by OVMF
  Secure Boot; the signed build boots to the desktop.
- **Own page tables**: 4-level map with the first 4 GiB identity-mapped and a
  64 GiB direct map at `0xFFFF800000000000` (2 MiB pages), write-protect
  enabled, NX enabled. The GOP framebuffer is mapped write-combining through
  PAT in both maps when it is below 4 GiB and through the direct map above
  4 GiB (4 x 2 MiB pages at 1920x1080, 3 at 1600x900). UEFI MMIO regions and
  the LAPIC, IOAPIC and HPET pages are mapped uncached.
- **Memory**: boot-time self-test and a 2-bit-per-page frame bitmap covering
  64 GiB (4 MiB: free, pinned, allocated). Only allocated frames can be freed.
  `memtest` checks 16 pages, rejects bad frees, and tests a frame above 4 GiB
  when present. A 6 GiB QEMU/OVMF run reports `high-free=4096 MiB` and passes
  `selftest high frame 0x0100000000 OK`.
- **GDT, TSS with IST stacks, 256-entry IDT**: the TSS (selector `0x18`) has
  emergency stacks for #DF, NMI and #MC. Exceptions print a named report with
  registers, CR2/CR3 and #PF decode to COM1 and a 96-line kernel log ring, then
  draw a full-screen graphical panic page and halt. `fault [pf|div]` triggers
  test faults; `dmesg` shows recent log lines.
- **ACPI, LAPIC/IOAPIC and fallback**: parses RSDP, RSDT/XSDT, FADT, MADT and
  HPET. A 1 kHz LAPIC timer on vector 48 is calibrated against PIT channel 2;
  the IOAPIC routes ISA IRQ1 (keyboard) and IRQ12 (mouse) with MADT interrupt
  source overrides, and masks the 8259. When ACPI or the APIC is unavailable,
  the kernel falls back to the 8259 PIC and PIT at 1000 Hz. `shutdown` writes
  S5 to the FADT PM1 control register and `reboot` uses the FADT reset
  register, then the 8042 controller.
- **PS/2 keyboard and mouse** on IRQ1/IRQ12, US keymap, shift/caps, arrows,
  backspace, command history, mouse movement, click, drag, resize and focus.
- **Desktop compositor** on the GOP framebuffer: cached blueprint wallpaper
  with amber and ember glows plus rune marks, warm-black rounded windows with
  amber focus rules and shadows, close/minimise/maximise dots, title-bar drag,
  double-click maximise, corner resize grips, dock hover tooltips and running
  indicators, top bar, software cursor, damage-rect presentation for cursor
  moves, and full recomposition on input. The side-by-side layout is checked
  at 1600x900 and 1920x1080.
- **Terminal** with amber prompt colouring, a focus-aware caret, scrollback,
  history, clear, and real kernel commands:
  `help`, `about`, `version`, `fetch`, `mem`, `cpu`, `acpi`, `dmesg`,
  `uptime`, `date`, `ls`, `cat`, `caps`, `modules`, `bench`, `memtest`,
  `fault [pf|div]`, `echo`, `clear`, `reboot`, `shutdown`.
- **System monitor** showing uptime, composed frames per second, heap arena
  use, RAM use, display mode, paging flags, capability counters and a frame
  rate graph.
- **Files window** listing the read-only ramfs (`README`, `DESIGN`, `MOTD`,
  `VERSION`, `LICENSE`) with a word-wrapped preview.
- **Capability registry** with eight native modules, per-module rights masks,
  call/deny counters, and checks at service entry points.

### Not present yet

This is a working first-light desktop, not a finished OS. There is currently:

- no support yet for real hardware, including the first target, the current HP
  ProBook 450 15.6 inch G9 laptop. Its inventory, gaps and bring-up plan are in
  [`docs/HARDWARE-TARGET.md`](docs/HARDWARE-TARGET.md);
- no audio, networking, USB, disk driver or writable filesystem;
- no scheduler, processes, threads, multi-core support, x2APIC or user mode
  (single address space, one CPU, one event loop, one IOAPIC);
- no DSDT/AML parsing (S5 uses the QEMU/Bochs SLP_TYP 0 assumption), no
  power-button, lid, battery or embedded-controller support, and the HPET is
  parsed and logged but not used as a timer;
- no GPU acceleration, vector font rasteriser, scrollbars, window snapping,
  multiple workspaces or clipboard;
- no TPM measured boot, signed updates or real-hardware Secure Boot key
  enrollment yet (only the OVMF lab test);
- no browser or third-party application model. See
  [`docs/RESEARCH.md`](docs/RESEARCH.md) for why these are the hard parts and
  what the planned path is.

## Build

Source, issues and CI: <https://github.com/Veridian-Zenith/vela-os>

Host tools needed (Fedora/Arch package names vary): `clang`, `lld-link`,
`xorriso`, `mtools`, `dosfstools`, `qemu-system-x86_64`, OVMF 4M firmware
files, `sbsign`/`sbverify` (sbsigntools), `virt-fw-vars`, `openssl`, `curl`,
`tar`, `zstd`.

```sh
git clone https://github.com/Veridian-Zenith/vela-os.git
cd vela-os
make toolchain       # fetch pinned Hare 0.26.3-1 + harec 0.26.3-1 + QBE 1.3-1 into .toolchain/
make image           # build kernel.elf, loader, signed loader, ESP and ISO
make run             # boot build/vela.iso with OVMF and a GTK window
make run-secureboot  # boot with OVMF Secure Boot + enrolled lab keys
```

CI (`.github/workflows/ci.yml`) runs the license check, stages the pinned
toolchain, builds the image, verifies the signed loader and single-ESP ISO,
runs a headless OVMF boot smoke test, and checks that a second `make image`
is a no-op. CodeQL (`.github/workflows/codeql.yml`) scans the C loader and
the GitHub Actions workflows; CodeQL has no Hare or assembly extractor, so the
Hare kernel is covered by compilation and the license check, not CodeQL.

Build outputs:

| Path | What it is |
|---|---|
| `build/kernel.elf` | freestanding Hare kernel, ELF64 linked at `0x04000000` |
| `build/BOOTX64.EFI` | owned UEFI loader with kernel ELF embedded in `.rdata` |
| `build/BOOTX64.SIGNED.EFI` | loader signed with the lab `db` key |
| `build/esp.img` | 16 MiB FAT16 ESP containing `EFI/BOOT/BOOTX64.EFI` |
| `build/vela.iso` | 17,154,048-byte UEFI-bootable CD-ROM ISO (El Torito only, not a hybrid disk image) with one 16 MiB FAT16 ESP as the El Torito EFI image |

The kernel file is 317,488 bytes (~310 KiB) on disk; its in-memory image is
29,962,240 bytes because BSS contains a 24 MiB heap arena, a 4 MiB frame
bitmap, high direct-map page tables, IST stacks and a 64 KiB boot stack.
`BOOTX64.EFI` is 324,096 bytes (~317 KiB; `.rdata` is 318,356 bytes and holds
the kernel ELF) and the signed loader 325,568 bytes (~318 KiB). The ISO is
17,154,048 bytes (~16.4 MiB): it holds one 16 MiB FAT16 ESP as the El Torito
EFI boot image (`/esp.img`) plus the boot catalog and ISO metadata, with no
second copy. It is a CD-ROM El Torito image only, not a hybrid disk image;
USB boot needs a separate FAT ESP/stick path. The isolated toolchain binaries
are about 2 MiB in total: `hare` 1,498,464 bytes, `harec` 359,264 bytes and
`qbe` 286,544 bytes.

`tools/setup-toolchain.sh` downloads the exact Arch Linux x86_64 packages for
Hare 0.26.3-1, harec 0.26.3-1 and QBE 1.3-1 from `archive.archlinux.org` and
verifies pinned SHA-256 digests before extraction. On non-x86_64 hosts or for
source builds, follow the upstream bootstrap guide:
https://harelang.org/documentation/install/bootstrap.html

### Headless test pattern

The checks in this repository were run with `-display none`, a serial log and a
QEMU monitor socket:

```sh
cp /usr/share/edk2/x64/OVMF_VARS.4m.fd build/OVMF_VARS.test.fd
qemu-system-x86_64 -machine q35 -m 512M -smp 1 \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd \
  -drive if=pflash,format=raw,unit=1,file=build/OVMF_VARS.test.fd \
  -cdrom build/vela.iso -display none -serial file:build/serial.log \
  -monitor unix:build/mon.sock,server=on,wait=off -no-reboot
```

Then send monitor commands over the socket, for example `screendump
build/shot.ppm`, `sendkey h`, `sendkey ret`, `mouse_move 10 200`,
`mouse_button 1`.

## Controls

- **Terminal**: click it or its dock icon. Type a command and press Enter.
  Up/Down recall history; Backspace edits; Esc clears the line. Key presses go
  only to the focused terminal; the amber caret blinks only when it has focus.
- **Windows**: the red dot closes, the amber dot minimises and the gold dot
  maximises; hovering the dots shows their glyphs. Double-click the title bar
  to maximise or restore. Drag the title bar to move a window. Drag the
  bottom-right corner grip to resize it (minimum 400x300).
- **Files**: click a file row to preview it.
- **Dock**: terminal, monitor, files, power. Hover an icon to see its name. A
  bar marks the focused app, a dot marks another open app, and a hollow dot
  marks a minimised app. Clicking an app icon opens, restores or focuses its
  window. Clicking the red power icon requests an ACPI reset through the FADT
  reset register and falls back to the 8042 controller.

## Layout

```text
.github/     CodeQL and build CI workflows
boot/        loader.c (UEFI PE loader), embed.S (kernel blob in .rdata)
kernel/
  rt/        freestanding Hare runtime: start, arena, upstream rt sources
  boot/      BootInfo v2 ABI shared with the loader
  acpi/      RSDP/RSDT/XSDT parser, FADT, MADT, HPET, shutdown and reset
  x86/       port I/O, MMIO, control registers, CPUID, LTR/STR, test faults
  mem/       memory map, 64 GiB 2-bit frame bitmap, identity + direct maps
  cpu/       CPUID info, GDT, TSS/IST, IDT, LAPIC/IOAPIC, ISR stubs, panic
  dev/       PIC/PIT fallback, PS/2 keyboard + mouse, CMOS clock, event queue
  caps/      capability registry and rights checks
  fs/        read-only ramfs with CAP_FS checks
  gfx/       software canvas, primitives, font, damage-rect present
  shell/     terminal scrollback, history and native commands
  ui/        wallpaper, compositor, windows, monitor, files, cursor
  kmain/     boot order and main entry
  klog/      COM1 diagnostic log plus 96-line in-memory ring
  text/      allocation-free formatting helpers
third_party/ font8x8/ (public-domain 8x8 font) and MPL-2.0.txt
tools/       pinned toolchain staging, lab keys, Secure Boot var enrollment,
             check-license.sh
LICENSE      Open Software License 3.0 text for Vela project code
NOTICE       copyright notice and third-party license breakdown
docs/        ARCHITECTURE.md, RESEARCH.md, SECURE-BOOT.md,
             HARDWARE-TARGET.md, screenshot.png
```

## Documentation

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md): how the running system is put
  together, module boundaries, memory layout, UI event loop, known limits.
- [`docs/RESEARCH.md`](docs/RESEARCH.md): the extended research record behind
  the choices: languages and compilers, boot/firmware, kernel structure,
  memory, input, display, audio, filesystems, networking, security and the
  ecosystem blockers, with sources and rejected alternatives.
- [`docs/SECURE-BOOT.md`](docs/SECURE-BOOT.md): boot chain trust, Authenticode
  section coverage, lab key enrollment, OVMF test evidence, Microsoft 2011 CA
  expiration, TPM/UKI measurements, dm-verity root-hash trust, and gaps.
- [`docs/HARDWARE-TARGET.md`](docs/HARDWARE-TARGET.md): the first real-hardware
  target (this HP ProBook 450 G9), its inventory, what blocks bring-up, a
  non-destructive bring-up order, and reverse-engineering and firmware notes.

## Verified results

These are the checks actually run during this build; details are in the docs:

- `make image` builds `kernel.elf` (317,488 bytes; 2 LOAD segments; entry
  `0x04000000`; 29,962,240-byte memory image), `BOOTX64.EFI` (324,096 bytes;
  3 PE sections; `.rdata` `0x4DB94` bytes), `BOOTX64.SIGNED.EFI`
  (325,568 bytes), the 16 MiB FAT16 ESP and `vela.iso` (17,154,048 bytes).
  `sbverify` passes and a second `make image` reports `Nothing to be done for
  'image'`. `xorriso` shows one El Torito image at `/esp.img` and no appended
  GPT partition, so the ISO holds one ESP copy; it is a CD-ROM El Torito image
  only (not a hybrid disk image), so USB boot needs a separate ESP/stick path.
  The pinned toolchain packages passed their SHA-256 checks when staged.
- OVMF boot of the final ISO at 1920x1080 (BGRX, stride 1920): the loader
  prints `display 1920x1080`, `embedded kernel loaded ... size=29962240
  bytes` and `acpi rsdp=0x1fe6b014`. The kernel logs `paging: own 4-level map,
  low 4 GiB + 64 GiB direct map`, `cr3=0x0000000004432000 pat=1 nx=1
  fb-wc-pages=4 mmio-uc-pages=4`, `memory: usable=505 MiB free=476 MiB
  high-free=0 MiB`, `mem: selftest low frame OK, bad-free rejected`, ACPI
  `reset space=1 reg=0x0000000000000cf9 val=0x0f`, `cpu: LAPIC timer 1 kHz
  on vec 48; IOAPIC drives IRQ1/12`, `dev: PS/2 on IOAPIC IRQ1/12, CMOS clock
  ready`, `ui: wallpaper built, compositor ready` and `entering desktop event
  loop`. A fresh 1920x1080 screendump of the final ISO is
  `docs/screenshot.png`. The 1600x900 layout was checked on an earlier build
  with the loader cap temporarily set to 1600x1000 (`fb-wc-pages=3`); the
  final image selects 1920x1080 on OVMF.
- High memory (6 GiB QEMU/OVMF run on the final build): serial shows
  `usable=6137 MiB free=6108 MiB high-free=4096 MiB`, `mem: selftest high
  frame 0x0100000000 OK`, `acpi: lapic=0xfee00000 ioapic=0xfec00000
  pm1a=0x0604`, the reset line and the HPET line (100 MHz, 3 timers). A
  screendump of the final build (viewed) shows `memtest: 16 pages
  alloc/verify/free OK`, `bad-free rejected OK`, `high page 0x100000000 OK`;
  `mem` reports 106 mmap entries and `direct map: 64 GiB, high free
  4096 MiB`; `cpu` reports `irqs: IOAPIC` and `tss: TR=0x0018 IST stacks=3`.
- Keyboard and mouse under IOAPIC: commands (`help`, `cpu`, `acpi`, `dmesg`,
  `memtest`, `mem`) were typed through IRQ1 on the expansion build, and the
  final build received `memtest`, `mem`, `cpu` at 6 GiB plus `fault`,
  `shutdown` and `reboot`. A mouse move through IRQ12 moved the cursor on the
  expansion build (framebuffer pixel scan); the LAPIC timer drove uptime and
  redraws.
- Fault tests: `fault` (invalid opcode) on the final ISO logs `PANIC #UD
  invalid opcode vec=6 err=0x0000`, `rip=0x04000133`, `cr2=0x0`, `cr3=0x4432000`
  and register groups, draws the KERNEL PANIC page with registers and the last
  8 log lines, and halts. `fault pf` logs `PANIC #PF page fault vec=14
  err=0x0002`, `cr2=0x700000000000` and `PANIC #PF not-present, write`, with a
  panic screenshot captured. The panic screen was viewed for the #UD case.
- Power on the final ISO: `shutdown` (using extended X_PM1 GAS when present,
  otherwise legacy PM1 control) logs `acpi: S5 power-off requested` and the
  QEMU process exits; `reboot` logs `acpi: reset through FADT register` and the
  QEMU process exits immediately with `-no-reboot`.
- PIC/PIT fallback (temporary build with `acpi::init` skipped; source restored
  before the final build): serial shows `cpu: APIC unavailable; using 8259 PIC
  and PIT` and `dev: PIC remapped, PIT 1000 Hz, CMOS clock`; keyboard typed
  `cpu`, mouse motion moved the cursor, and `cpu` showed `timer: PIT 1000 Hz`
  and `irqs: 8259 PIC`.
- Desktop redesign / window manager checks from earlier builds remain as
  recorded in `docs/ARCHITECTURE.md`: dock hover tooltips, window controls,
  maximise/restore, drag, resize, file-row selection, focus routing, typing
  `help` and `version`, Tab/Esc/Shift/Caps/Backspace, and history recall over
  more than the 8-slot ring.
- Secure Boot on the final single-ESP ISO: with lab PK/KEK/db enrolled in
  OVMF, the signed ISO boots at 1920x1080 to the desktop (serial shows
  `display 1920x1080 stride=1920 format=1`, kernel `size=29962240 bytes`,
  `acpi rsdp=0x1beef014`, the loader handoff, `ui: wallpaper built,
  compositor ready` and `entering desktop event loop`; a screendump confirms
  the desktop). A separate ISO with the same ESP but the unsigned loader is
  rejected with `Access Denied -- rejected probably by Secure Boot` followed
  by `No bootable option or device was found`.
- Licensing check: `LICENSE` matches the unmodified SPDX OSL-3.0 text
  (SHA-256 `9329b26bc40104b49da35be76b7e972dada9f2561ca19d17aed4801bf5e1623c`),
  `tools/check-license.sh` passes, 36 project source/build files carry the
  OSL-3.0 notice and SPDX identifier, 8 copied Hare runtime files keep
  MPL-2.0, and `third_party/font8x8` stays public domain. `cat license` in
  the terminal showed the OSL-3.0 ramfs text in the earlier licensing rebuild.
- `bench` inside QEMU reported about 666 MiB/s and 3.56 cycles/byte for 32 MiB
  of cached ping-pong `memcpy` (48 ms) in an earlier 1600x900 run. That is one
  QEMU run, not a native hardware benchmark.

Not verified: real hardware (including the HP ProBook 450 G9 target), Secure
Boot with OEM keys, other GOP modes and formats, other resolutions, the
overlapping fallback layout below 1366x720, non-US keyboards, audio, network,
disk, power management on non-QEMU firmware, more than 6 GiB of RAM in QEMU or
more than 64 GiB managed RAM, x2APIC, SMP, HPET as a timer, DSDT/AML S5 values
other than QEMU's SLP_TYP 0, memory maps above 1024 normalized entries on real
firmware, or sustained stress tests.

## Security note

Vela deliberately runs all code in one privileged address space. Capability
handles and page permissions are real mechanisms, but capabilities here are a
module-boundary accounting contract, not a hardware isolation boundary: any
linked kernel code can touch all memory. Do not treat this prototype as a
multi-tenant or hostile-code security boundary. The lab Secure Boot keys under
`build/keys` are throwaway test keys and must never be used for production.

## License and credits

Copyright (C) 2026 Vela OS contributors.

Licensed under the Open Software License version 3.0 (OSL-3.0). The full
license text is in [`LICENSE`](LICENSE). All Vela-authored source and build
files, the documentation (`README.md`, `docs/*.md`) and `docs/screenshot.png`
are licensed under these terms; source/build files carry the notice and the
SPDX identifier `OSL-3.0`. OSL-3.0 is a copyleft license: distributed copies and
derivative works must stay under OSL-3.0, and External Deployment (network use
by others) counts as distribution. [`NOTICE`](NOTICE) records the split.

Third-party components keep their own licenses:

- The copied Hare runtime files `kernel/rt/ensure.ha`, `heap.ha`, `malloc.ha`,
  `memcpy.ha`, `memfunc_ptr.ha`, `memmove.ha`, `memset.ha` and `strcmp.ha`
  carry `SPDX-License-Identifier: MPL-2.0` and are not relicensed here. The
  MPL-2.0 text is in [`third_party/MPL-2.0.txt`](third_party/MPL-2.0.txt).
- `third_party/font8x8` and the converted glyph table in `kernel/gfx/font.ha`
  are public domain, Daniel Hepper (see `third_party/font8x8/README`).
- Build tools staged under `.toolchain/` are not part of the project: QBE is
  MIT, harec is GPL-3.0-only, and Hare is MPL-2.0 AND GPL-3.0-only according to
  the pinned Arch package metadata.

---

Copyright (C) 2026 Vela OS contributors. Licensed under the Open Software
License version 3.0 (OSL-3.0); SPDX-License-Identifier: OSL-3.0.
