#!/usr/bin/env bash
# Checks common to all four Fluorite variants.
# Usage: check-base.sh [pins-file]
set -euo pipefail
export SHELLOPTS
# shellcheck source=tests/qemu/guest/common.sh
source /tmp/fluorite-e2e/common.sh

pins_file="${1:-/tmp/fluorite-e2e/pins.expected}"
required_file="${2:-/tmp/fluorite-e2e/pins.required}"

e2e_check "composefs root mount and fs-verity state" composefs_and_verity
e2e_check "bootc status reports a booted deployment" bash -c '
    bootc status --json >/tmp/fluorite-e2e/bootc-status.json
    grep -qE "\"booted\"[[:space:]]*:[[:space:]]*\{" /tmp/fluorite-e2e/bootc-status.json
'
e2e_check "pacman -Q matches build/pins*.env" pins_match "${pins_file}" "${required_file}"
e2e_check "uupd --dry-run succeeds" bash -c '
    timeout 180 uupd --dry-run
'
e2e_check "ujust --list succeeds" bash -c '
    timeout 60 ujust --list | grep -q .
'
e2e_check "/etc and /var are writable and persistent" writable_etc_var
e2e_check "machine-id generated" machine_id_valid

e2e_finish
