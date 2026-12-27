#!/usr/bin/env bats
# Contract: Fluorite identity and the bootc/composefs rootfs layout.
#
# build/80-finalize.sh owns /usr/lib/os-release branding and the final
# ostree-backed composefs layout. FINALIZE_ROOT directs all of its writes into
# a disposable sandbox so the assertions execute the real script rather than
# inspecting its text.
#
# Run with: bats tests/contract/00-image-info_test.bats

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"
FINALIZE_SRC="${SCRIPT_DIR}/../../build/80-finalize.sh"

setup() {
    TEST_ROOT="${BATS_TEST_TMPDIR:-${BATS_TMPDIR}}/fluorite-identity.${BATS_TEST_NUMBER:-0}.$$"
    SANDBOX="${TEST_ROOT}/root"
    OS_RELEASE="${SANDBOX}/usr/lib/os-release"

    mkdir -p "${SANDBOX}/etc" "${SANDBOX}/usr/lib/sysimage/pacman" \
        "${SANDBOX}/usr/lib/sysimage/cache/pacman/pkg" \
        "${SANDBOX}/var/cache" "${SANDBOX}/boot"
    printf 'Fluorite base os-release\n' >"${OS_RELEASE}"
    printf 'stale cache\n' >"${SANDBOX}/usr/lib/sysimage/cache/pacman/pkg/stale.pkg"
    printf 'root ALL=(ALL:ALL) ALL\n' >"${SANDBOX}/etc/sudoers"

    export FINALIZE_ROOT="${SANDBOX}"
    unset VARIANT
}

teardown() {
    rm -rf "${TEST_ROOT}"
}

run_finalize() {
    run bash "${FINALIZE_SRC}"
}

@test "identity: finalize writes Fluorite branding with the Arch ID" {
    run_finalize
    [ "$status" -eq 0 ]

    grep -q '^NAME="Fluorite"$' "${OS_RELEASE}"
    grep -q '^PRETTY_NAME="Fluorite (Arch Linux)"$' "${OS_RELEASE}"
    grep -q '^ID=fluorite$' "${OS_RELEASE}"
    grep -q '^ID_LIKE=arch$' "${OS_RELEASE}"
    grep -q '^HOME_URL="https://github.com/HuntedRaven7/Fluorite"$' "${OS_RELEASE}"
    grep -q '^SUPPORT_URL="https://github.com/HuntedRaven7/Fluorite/issues"$' "${OS_RELEASE}"
    grep -q '^BUG_REPORT_URL="https://github.com/HuntedRaven7/Fluorite/issues"$' "${OS_RELEASE}"
    grep -q '^LOGO=fluorite$' "${OS_RELEASE}"
}

@test "identity: no Fedora, Silverblue, Debian or finpilot branding remains" {
    run_finalize
    [ "$status" -eq 0 ]

    ! grep -qiE 'fedora|silverblue|debian|finpilot|projectbluefin' "${OS_RELEASE}"
}

@test "identity: VARIANT_ID records the selected variant when supplied" {
    VARIANT="workstation-nvidia" run_finalize
    [ "$status" -eq 0 ]
    grep -q '^VARIANT_ID=workstation-nvidia$' "${OS_RELEASE}"
}

@test "identity: /etc/os-release points at /usr/lib/os-release" {
    run_finalize
    [ "$status" -eq 0 ]
    [ "$(readlink "${SANDBOX}/etc/os-release")" = "/usr/lib/os-release" ]
}

@test "rootfs: /ostree is a relative symlink to sysroot/ostree and composefs is enabled" {
    run_finalize
    [ "$status" -eq 0 ]

    [ -d "${SANDBOX}/sysroot" ]
    [ "$(readlink "${SANDBOX}/ostree")" = "sysroot/ostree" ]
    [ -f "${SANDBOX}/usr/lib/ostree/prepare-root.conf" ]
    grep -q '^\[composefs\]$' "${SANDBOX}/usr/lib/ostree/prepare-root.conf"
    grep -qx 'enabled = true' "${SANDBOX}/usr/lib/ostree/prepare-root.conf"
}

@test "rootfs: mutable directories are symlinked under /var" {
    run_finalize
    [ "$status" -eq 0 ]

    [ "$(readlink "${SANDBOX}/home")" = "var/home" ]
    [ "$(readlink "${SANDBOX}/root")" = "var/roothome" ]
    [ "$(readlink "${SANDBOX}/opt")" = "var/opt" ]
    [ "$(readlink "${SANDBOX}/mnt")" = "var/mnt" ]
    [ "$(readlink "${SANDBOX}/srv")" = "var/srv" ]
    [ "$(readlink "${SANDBOX}/usr/local")" = "../var/usrlocal" ]
}

@test "rootfs: /boot is empty and machine-id is uninitialized" {
    run_finalize
    [ "$status" -eq 0 ]

    [ -z "$(find "${SANDBOX}/boot" -mindepth 1 -print -quit)" ]
    [ "$(<"${SANDBOX}/etc/machine-id")" = "uninitialized" ]
}

@test "rootfs: pacman sysimage DB survives while stale package cache is removed" {
    run_finalize
    [ "$status" -eq 0 ]

    [ -d "${SANDBOX}/usr/lib/sysimage/pacman" ]
    [ ! -e "${SANDBOX}/usr/lib/sysimage/cache/pacman/pkg/stale.pkg" ]
}

@test "rootfs: finalize is idempotent and leaves exactly one branding block" {
    run_finalize
    [ "$status" -eq 0 ]
    run_finalize
    [ "$status" -eq 0 ]

    run grep -c '^ID=fluorite$' "${OS_RELEASE}"
    [ "$output" -eq 1 ]
    [ "$(readlink "${SANDBOX}/ostree")" = "sysroot/ostree" ]
}
