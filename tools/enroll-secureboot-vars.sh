#!/usr/bin/env bash
# Copyright (C) 2026 Vela OS contributors
# Licensed under the Open Software License version 3.0 (OSL-3.0).
# SPDX-License-Identifier: OSL-3.0
# Enroll the lab certs into a blank OVMF variable store and enable Secure Boot.
set -euo pipefail
VARS="${1:?usage: enroll-secureboot-vars.sh VARS_FILE KEYS_DIR}"
KEYS="${2:?usage: enroll-secureboot-vars.sh VARS_FILE KEYS_DIR}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
GUID="$(cat /proc/sys/kernel/random/uuid)"

# Start from the factory OVMF_VARS relative to this script when given a copy.
# The caller passes an already-copied blank OVMF_VARS file.
virt-fw-vars --input "$VARS" --output "$TMP/vars.sb.fd" --print \
  --set-pk "$GUID" "$KEYS/PK.crt" \
  --add-kek "$GUID" "$KEYS/KEK.crt" \
  --add-db "$GUID" "$KEYS/db.crt" \
  --no-microsoft --microsoft-kek none --sb >/dev/null
mv "$TMP/vars.sb.fd" "$VARS"
echo "[secureboot] enrolled lab PK/KEK/db and enabled Secure Boot in $VARS"
