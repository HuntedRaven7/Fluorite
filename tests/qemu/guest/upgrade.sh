#!/usr/bin/env bash
# Perform the update half of the upgrade/rollback test.
# Usage: upgrade.sh [second-image-ref]
# Optional env: E2E_UPDATER=auto|uupd|bootc (default: auto -> uupd when present).
set -euo pipefail

update_ref="${1:-}"
updater="${E2E_UPDATER:-auto}"

bootc status --json >/tmp/fluorite-e2e/status-before.json
if [[ -n "${update_ref}" ]]; then
    echo "Switching bootc origin to ${update_ref}"
    timeout 600 bootc switch "${update_ref}"
fi

if [[ "${updater}" == "auto" ]] && command -v uupd >/dev/null 2>&1; then
    updater="uupd"
fi

case "${updater}" in
    uupd)
        echo "Updating via uupd --apply"
        timeout 900 uupd --apply
        ;;
    bootc)
        echo "Updating via bootc upgrade"
        timeout 900 bootc upgrade
        ;;
    *)
        echo "unknown updater: ${updater}" >&2
        exit 1
        ;;
esac

bootc status --json >/tmp/fluorite-e2e/status-after.json
grep -E '"(imageref|digest)"' /tmp/fluorite-e2e/status-after.json | head -n 10 || true
