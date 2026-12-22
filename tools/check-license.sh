#!/usr/bin/env bash
# Copyright (C) 2026 Vela OS contributors
# Licensed under the Open Software License version 3.0 (OSL-3.0).
# SPDX-License-Identifier: OSL-3.0
# Verify the Vela OS license layout: exact OSL-3.0 text, project file headers,
# MPL-2.0 runtime exceptions, public-domain font, and no stale project-MIT text.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

LICENSE_SHA="9329b26bc40104b49da35be76b7e972dada9f2561ca19d17aed4801bf5e1623c"
MPL_SHA="66a3107d5ad6a058aab753eaac2047ccb2ed0e39465dd0fe5844da3e300d5172"

fail() { echo "license check FAILED: $*" >&2; exit 1; }

[[ "$(sha256sum LICENSE | awk '{print $1}')" == "$LICENSE_SHA" ]] \
  || fail "LICENSE does not match the pinned OSL-3.0 text"
[[ "$(sha256sum third_party/MPL-2.0.txt | awk '{print $1}')" == "$MPL_SHA" ]] \
  || fail "third_party/MPL-2.0.txt does not match the pinned MPL-2.0 text"

EXPECTED_OSL=".github/workflows/ci.yml
.github/workflows/codeql.yml
Makefile
boot/embed.S
boot/loader.c
kernel/acpi/acpi.ha
kernel/boot/boot.ha
kernel/caps/caps.ha
kernel/cpu/apic.ha
kernel/cpu/cpu.ha
kernel/cpu/info.ha
kernel/cpu/isr.s
kernel/cpu/tss.s
kernel/dev/cmos.ha
kernel/dev/dev.ha
kernel/dev/queue.ha
kernel/fs/fs.ha
kernel/gfx/gfx.ha
kernel/klog/klog.ha
kernel/kmain/main.ha
kernel/mem/mem.ha
kernel/mem/pagetables.s
kernel/rt/alloc.ha
kernel/rt/hare.sc
kernel/rt/start.ha
kernel/rt/start.s
kernel/shell/shell.ha
kernel/text/text.ha
kernel/ui/ui.ha
kernel/x86/native.s
kernel/x86/x86.ha
tools/check-iso.sh
tools/check-license.sh
tools/enroll-secureboot-vars.sh
tools/make-keys.sh
tools/setup-toolchain.sh"

ACTUAL_OSL="$(grep -l 'SPDX-License-Identifier: OSL-3.0' Makefile boot/loader.c boot/embed.S \
  $(find kernel -type f ! -name font.ha) $(find .github/workflows -type f -name '*.yml') \
  tools/*.sh | LC_ALL=C sort)"
[[ "$ACTUAL_OSL" == "$EXPECTED_OSL" ]] || {
  echo "Expected OSL-3.0 files:" >&2; echo "$EXPECTED_OSL" >&2
  echo "Actual OSL-3.0 files:" >&2; echo "$ACTUAL_OSL" >&2
  fail "OSL-3.0 file set changed"
}
OSL_COUNT="$(printf '%s\n' "$ACTUAL_OSL" | wc -l | tr -d ' ')"

while IFS= read -r f; do
  grep -q 'Copyright (C) 2026 Vela OS contributors' "$f" || fail "missing copyright notice in $f"
  grep -q 'Licensed under the Open Software License version 3.0' "$f" || fail "missing OSL notice in $f"
done <<< "$ACTUAL_OSL"

MPL_FILES=(ensure heap malloc memcpy memfunc_ptr memmove memset strcmp)
for n in "${MPL_FILES[@]}"; do
  f="kernel/rt/$n.ha"
  grep -q '^// SPDX-License-Identifier: MPL-2.0$' "$f" || fail "$f must keep its MPL-2.0 header"
done
[[ "$(grep -l '^// SPDX-License-Identifier: MPL-2.0$' kernel/rt/*.ha | wc -l | tr -d ' ')" == "8" ]] \
  || fail "expected exactly 8 MPL-2.0 runtime files"

grep -q 'Public Domain' third_party/font8x8/README || fail "font8x8 README lost its Public Domain notice"
grep -q 'Public Domain' kernel/gfx/font.ha || fail "kernel/gfx/font.ha lost its Public Domain notice"

for d in README.md docs/ARCHITECTURE.md docs/RESEARCH.md docs/SECURE-BOOT.md docs/HARDWARE-TARGET.md; do
  grep -q 'Copyright (C) 2026 Vela OS contributors' "$d" || fail "missing copyright/license notice in $d"
  grep -q 'Open Software License version 3.0' "$d" || fail "missing OSL-3.0 notice in $d"
done

grep -q 'docs/screenshot.png' NOTICE || fail "NOTICE must cover docs/screenshot.png"
grep -q 'OSL-3.0' README.md || fail "README must state OSL-3.0"

if grep -RInE 'Vela project code.*MIT|MIT license for Vela|Vela project code is provided under the MIT' \
  README.md docs kernel/fs/fs.ha 2>/dev/null; then
  fail "stale project-MIT claim found"
fi

echo "license check OK: OSL-3.0 ($LICENSE_SHA); $OSL_COUNT project files; 8 MPL-2.0 runtime files; public-domain font8x8"
