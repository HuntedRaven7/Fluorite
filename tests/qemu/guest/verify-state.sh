#!/usr/bin/env bash
# Verify persistence (/etc, /var, machine-id) and package pins after a reboot,
# update, or rollback.
# Usage: verify-state.sh <expected-machine-id> <pins-file> [required-pins-file]
set -euo pipefail
export SHELLOPTS
# shellcheck source=common.sh
source /tmp/fluorite-e2e/common.sh

expected_id="$1"
pins_file="$2"
required_file="${3:-/tmp/fluorite-e2e/pins.required}"

e2e_check "/etc and /var changes persisted" writable_etc_var
e2e_check "machine-id is unchanged and valid" bash -c '
    expected=$1
    id=$(cat /etc/machine-id 2>/dev/null || true)
    [[ "${id}" =~ ^[0-9a-f]{32}$ && "${id}" == "${expected}" ]]
' _ "${expected_id}"
e2e_check "pacman -Q still matches build/pins*.env" pins_match "${pins_file}" "${required_file}"
e2e_check "bootc status reports a booted deployment" bash -c '
    bootc status --json >/tmp/fluorite-e2e/bootc-status.json
    grep -qE "\"booted\"[[:space:]]*:[[:space:]]*\{" /tmp/fluorite-e2e/bootc-status.json
'

e2e_finish
