#!/usr/bin/env bash
# Copyright (C) 2026 Vela OS contributors
# Licensed under the Open Software License version 3.0 (OSL-3.0).
# SPDX-License-Identifier: OSL-3.0
# Verify the single-ESP ISO invariant: one 16 MiB El Torito UEFI image at
# /esp.img, no appended system area/GPT partition, and only the expected files.
set -euo pipefail

ISO="${1:-build/vela.iso}"
[[ -f "$ISO" ]] || { echo "check-iso: missing $ISO" >&2; exit 1; }

fail() { echo "check-iso FAILED: $*" >&2; exit 1; }

FILES="$(xorriso -indev "$ISO" -find 2>/dev/null | LC_ALL=C sort)"
EXPECTED="$(printf "%s\n" "'.'" "'./boot.catalog'" "'./esp.img'" | LC_ALL=C sort)"
[[ "$FILES" == "$EXPECTED" ]] || fail "unexpected ISO file list: $FILES"

SYS="$(xorriso -indev "$ISO" -report_system_area plain 2>/dev/null)"
[[ -z "$SYS" ]] || fail "unexpected system area (appended partition?): $SYS"

ET="$(xorriso -indev "$ISO" -report_el_torito plain 2>/dev/null)"
[[ "$(grep -c '^El Torito boot img' <<< "$ET")" -eq 1 ]] \
  || fail "expected exactly one El Torito boot image"
grep -Eq '^El Torito boot img *: *1 +UEFI +y +none +0x0000 +0x00 +32768 +[0-9]+$' <<< "$ET" \
  || fail "El Torito image is not one 16 MiB UEFI image"
[[ "$(grep -c '^El Torito img path' <<< "$ET")" -eq 1 ]] \
  || fail "expected exactly one El Torito image path"
grep -Eq '^El Torito img path *: *1 +/esp\.img$' <<< "$ET" \
  || fail "El Torito path is not /esp.img"

echo "check-iso OK: one 16 MiB El Torito UEFI image at /esp.img, no system area"
