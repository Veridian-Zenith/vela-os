# Vela OS Hardware Target: This System

The first real-hardware target for Vela OS is the development machine itself.
This document records what was read from that machine on 2026-12-22, what is
missing, how to bring Vela up without breaking the installed system, and where
reverse engineering may be needed.

**Status:** inventory only. No Vela image has been booted on this laptop yet.
Since the inventory, the QEMU/OVMF build gained a 1920x1080 loader cap, a
redesigned desktop, a 64 GiB direct map/frame bitmap, ACPI/FADT/MADT/HPET
parsing, a TSS with IST stacks, a LAPIC timer, IOAPIC IRQ routing, ACPI
reset/shutdown, a kernel log ring and a graphical panic page. All of these
are verified in QEMU/OVMF only, up to 6 GiB of guest RAM; no laptop hardware,
firmware setting or boot entry has been touched. The machine is in active use
with its existing Linux installation, so nothing in this document authorizes
changing its firmware settings, boot entries, ESP, partitions, or keys.

## 1. Machine inventory

Read with standard Linux tools (`lscpu`, `lspci`, `lsusb`, `lsblk`, `/proc`,
`/sys`, `free`) on the running system. No serial numbers or MAC addresses are
recorded here.

| Part | Observed hardware |
|---|---|
| Model | HP ProBook 450 15.6 inch G9 Notebook PC (`SBKPFV3`), board `8978` |
| Firmware | HP UEFI, BIOS `U72 Ver. 01.19.01`, 64-bit UEFI (`fw_platform_size=64`) |
| Security state | Secure Boot enabled (`SecureBoot` efivar = 1), TPM 2.0 present (`tpm0`) |
| CPU | 12th Gen Intel Core i3-1215U, 2 P-cores + 4 E-cores, 8 threads, VT-x |
| Memory | 16 GiB RAM total (Linux reports 15 GiB), 15 GiB zram swap |
| Internal display | eDP panel, preferred mode 1920x1080 |
| Graphics | Intel Alder Lake-UP3 GT1 UHD Graphics `[8086:46b3]`; Linux uses i915/xe |
| Storage | KIOXIA BG5 NVMe SSD `[1e0f:000c]`, 238.5 GiB, `/dev/nvme0n1` |
| USB | Intel Alder Lake PCH xHCI `[8086:51ed]` (driver `xhci_hcd`), Thunderbolt 4 USB controller `[8086:461e]` |
| Internal keyboard | AT Translated Set 2 keyboard on `isa0060/serio0` (PS/2) |
| Touchpad | Synaptics `SYNA30E5:00 06CB:CEAC` on `i2c-SYNA30E5:00` (I2C HID, not PS/2 or USB) |
| Other input | HP WMI hotkeys, Intel HID events, Intel HID 5-button array, lid/power/sleep buttons |
| Camera | Quanta HP HD Camera `[0408:5483]` on USB |
| Audio | Intel Alder Lake PCH-P HDA controller `[8086:51c8]`; Linux uses `sof-audio-pci-intel-tgl` (Sound Open Firmware) |
| Ethernet | Realtek RTL8111/8168/8211/8411 `[10ec:8168]`; Linux uses `r8168` |
| Wi-Fi | Realtek RTL8852BE 802.11ax `[10ec:b852]`; Linux uses `rtw89_8852be_git` (modules `rtw89_8852be`, `rtw89_8852be_git`) |
| Bluetooth | Realtek Bluetooth radio `[0bda:b85c]` on USB |
| I2C / low-speed I/O | Intel Alder Lake PCH Serial IO I2C #0 `[8086:51e8]`, SMBus `[8086:51a3]`, eSPI `[8086:5182]`, HECI `[8086:51e0]` |

The panel is 1920x1080. The loader now accepts the largest 32-bit RGBX/BGRX
GOP mode from 800x600 up to 1920x1080, and the desktop layout adapts to both
1920x1080 and 1600x900, checked in QEMU/OVMF. `choose_mode()` starts from the
firmware's current mode and only calls `SetMode` when a larger candidate in
that range exists. The laptop's own GOP mode list, its framebuffer stride and
format, and the 1920x1080 output are still untested on real hardware: confirm
the panel shows the desktop correctly before relying on it. The loader still
rejects formats other than RGBX/BGRX or a zero framebuffer base.

## 2. What blocks Vela on this laptop today

| Area | Current Vela 0.1 | Target requirement | Difficulty |
|---|---|---|---|
| Boot trust | Lab-signed loader only; Secure Boot on factory keys rejects it | Either user disables Secure Boot for bring-up, enroll a Vela key, or sign with a trusted CA | Medium, needs explicit user consent |
| Serial debug | COM1 `0x3F8`; 96-line kernel log ring (`dmesg`); graphical panic page; no boot overlay or persistent log | On-screen/boot overlay log and/or USB serial; COM1 is not expected to be externally accessible on this laptop, verify before relying on it | Small to medium |
| Memory map | 1024-entry cap; first 4 GiB identity + 64 GiB direct map; 4 MiB 2-bit bitmap (free/pinned/alloc); tested up to 6 GiB in QEMU | Real firmware map shape, 16 GiB RAM and high MMIO confirmed on the laptop; >64 GiB and frame-backed drivers later | Small to medium |
| Interrupts / time | ACPI RSDP/FADT/MADT/HPET parsed; TSS + IST stacks; 1 kHz LAPIC timer; one IOAPIC routes ISA IRQ1/12; PIC/PIT fallback; single CPU | Validate the laptop's tables, DSDT/AML, x2APIC or xAPIC per CPU, HPET timer mode, SMP bring-up for 6 cores / 8 threads | Large (SMP/cluster timers) |
| Input | PS/2 keyboard and 3-byte PS/2 mouse | Internal PS/2 keyboard; Synaptics I2C HID touchpad; USB HID devices via xHCI | Large for touchpad |
| Display | GOP framebuffer up to 1920x1080 mapped via identity or direct map; 1920x1080 and 1600x900 layouts checked in OVMF only | 1920x1080 on the laptop panel; possibly 4K external HDMI | Medium (GOP) to very large (native GPU) |
| Storage | None (ramfs strings only) | PCIe enumeration + NVMe queues; read-only test image first; writable root/state later | Large |
| USB | None | xHCI command/event/transfer rings; HID, mass storage; camera and Bluetooth later | Large |
| Network | None | RTL8111/8168 Ethernet driver; RTL8852BE Wi-Fi needs firmware and 802.11/WPA stack | Large (Ethernet), very large (Wi-Fi) |
| Audio | None | HDA controller plus codec; Linux uses SOF DSP firmware/topology, so research needed | Large |
| Power / EC | FADT reset (I/O or memory space) + S5 SLP_TYP 0 (QEMU/Bochs) via X_PM1 GAS or legacy PM1 control, tested in OVMF; 8042 reset fallback; no PCI config-space reset, DSDT/AML, EC, battery, fan, backlight, lid or power-button handling | Real `\_S5` value from the DSDT, ACPI embedded controller, battery, fan/thermal, backlight, lid/power button | Large |
| TPM / Secure Boot | No TPM driver, lab keys only | TPM 2.0 command interface, event log, measured boot, key enrollment or signing path | Medium to large |
| GPU acceleration | None | Intel UHD GT1 needs firmware (GuC/HuC) and a large GPU driver; first use GOP modeset only | Very large |

The PS/2 keyboard is the one input device that may work with the current
driver. Do not assume it works until tested on the real firmware.

## 3. Non-destructive bring-up plan

The existing Linux installation stays the default boot path. Each phase has a
clear check before moving on.

### Phase 0: Safety and observability

- Do not edit the existing ESP, boot order, disk partitions, or firmware keys
  from automation. Use a USB stick or a separate test partition only after the
  user explicitly approves it. `build/vela.iso` is an El Torito CD-ROM image
  only (not a hybrid disk image), so a USB boot stick needs a separate FAT
  ESP with `EFI/BOOT/BOOTX64.EFI` (for example the contents of
  `build/esp.img`, using the signed loader for Secure Boot).
- Add a boot log that is visible on the panel (a small corner overlay or a
  text mode set by UEFI `ConOut`). The graphical panic page now shows crashes
  on screen; the boot overlay and persistent log still need work.
- Keep serial logs over COM1 for QEMU/OVMF and add an optional USB serial or
  on-disk log once a USB or NVMe driver exists.
- Verify how to enter the HP firmware boot menu and USB boot manually. First
  test can be a normal (unsigned) loader with Secure Boot temporarily disabled
  by the user, or a copy of the loader signed with the user's own enrolled key.

Exit: a temporary USB boot reaches the Vela loader and prints diagnostics on
the laptop screen without modifying the installed system.

### Phase 1: Boot the target

- GOP mode cap, 1920x1080/1600x900 UI layout, 1024-entry map with loud failure,
  64 GiB direct map and frame bitmap, ACPI RSDP/XSDT/FADT/MADT/HPET parsing,
  TSS/IST stacks, LAPIC timer, IOAPIC IRQ1/12, ACPI reset and S5 shutdown
  (X_PM1 GAS or legacy PM1 control) and `SetWatchdogTimer(0)` are implemented
  and verified in OVMF only; confirm them on the laptop panel and firmware.
- Check the HP firmware map for unusual descriptors and confirm RAM above
  4 GiB and high MMIO on the laptop's actual tables; the loader keeps
  unknown/reserved descriptors as reserved.
- Still missing for the laptop: x2APIC/SMP for 6 cores / 8 threads, DSDT/AML
  for the real `\_S5` value and power button, PCI config-space reset, HPET
  timer mode or invariant TSC timekeeping, and any EC/battery/thermal handling.
- Test the internal PS/2 keyboard, mouse cursor, and framebuffer output.

Exit: the laptop boots from USB to the 1920x1080 desktop, sees all 16 GiB of
RAM, takes keyboard input, and shuts down or reboots cleanly later through ACPI.

### Phase 2: Input and display plumbing

- Implement PCIe configuration space access (ECAM) as the base for NVMe, xHCI,
  Ethernet, Wi-Fi and GPU drivers.
- Implement xHCI with HID boot-protocol keyboards/mice first; hubs and hotplug
  after that. This also enables USB sticks.
- For the touchpad, add the Intel I2C controller driver, ACPI-based I2C client
  discovery, HID-over-I2C, and a HID report parser. Synaptics-specific
  precision-touch features may need protocol research; basic pointer and
  buttons first.
- Keep the existing 2D software compositor; verify the 1920x1080 layout on
  the panel and add external HDMI mode handling through GOP. Native backlight
  control via ACPI/GPU comes later.

Exit: internal touchpad and an external USB mouse work, and the desktop is
usable at the native 1080p panel resolution.

### Phase 3: Storage and persistence

- Implement NVMe (admin and I/O queues, MSI-X or legacy interrupts, namespace
  discovery) after PCIe enumeration. Add AHCI only if another machine needs it.
- Read the NVMe device only after a strict device-selection rule. Never write
  the host OS partition or ESP. Use a dedicated USB stick first; a small
  dedicated partition can come later with explicit user approval.
- Bring up the read-only verified root image and a separate small writable
  state volume from the storage research plan.

Exit: Vela boots from a USB image, reads a small filesystem from its own test
device, and cannot accidentally write the Linux disk.

### Phase 4: Platform services

- ACPI embedded controller (EC) and HP-specific methods for battery, fan,
  thermal, backlight and hotkeys. Expect HP firmware ACPI quirks and possible
  reverse engineering; start from ACPI tables and the Linux `hp-wmi`/ACPI
  sources as documentation only.
- Power button and lid through ACPI/EC; validate shutdown (`\_S5`) and reset
  on the laptop firmware (QEMU/Bochs SLP_TYP 0 and the FADT reset register are
  implemented and tested in OVMF only).
- TPM 2.0 (CRB or FIFO) for measured boot; Secure Boot key enrollment or a
  clear user-approved signing path.
- Audio: Intel HDA `[8086:51c8]`. Linux uses SOF (`sof-audio-pci-intel-tgl`) on
  this machine, so determine whether the firmware exposes a usable HDA mode
  and what DSP firmware/topology would be needed. Basic HDA playback first.

Exit: battery status, clean shutdown, and audio playback on the target.

### Phase 5: Networking and acceleration

- Ethernet: Realtek RTL8111/8168 `[10ec:8168]`. Linux uses `r8168`; the in-tree
  `r8169` is a useful reference. Write an independent driver, then the native
  TCP/IP stack and TLS path from the research plan.
- Wi-Fi: Realtek RTL8852BE `[10ec:b852]` uses the `rtw89` family (live system
  module `rtw89_8852be_git`) and needs firmware files (redistribution licence
  must be checked). Wi-Fi adds 802.11 management, WPA2/WPA3 and firmware
  loading on top of the Ethernet path. Defer it.
- GPU acceleration: Intel Alder Lake UHD GT1 `[8086:46b3]`. Native modeset,
  display planes, command submission and GuC/HuC firmware are a very large
  project. Use GOP until then; do not promise native GPU support soon.

Exit: wired networking works with the native stack; Wi-Fi and GPU acceleration
are separate later milestones.

## 4. Reverse-engineering and legal notes

- This laptop is a closed HP firmware platform. Some devices have public
  datasheets or Linux drivers; others may need protocol observation, ACPI
  table inspection, vendor firmware analysis or trial-and-error bring-up.
- Linux drivers (for example `rtw89`, `r8168`/`r8169`, `sof`, `i915`/`xe`,
  `i2c-hid`, `hp-wmi`) are GPL-2.0. Vela is OSL-3.0. Do not copy GPL-2.0 code
  into this repository. Use drivers and datasheets to understand behaviour,
  then write independent code and keep notes on provenance.
- Wi-Fi, GPU and audio DSP firmware images have their own redistribution
  terms. Do not add blobs until their licences are reviewed and recorded.
- Do not touch firmware flash, boot guard/firmware integrity settings, Secure
  Boot key stores or the existing ESP without explicit user approval. A failed
  OS boot on a USB stick is recoverable; a broken firmware or boot configuration
  is not trivial to repair.

## 5. Risks and effort

The small items are a boot overlay log, the 1080p layout and validating the
laptop's ACPI/memory map. Medium items are real-firmware validation of
ACPI/APIC/reset, DSDT/AML/EC, xHCI, NVMe, Ethernet and TPM. Large or very
large items are SMP on a hybrid P/E-core CPU, Synaptics I2C-HID touchpad,
HP EC/ACPI quirks, SOF audio, Wi-Fi firmware and 802.11 security, Secure Boot
on OEM firmware, and Intel GPU acceleration.

This is a multi-month to multi-year bring-up, not a single patch. The current
Vela 0.1 desktop remains QEMU/OVMF-verified only until each phase above has
real-hardware evidence.

---

Copyright (C) 2026 Vela OS contributors. Licensed under the Open Software License version 3.0 (OSL-3.0); SPDX-License-Identifier: OSL-3.0. This documentation is licensed under the same terms; see [`NOTICE`](../NOTICE).
