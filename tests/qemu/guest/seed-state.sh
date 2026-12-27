#!/usr/bin/env bash
# Write persistent /etc and /var markers and record the current machine-id.
# Usage: seed-state.sh <marker-value>
set -euo pipefail
value="$1"
printf '%s\n' "${value}" >"/var/.fluorite-e2e.expected"
printf '%s\n' "${value}" >/etc/.fluorite-e2e
printf '%s\n' "${value}" >/var/.fluorite-e2e
printf 'writable\n' >/etc/fluorite-e2e.note
printf 'writable\n' >/var/fluorite-e2e.note
printf 'machine-id: %s\n' "$(cat /etc/machine-id)"
printf 'seed: %s\n' "${value}"
