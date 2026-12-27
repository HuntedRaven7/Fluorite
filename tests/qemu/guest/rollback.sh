#!/usr/bin/env bash
# Perform the rollback half of the upgrade/rollback test.
# Usage: rollback.sh
set -euo pipefail

bootc status --json >/tmp/fluorite-e2e/status-pre-rollback.json
echo "Rolling back to the previous deployment"
timeout 600 bootc rollback
bootc status --json >/tmp/fluorite-e2e/status-post-rollback.json
grep -E '"(imageref|digest)"' /tmp/fluorite-e2e/status-post-rollback.json | head -n 10 || true
