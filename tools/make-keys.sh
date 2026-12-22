#!/usr/bin/env bash
# Copyright (C) 2026 Vela OS contributors
# Licensed under the Open Software License version 3.0 (OSL-3.0).
# SPDX-License-Identifier: OSL-3.0
# Generate a throwaway local Secure Boot key hierarchy (PK, KEK, db).
# These keys are for development and test VMs only. Protect real signing keys.
set -euo pipefail
OUT="${1:?usage: make-keys.sh OUT_DIR}"
mkdir -p "$OUT"
if [[ -f "$OUT/db.key" && -f "$OUT/db.crt" && -f "$OUT/PK.crt" && -f "$OUT/KEK.crt" ]]; then
  exit 0
fi
for n in PK KEK db; do
  openssl req -new -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$OUT/$n.key" -out "$OUT/$n.crt" -subj "/CN=Vela Lab $n" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,digitalSignature,keyCertSign,cRLSign" >/dev/null 2>&1
  openssl x509 -in "$OUT/$n.crt" -outform DER -out "$OUT/$n.cer"
done
echo "[keys] generated lab PK/KEK/db under $OUT"
