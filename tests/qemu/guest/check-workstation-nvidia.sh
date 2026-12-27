#!/usr/bin/env bash
# Checks for the Fluorite workstation-nvidia variant.
set -euo pipefail
export SHELLOPTS
# shellcheck source=tests/qemu/guest/common.sh
source /tmp/fluorite-e2e/common.sh

bash /tmp/fluorite-e2e/check-workstation.sh || exit 1

kver=$(uname -r)
e2e_check "nvidia-smi binary is installed" bash -c 'command -v nvidia-smi >/dev/null'
# SC2016: single-quoted script is sent to the guest via bash -c; $1 and awk $1
# are expanded remotely inside the VM, not by this local script.
# shellcheck disable=SC2016
e2e_check "modinfo -F vermagic nvidia matches running kernel (${kver})" bash -c '
    running=$1
    vermagic=$(modinfo -F vermagic nvidia | awk "{print \$1}" | head -n 1)
    echo "running: ${running}; vermagic: ${vermagic}"
    [[ "${running}" == "${vermagic}" ]]
' _ "${kver}"
# shellcheck disable=SC2016
e2e_best_effort "nvidia-smi reports a GPU" bash -c '
    timeout 60 nvidia-smi
'
e2e_best_effort "GPU DRM/modeset in dmesg" bash -c '
    journalctl -k --no-pager | grep -iE "nvidia.*(modeset|drm)|nvidia_uvm" | head -n 10
'

e2e_finish
