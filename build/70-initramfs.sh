#!/usr/bin/env bash
# Phase 70: configure dracut, build the single variant initramfs and verify it.
#
# Reads the kernel release recorded by build/20-kernel.sh from
# /usr/lib/fluorite/kernel-version and writes
# /usr/lib/modules/$KVER/initramfs.img. The resulting initramfs is reproducible,
# zstd-compressed, hostonly=no, and contains the bootc dracut module plus the
# variant-specific ZFS / NVIDIA and composefs/EROFS drivers. /boot stays empty.
set -euo pipefail

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

case "${VARIANT:-}" in
    server|server-nvidia|workstation|workstation-nvidia) ;;
    *) die "VARIANT must be server, server-nvidia, workstation, or workstation-nvidia (got '${VARIANT:-}')" ;;
esac

KVER_FILE="/usr/lib/fluorite/kernel-version"
[[ -f "${KVER_FILE}" ]] || die "missing ${KVER_FILE}; run build/20-kernel.sh first"
KVER="$(tr -d '[:space:]' < "${KVER_FILE}")"
[[ -n "${KVER}" ]] || die "empty ${KVER_FILE}"
INITRAMFS="/usr/lib/modules/${KVER}/initramfs.img"
[[ -f "/usr/lib/modules/${KVER}/vmlinuz" ]] || die "missing vmlinuz for ${KVER}"

# Dracut config used both for this build and for any runtime rebuilds.
DRACUT_CONF="/usr/lib/dracut/dracut.conf.d/10-bootc-base.conf"
install -d "$(dirname "${DRACUT_CONF}")"
{
    printf 'hostonly=no\n'
    printf 'reproducible=yes\n'
    printf 'compress=zstd\n'
    printf 'add_dracutmodules+=" bootc "\n'
    printf 'add_drivers+=" erofs overlay "\n'
    if [[ "${VARIANT}" == server* ]]; then
        printf 'add_dracutmodules+=" zfs "\n'
    fi
    if [[ "${VARIANT}" == *-nvidia ]]; then
        # Some dracut builds ship a 90nvidia module; others only need drivers.
        if compgen -G '/usr/lib/dracut/modules.d/*nvidia*' >/dev/null; then
            printf 'add_dracutmodules+=" nvidia "\n'
        fi
        printf 'add_drivers+=" nvidia nvidia_drm nvidia_modeset nvidia_uvm "\n'
    fi
} > "${DRACUT_CONF}"

for mod in bootc; do
    compgen -G "/usr/lib/dracut/modules.d/*${mod}*" >/dev/null \
        || die "required dracut module '${mod}' is not installed"
done
if [[ "${VARIANT}" == server* ]]; then
    compgen -G '/usr/lib/dracut/modules.d/*zfs*' >/dev/null \
        || die "required dracut module 'zfs' is not installed (needs zfs-utils)"
fi

echo "==> Building ${INITRAMFS} for ${VARIANT} (${KVER})"
DRACUT_NO_XATTR=1 dracut --force --no-hostonly --reproducible --zstd \
    --kver "${KVER}" "${INITRAMFS}"
[[ -s "${INITRAMFS}" ]] || die "dracut did not produce ${INITRAMFS}"

# Verify the actual archive contents, not just the config file.
listing="$(lsinitrd "${INITRAMFS}")"
grep -qi 'bootc' <<<"${listing}" \
    || die "bootc dracut module missing from ${INITRAMFS}"

if grep -Eqi '(erofs|composefs)' <<<"${listing}"; then
    :
elif grep -q '^CONFIG_EROFS_FS=y' "/usr/lib/modules/${KVER}/config" 2>/dev/null; then
    echo "==> EROFS is built into ${KVER} (no separate module needed)"
else
    die "neither erofs/composefs module nor built-in CONFIG_EROFS_FS=y found in ${INITRAMFS}"
fi

if [[ "${VARIANT}" == server* ]]; then
    grep -Eqi 'zfs\.ko' <<<"${listing}" \
        || die "zfs kernel module missing from ${INITRAMFS}"
fi
if [[ "${VARIANT}" == *-nvidia ]]; then
    grep -Eqi 'nvidia\.ko' <<<"${listing}" \
        || die "nvidia kernel module missing from ${INITRAMFS}"
fi

# /boot must remain empty in the image.
if [[ -d /boot ]]; then
    find /boot -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
fi

echo "==> Phase 70 complete: $(ls -lh "${INITRAMFS}") verified with lsinitrd"
