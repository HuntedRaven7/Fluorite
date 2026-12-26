#!/usr/bin/env bats
# Contract: exactly one pinned kernel flavor per variant, with a reproducible
# initramfs and variant-gated ZFS/NVIDIA kernel modules and kargs.
#
# Run with: bats tests/template/20-kernel-and-initramfs_test.bats

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
KERNEL="${REPO_ROOT}/build/20-kernel.sh"
INITRAMFS="${REPO_ROOT}/build/70-initramfs.sh"
PIN_KERNEL="${REPO_ROOT}/build/pins-kernel.env"
PKGBUILD="${REPO_ROOT}/packaging/linux-rc/PKGBUILD"

@test "kernel: pins define the workstation RC and server LTS stacks" {
    grep -q '^linux-rc=7\.4rc7-1$' "${PIN_KERNEL}"
    grep -q '^linux-rc-headers=7\.4rc7-1$' "${PIN_KERNEL}"
    grep -q '^linux-lts=6\.18\.71-2$' "${PIN_KERNEL}"
    grep -q '^linux-lts-headers=6\.18\.71-2$' "${PIN_KERNEL}"
    grep -q '^zfs-linux-lts=2\.4\.5_6\.18\.71\.2-1$' "${PIN_KERNEL}"
}

@test "kernel: the RC package is built from this repository's own PKGBUILD" {
    grep -q '^pkgbase=linux-rc$' "${PKGBUILD}"
    grep -q 'linux-rc-headers' "${PKGBUILD}"
    grep -q 'git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git' "${PKGBUILD}"
    grep -Fq '/ctx/build/20-kernel.sh' "${REPO_ROOT}/Containerfile"
    grep -Fq 'AS kernel-rc' "${REPO_ROOT}/Containerfile"
}

@test "kernel: workstation variants install only linux-rc and server variants only linux-lts" {
    grep -A3 'workstation|workstation-nvidia)' "${KERNEL}" | grep -q 'WANTED\[linux-rc\]'
    grep -A5 'server|server-nvidia)' "${KERNEL}" | grep -q 'WANTED\[linux-lts\]'
    grep -Fq "kernel_name_pattern='^(linux|linux-headers|linux-lts" "${KERNEL}"
    grep -Fq '/usr/lib/fluorite/kernel-version' "${KERNEL}"
}

@test "kernel: ZFS module is required only on server variants" {
    grep -q 'if \[\[ "\${VARIANT}" == server\* \]\]' "${KERNEL}"
    grep -q 'zfs kernel module not found' "${KERNEL}"
    grep -q 'add_dracutmodules+=" zfs "' "${INITRAMFS}"
}

@test "kernel: NVIDIA kargs and dracut modules are gated on *-nvidia" {
    grep -q 'if \[\[ "\${VARIANT}" == \*-nvidia \]\]' "${KERNEL}"
    grep -q 'nvidia-drm.modeset=1' "${KERNEL}"
    grep -q 'if \[\[ "\${VARIANT}" == \*-nvidia \]\]' "${INITRAMFS}"
}

@test "initramfs: dracut is reproducible, uncompressed-hostonly, zstd and bootc-aware" {
    grep -q 'DRACUT_NO_XATTR=1' "${INITRAMFS}"
    grep -q -- '--no-hostonly' "${INITRAMFS}"
    grep -q -- '--reproducible' "${INITRAMFS}"
    grep -q -- '--zstd' "${INITRAMFS}"
    grep -q 'add_dracutmodules+=" bootc "' "${INITRAMFS}"
    grep -q 'initramfs.img' "${INITRAMFS}"
}

@test "kernel: /boot is emptied and bootupd is installed" {
    grep -q '/boot stays empty' "${KERNEL}"
    grep -q 'bootupd' "${KERNEL}"
}
