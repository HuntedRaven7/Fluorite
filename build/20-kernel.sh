#!/usr/bin/env bash
# Phase 20: install exactly one pinned kernel stack, bootloader and kernel args.
#
# Workstation (workstation, workstation-nvidia):
#   pacman -U the linux-rc / linux-rc-headers packages produced by this repo's
#   packaging/linux-rc/PKGBUILD in the isolated kernel-rc builder stage.
#
# Server (server, server-nvidia):
#   pacman -S pinned linux-lts / linux-lts-headers, plus zfs-utils and the
#   zfs-linux-lts module built against that exact LTS kernel in the isolated
#   kernel-lts builder stage.
#
# Interface with the Containerfile:
#   * VARIANT must be set (server|server-nvidia|workstation|workstation-nvidia).
#   * /ctx/build/pins-kernel.env holds exact pkg=ver-rel pins.
#   * Built .pkg.tar.zst artifacts from builder stages are searched recursively
#     under KERNEL_PACKAGE_DIR (default /ctx/packages); subdirectories such as
#     /ctx/packages/linux-rc and /ctx/packages/zfs are supported.
#   * The single resolved kernel release is written to
#     /usr/lib/fluorite/kernel-version for build/70-initramfs.sh.
#   * /boot is kept empty; bootupd populates it on installed systems.
set -euo pipefail

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

case "${VARIANT:-}" in
    server|server-nvidia|workstation|workstation-nvidia) ;;
    *) die "VARIANT must be server, server-nvidia, workstation, or workstation-nvidia (got '${VARIANT:-}')" ;;
esac

PINS_FILE="${PINS_FILE:-/ctx/build/pins-kernel.env}"
PACKAGE_DIR="${KERNEL_PACKAGE_DIR:-/ctx/packages}"
[[ -f "${PINS_FILE}" ]] || die "missing kernel pins file: ${PINS_FILE}"

pin_value() {
    local key=$1 line pkg val
    while IFS= read -r line || [[ -n "${line}" ]]; do
        line="${line%%#*}"
        if [[ "${line}" =~ ^[[:space:]]*([A-Za-z0-9@._+:-]+)[[:space:]]*=[[:space:]]*([A-Za-z0-9._:+~-]+)[[:space:]]*$ ]]; then
            pkg="${BASH_REMATCH[1]}"
            val="${BASH_REMATCH[2]}"
            if [[ "${pkg}" == "${key}" ]]; then
                printf '%s\n' "${val}"
                return 0
            fi
        fi
    done < "${PINS_FILE}"
    die "missing pin for ${key} in ${PINS_FILE}"
}

find_built_pkg() {
    local pattern=$1 found
    [[ -d "${PACKAGE_DIR}" ]] || return 1
    found="$(find "${PACKAGE_DIR}" -type f -name "${pattern}" -print | sort | tail -n 1)"
    [[ -n "${found}" ]] || return 1
    printf '%s\n' "${found}"
}

check_version() {
    local pkg=$1 expected=$2 installed
    installed="$(pacman -Q "${pkg}" | awk '{print $2}')" \
        || die "expected ${pkg} to be installed"
    [[ "${installed}" == "${expected}" ]] \
        || die "pin drift for ${pkg}: expected ${expected}, installed ${installed}"
}

record_pin() {
    local pkg=$1 ver
    ver="$(pacman -Q "${pkg}" | awk '{print $2}')"
    mkdir -p /usr/lib/fluorite
    if ! grep -qE "^${pkg}=" /usr/lib/fluorite/pins.env 2>/dev/null; then
        printf '%s=%s\n' "${pkg}" "${ver}" >> /usr/lib/fluorite/pins.env
    fi
    if ! grep -qE "^[[:space:]]*IgnorePkg[[:space:]]*=.*(^|[[:space:]])${pkg}([[:space:]]|$)" /etc/pacman.conf; then
        awk -v pkg="${pkg}" '
            /^[[:space:]]*IgnorePkg[[:space:]]*=/ {
                if ($0 !~ ("(^|[[:space:]])" pkg "([[:space:]]|$)")) {
                    print $0 " " pkg
                    next
                }
            }
            { print }
        ' /etc/pacman.conf > /etc/pacman.conf.tmp
        mv /etc/pacman.conf.tmp /etc/pacman.conf
    fi
}

# Ensure bootupd from [gems] and the UEFI/BIOS bootloader packages are present.
pacman -S --needed --noconfirm bootupd grub shim-signed efibootmgr
bootupd_repo="$(pacman -Si bootupd | awk -F': *' '/^Repository/ { print $2; exit }')"
[[ "${bootupd_repo}" == "gems" ]] \
    || die "bootupd must resolve from [gems], got '${bootupd_repo}'"

declare -A WANTED=()
case "${VARIANT}" in
    workstation|workstation-nvidia)
        WANTED[linux-rc]="$(pin_value linux-rc)"
        WANTED[linux-rc-headers]="$(pin_value linux-rc-headers)"
        ;;
    server|server-nvidia)
        WANTED[linux-lts]="$(pin_value linux-lts)"
        WANTED[linux-lts-headers]="$(pin_value linux-lts-headers)"
        WANTED[zfs-utils]="$(pin_value zfs-utils)"
        WANTED[zfs-linux-lts]="$(pin_value zfs-linux-lts)"
        ;;
esac

# Only one kernel flavor may remain. Remove other Arch kernel/header packages
# before installing the chosen stack to avoid provides/conflict collisions.
kernel_name_pattern='^(linux|linux-headers|linux-lts|linux-lts-headers|linux-zen|linux-zen-headers|linux-hardened|linux-hardened-headers|linux-rc|linux-rc-headers)$'
obsolete=()
while read -r pkg; do
    if [[ "${pkg}" =~ ${kernel_name_pattern} ]] && [[ -z "${WANTED[$pkg]:-}" ]]; then
        obsolete+=("${pkg}")
    fi
done < <(pacman -Q)
if (( ${#obsolete[@]} > 0 )); then
    echo "==> Removing non-selected kernel packages: ${obsolete[*]}"
    pacman -Rdd --noconfirm "${obsolete[@]}"
fi

case "${VARIANT}" in
    workstation|workstation-nvidia)
        rc_kernel="$(find_built_pkg 'linux-rc-[0-9]*.pkg.tar*')" \
            || die "no built linux-rc package found under ${PACKAGE_DIR}"
        rc_headers="$(find_built_pkg 'linux-rc-headers-[0-9]*.pkg.tar*')" \
            || die "no built linux-rc-headers package found under ${PACKAGE_DIR}"
        echo "==> Installing ${rc_kernel} and ${rc_headers}"
        pacman -U --noconfirm "${rc_kernel}" "${rc_headers}"
        ;;
    server|server-nvidia)
        pacman -S --needed --noconfirm \
            "linux-lts=${WANTED[linux-lts]}" \
            "linux-lts-headers=${WANTED[linux-lts-headers]}"
        zfs_utils_pkg="$(find_built_pkg 'zfs-utils-[0-9]*.pkg.tar*' || true)"
        if [[ -n "${zfs_utils_pkg}" ]]; then
            echo "==> Installing ${zfs_utils_pkg}"
            pacman -U --noconfirm "${zfs_utils_pkg}"
        else
            pacman -S --needed --noconfirm "zfs-utils=${WANTED[zfs-utils]}"
        fi
        zfs_lts_pkg="$(find_built_pkg 'zfs-linux-lts-[0-9]*.pkg.tar*')" \
            || die "no built zfs-linux-lts package found under ${PACKAGE_DIR}"
        echo "==> Installing ${zfs_lts_pkg}"
        pacman -U --noconfirm "${zfs_lts_pkg}"
        ;;
esac

for pkg in "${!WANTED[@]}"; do
    check_version "${pkg}" "${WANTED[$pkg]}"
done
for pkg in grub shim-signed efibootmgr bootupd; do
    record_pin "${pkg}"
done

# Exactly one kernel release directory, with vmlinuz and a valid modules.dep.
mapfile -t kvers < <(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort)
if (( ${#kvers[@]} != 1 )); then
    die "expected exactly one kernel in /usr/lib/modules, found: ${kvers[*]}"
fi
KVER="${kvers[0]}"
[[ -f "/usr/lib/modules/${KVER}/vmlinuz" ]] \
    || die "missing /usr/lib/modules/${KVER}/vmlinuz"
depmod -a "${KVER}"
printf '%s\n' "${KVER}" > /usr/lib/fluorite/kernel-version

case "${VARIANT}" in
    server|server-nvidia)
        if [[ -z "$(find "/usr/lib/modules/${KVER}" -name 'zfs.ko*' -print -quit)" ]]; then
            die "zfs kernel module not found for ${KVER}"
        fi
        ;;
esac

# bootc kargs.d uses a top-level kargs array (not a [kargs] table).
install -d /usr/lib/bootc/kargs.d
cat > /usr/lib/bootc/kargs.d/00-arch.toml <<'EOF'
kargs = []
match-architectures = ["x86_64"]
EOF
if [[ "${VARIANT}" == *-nvidia ]]; then
    cat > /usr/lib/bootc/kargs.d/10-nvidia.toml <<'EOF'
kargs = ["nvidia-drm.modeset=1"]
match-architectures = ["x86_64"]
EOF
else
    rm -f /usr/lib/bootc/kargs.d/10-nvidia.toml
fi

# /boot stays empty in the image; bootupd installs bootloader files on target disks.
if [[ -d /boot ]]; then
    find /boot -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
fi

bootupctl version
if ! bootupctl status; then
    echo "==> NOTE: bootupctl status reported no target-disk bootloader (expected in a container build)" >&2
fi

echo "==> Phase 20 complete: VARIANT=${VARIANT} KVER=${KVER} bootupd=[${bootupd_repo}]"
