#!/usr/bin/env bash
# Guest-side helpers for Fluorite QEMU E2E checks.
# Copied into /tmp/fluorite-e2e/common.sh and sourced by the other guest scripts.

E2E_GUEST_FAILURES=0
E2E_GUEST_WARNINGS=0

e2e_check() {
    local desc="$1"
    shift
    if "$@"; then
        printf 'PASS: %s\n' "${desc}"
        return 0
    fi
    printf 'FAIL: %s\n' "${desc}" >&2
    E2E_GUEST_FAILURES=$((E2E_GUEST_FAILURES + 1))
    return 1
}

e2e_info() {
    printf 'INFO: %s\n' "$*"
}

# Best-effort guest check: warns unless E2E_REQUIRE_GPU=1.
e2e_best_effort() {
    local desc="$1"
    shift
    if "$@"; then
        printf 'PASS: %s\n' "${desc}"
        return 0
    fi
    if [[ "${E2E_REQUIRE_GPU:-0}" == "1" ]]; then
        printf 'FAIL: %s (required GPU hardware check)\n' "${desc}" >&2
        E2E_GUEST_FAILURES=$((E2E_GUEST_FAILURES + 1))
    else
        printf 'WARN: %s (best-effort without GPU hardware)\n' "${desc}" >&2
        E2E_GUEST_WARNINGS=$((E2E_GUEST_WARNINGS + 1))
    fi
    return 0
}

e2e_wait_for() {
    local timeout="$1"
    shift
    local start=${SECONDS}
    while ((SECONDS - start < timeout)); do
        if "$@" >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
    done
    return 1
}

e2e_finish() {
    printf 'Guest checks: %d failure(s), %d warning(s)\n' \
        "${E2E_GUEST_FAILURES}" "${E2E_GUEST_WARNINGS}"
    if ((E2E_GUEST_FAILURES > 0)); then
        exit 1
    fi
    exit 0
}

# Compare installed pacman packages against build/pins*.env (uploaded by the host
# as a merged `name version` map), and require the variant's core packages to be
# installed at their exact pinned versions. Mutually exclusive variant pins (RC
# vs LTS kernel, NVIDIA on non-GPU variants, workstation vs server stacks) are
# filtered out by the host when building pins.required.
pins_match() {
    local pins_file="${1:-/tmp/fluorite-e2e/pins.expected}"
    local required_file="${2:-/tmp/fluorite-e2e/pins.required}"
    local current drift name pinned installed
    [[ -f "${pins_file}" && -f "${required_file}" ]] || {
        printf 'pins files missing: %s, %s\n' "${pins_file}" "${required_file}" >&2
        return 1
    }
    current=$(mktemp)
    drift=$(mktemp)
    trap 'rm -f "${current}" "${drift}"' RETURN

    pacman -Q | sort >"${current}"
    if [[ ! -s "${pins_file}" ]]; then
        printf 'no pins parsed from %s\n' "${pins_file}" >&2
        return 1
    fi

    # Every installed package that has a pin must match that exact version.
    awk 'NR==FNR { pin[$1]=$2; next } ($1 in pin) && $2 != pin[$1] {
        printf "%s: expected %s, installed %s\n", $1, pin[$1], $2
        bad=1
    } END { exit bad }' "${pins_file}" "${current}" >"${drift}" || {
        printf 'pacman -Q drift vs build/pins*.env:\n' >&2
        cat "${drift}" >&2
        return 1
    }

    # Required packages for this variant must be installed at their pinned version.
    while read -r name; do
        [[ -n "${name}" ]] || continue
        pinned=$(awk -v n="${name}" '$1 == n { print $2; exit }' "${pins_file}")
        installed=$(awk -v n="${name}" '$1 == n { print $2; exit }' "${current}")
        if [[ -z "${pinned}" ]]; then
            printf 'no pin found for required package %s\n' "${name}" >&2
            return 1
        fi
        if [[ "${installed}" != "${pinned}" ]]; then
            printf 'required package %s: expected %s, installed %s\n' \
                "${name}" "${pinned}" "${installed:-missing}" >&2
            return 1
        fi
    done <"${required_file}"

    e2e_info "$(( $(wc -l <"${current}") )) installed packages checked against build/pins*.env; $(wc -l <"${required_file}") required pins present"
}

# Check that the booted deployment uses composefs and fs-verity.
composefs_and_verity() {
    local root_fstype findmnt_all verity_file
    root_fstype=$(findmnt -no FSTYPE / || true)
    findmnt_all=$(findmnt -no FSTYPE,OPTIONS -R / 2>/dev/null || true)
    e2e_info "root FSTYPE=${root_fstype}; mounts:"
    findmnt -R / || true

    if [[ "${root_fstype}" == *composefs* ]] || [[ "${findmnt_all}" == *composefs* ]]; then
        e2e_info "composefs mount detected"
    elif [[ -d /sysroot/ostree ]] \
        && grep -qx 'enabled = true' /usr/lib/ostree/prepare-root.conf 2>/dev/null \
        && bootc status --json >/dev/null 2>&1; then
        e2e_info "ostree-backed composefs layout detected (/sysroot/ostree, prepare-root.conf enabled)"
    else
        printf 'neither a composefs mount nor an ostree-backed composefs layout found\n' >&2
        return 1
    fi

    verity_file=$(find /sysroot/ostree /usr/lib/ostree -maxdepth 5 -type f -name '*.file' -print -quit 2>/dev/null || true)
    if [[ -n "${verity_file}" ]] && lsattr "${verity_file}" 2>/dev/null | grep -q 'v'; then
        e2e_info "fs-verity enabled on ${verity_file}"
        return 0
    fi
    if [[ "${findmnt_all}" == *verity* ]]; then
        e2e_info "fs-verity mount option detected"
        return 0
    fi
    printf 'no fs-verity evidence found (checked lsattr on ostree content files and mount options)\n' >&2
    return 1
}

# Verify /etc and /var are writable and that their contents persist across reboots.
writable_etc_var() {
    local marker="${E2E_MARKER_NAME:-fluorite-e2e}"
    local etc_marker="/etc/.${marker}"
    local var_marker="/var/.${marker}"
    local etc_note="/etc/${marker}.note"
    local var_note="/var/${marker}.note"
    local expected
    expected=$(cat "/var/${marker}.expected" 2>/dev/null || true)

    if [[ -n "${expected}" ]]; then
        [[ "$(cat "${etc_marker}" 2>/dev/null || true)" == "${expected}" ]] || {
            printf '/etc marker missing or changed across reboot\n' >&2
            return 1
        }
        [[ "$(cat "${var_marker}" 2>/dev/null || true)" == "${expected}" ]] || {
            printf '/var marker missing or changed across reboot\n' >&2
            return 1
        }
    fi
    printf '%s\n' "${expected:-$(cat /proc/sys/kernel/random/boot_id)}" >"${etc_marker}"
    printf '%s\n' "${expected:-$(cat /proc/sys/kernel/random/boot_id)}" >"${var_marker}"
    printf 'writable\n' >"${etc_note}"
    printf 'writable\n' >"${var_note}"
    e2e_info "/etc and /var writable; markers recorded"
}

machine_id_valid() {
    local id
    [[ -f /etc/machine-id ]] || { printf '/etc/machine-id missing\n' >&2; return 1; }
    id=$(cat /etc/machine-id)
    [[ "${id}" =~ ^[0-9a-f]{32}$ ]] || {
        printf '/etc/machine-id is not a generated 32-char hex id: %s\n' "${id}" >&2
        return 1
    }
    e2e_info "/etc/machine-id=${id}"
}
