#!/usr/bin/env bash
# Checks for the Fluorite server variant (also invoked by server-nvidia).
set -euo pipefail
export SHELLOPTS
# shellcheck source=tests/qemu/guest/common.sh
source /tmp/fluorite-e2e/common.sh

e2e_check "SSH daemon is active" bash -c '
    systemctl is-active --quiet sshd
'
e2e_check "ujust configure-firewall applies nftables rules" bash -c '
    timeout 180 ujust configure-firewall
    systemctl is-active --quiet nftables
    nft list ruleset | grep -q "table inet"
'
e2e_check "nft list ruleset shows input policy" bash -c '
    nft list ruleset | grep -qE "chain input|policy (drop|accept)"
'
e2e_check "ujust configure-docker enables Docker" bash -c '
    timeout 180 ujust configure-docker
    systemctl is-active --quiet docker
'
e2e_check "docker run --rm hello-world succeeds" bash -c '
    timeout 300 docker run --rm hello-world
'
e2e_check "zpool version works" bash -c '
    zpool version
'
e2e_check "modprobe zfs loads the ZFS module" bash -c '
    modprobe zfs
    lsmod | grep -q "^zfs "
'

e2e_finish
