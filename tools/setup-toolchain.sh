#!/usr/bin/env bash
# Copyright (C) 2026 Vela OS contributors
# Licensed under the Open Software License version 3.0 (OSL-3.0).
# SPDX-License-Identifier: OSL-3.0
# Stage the pinned small Hare 0.26.3 + harec 0.26.3 + QBE 1.3 toolchain locally,
# without root. Downloads exact Arch Linux x86_64 packages from the Arch Linux
# Archive and verifies their SHA-256 digests before extracting.
# For non-x86_64 hosts or source builds, follow the upstream bootstrap guide:
# https://harelang.org/documentation/install/bootstrap.html
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TC="$ROOT/.toolchain"
mkdir -p "$TC/pkg" "$TC/root"

# name|pkgver|sha256 (qbe 1.3-1, harec 0.26.3-1, hare 0.26.3-1)
PACKAGES=(
  "qbe|1.3-1|ef3ea9b069d66a0b3aad104862fe183d72106ee8b8d40dd895d6fd6f4a0f8af8"
  "harec|0.26.3-1|3f8f3a704197986d268ed05782473817066cb816572236eb2ba3548cf1c07ecc"
  "hare|0.26.3-1|e2d5266d7188ceb9a0c30cda97e3b3bf92b7e7b2ac2ba1f417a43207ad34430c"
)

for entry in "${PACKAGES[@]}"; do
  IFS='|' read -r p ver sha <<< "$entry"
  pkg="$p-$ver-x86_64.pkg.tar.zst"
  dest="$TC/pkg/$pkg"
  if [[ ! -f "$dest" ]] || ! printf '%s  %s\n' "$sha" "$dest" | sha256sum -c --status -; then
    url="https://archive.archlinux.org/packages/${p:0:1}/$p/$pkg"
    echo "[toolchain] downloading $pkg"
    curl -fsSL --retry 3 -o "$dest.tmp" "$url"
    printf '%s  %s\n' "$sha" "$dest.tmp" | sha256sum -c -
    mv "$dest.tmp" "$dest"
  fi
done

for entry in "${PACKAGES[@]}"; do
  IFS='|' read -r p ver sha <<< "$entry"
  tar --zstd -xf "$TC/pkg/$p-$ver-x86_64.pkg.tar.zst" -C "$TC/root"
done
echo "[toolchain] Hare 0.26.3 + harec 0.26.3 + QBE 1.3 ready under $TC/root"
"$TC/root/usr/bin/hare" version
