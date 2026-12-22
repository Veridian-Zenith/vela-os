# Copyright (C) 2026 Vela OS contributors
# Licensed under the Open Software License version 3.0 (OSL-3.0).
# SPDX-License-Identifier: OSL-3.0
#
# Vela OS build.
# Host-side tools are only a builder; the boot image contains our UEFI loader and
# a freestanding Hare/QBE kernel with no libc, no Rust, no LLVM kernel code and no
# Limine/GRUB.

ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
BUILD := $(ROOT)/build
TC := $(ROOT)/.toolchain/root
HARE := $(TC)/usr/bin/hare
HAREPATH := $(ROOT)/kernel
CLANG ?= clang
LLD_LINK ?= lld-link

OVMF_CODE := /usr/share/edk2/x64/OVMF_CODE.4m.fd
OVMF_SECBOOT_CODE := /usr/share/edk2/x64/OVMF_CODE.secboot.4m.fd
OVMF_VARS := /usr/share/edk2/x64/OVMF_VARS.4m.fd

KERNEL_SRCS := $(shell find kernel -type f \( -name '*.ha' -o -name '*.s' -o -name '*.sc' \))
KERNEL := $(BUILD)/kernel.elf
LOADER := $(BUILD)/BOOTX64.EFI
LOADER_SIGNED := $(BUILD)/BOOTX64.SIGNED.EFI
ESP := $(BUILD)/esp.img
ISO := $(BUILD)/vela.iso

.PHONY: all image kernel loader signed keys iso run run-secureboot clean toolchain check-toolchain

all: image

toolchain:
	./tools/setup-toolchain.sh

check-toolchain:
	@test -x "$(HARE)" || (echo "Missing local Hare toolchain. Run: make toolchain"; exit 1)

kernel: $(KERNEL)

$(KERNEL): $(KERNEL_SRCS) | $(BUILD)
	@test -x "$(HARE)" || (echo "Missing local Hare toolchain. Run: make toolchain"; exit 1)
	HAREPATH="$(HAREPATH)" PATH="$(TC)/usr/bin:$$PATH" "$(HARE)" build -F -R -o "$@" "$(ROOT)/kernel/kmain"

$(BUILD)/loader.o: $(ROOT)/boot/loader.c | $(BUILD)
	$(CLANG) --target=x86_64-unknown-windows -std=c11 -O2 -ffreestanding -fno-stack-protector \
		-mno-red-zone -mno-stack-arg-probe -mno-sse -mno-mmx -Wall -Wextra \
		-Wno-unused-function -c "$<" -o "$@"

$(BUILD)/embed.o: $(ROOT)/boot/embed.S $(KERNEL) | $(BUILD)
	$(CLANG) --target=x86_64-unknown-windows -c "$<" -o "$@"

loader: $(LOADER)

$(LOADER): $(BUILD)/loader.o $(BUILD)/embed.o
	$(LLD_LINK) /nologo /machine:x64 /subsystem:efi_application /entry:efi_main /nodefaultlib \
		/out:"$@" "$(BUILD)/loader.o" "$(BUILD)/embed.o"

KEYS_STAMP := $(BUILD)/keys/db.key

keys: $(KEYS_STAMP)

$(KEYS_STAMP): tools/make-keys.sh | $(BUILD)
	./tools/make-keys.sh "$(BUILD)/keys"
	touch "$@"

signed: $(LOADER_SIGNED)

$(LOADER_SIGNED): $(LOADER) $(KEYS_STAMP)
	sbsign --key "$(BUILD)/keys/db.key" --cert "$(BUILD)/keys/db.crt" --output "$@" "$(LOADER)"
	sbverify --cert "$(BUILD)/keys/db.crt" "$(LOADER_SIGNED)"

$(ESP): $(LOADER_SIGNED) | $(BUILD)
	rm -f "$@"
	dd if=/dev/zero of="$@" bs=1M count=16 status=none
	mkfs.vfat -F 16 -n VELA "$@" >/dev/null
	mmd -i "$@" ::/EFI ::/EFI/BOOT
	mcopy -i "$@" "$(LOADER_SIGNED)" ::/EFI/BOOT/BOOTX64.EFI

iso: $(ISO)

$(ISO): $(ESP) | $(BUILD)
	rm -rf "$(BUILD)/iso_root"
	mkdir -p "$(BUILD)/iso_root"
	cp "$(ESP)" "$(BUILD)/iso_root/esp.img"
	# One ESP copy only: the El Torito EFI boot image at /esp.img.
	xorriso -as mkisofs -quiet -R -J -V "VELA" \
		-e esp.img -no-emul-boot \
		-o "$@" "$(BUILD)/iso_root"

image: $(ISO)

$(BUILD):
	mkdir -p "$@"

# Standard OVMF boot (Secure Boot off). Serial log goes to build/serial.log.
run: $(ISO) | $(BUILD)
	cp "$(OVMF_VARS)" "$(BUILD)/OVMF_VARS.fd"
	qemu-system-x86_64 -machine q35 -m 512M -smp 1 \
		-drive if=pflash,format=raw,unit=0,readonly=on,file="$(OVMF_CODE)" \
		-drive if=pflash,format=raw,unit=1,file="$(BUILD)/OVMF_VARS.fd" \
		-cdrom "$(ISO)" -serial file:"$(BUILD)/serial.log" \
		-monitor unix:"$(BUILD)/monitor.sock",server=on,wait=off \
		-display gtk,show-tabs=off

run-secureboot: $(ISO) | $(BUILD)
	cp "$(OVMF_VARS)" "$(BUILD)/OVMF_VARS.sb.fd"
	./tools/enroll-secureboot-vars.sh "$(BUILD)/OVMF_VARS.sb.fd" "$(BUILD)/keys"
	qemu-system-x86_64 -machine q35,smm=on -m 512M -smp 1 \
		-global driver=cfi.pflash01,property=secure,value=on \
		-drive if=pflash,format=raw,unit=0,readonly=on,file="$(OVMF_SECBOOT_CODE)" \
		-drive if=pflash,format=raw,unit=1,file="$(BUILD)/OVMF_VARS.sb.fd" \
		-cdrom "$(ISO)" -serial file:"$(BUILD)/serial-sb.log" \
		-display gtk,show-tabs=off

clean:
	rm -rf "$(BUILD)"
