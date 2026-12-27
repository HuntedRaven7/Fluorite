#!/usr/bin/env bash
# Phase 10: install the common pinned Arch + Gems package set.
#
# - loads build/pins.env and any build/pins-*.env (later files win)
# - installs exact pinned versions with pacman `pkg=ver-rel` constraints
# - auto-pins the resolved version of every remaining common package
# - writes the consolidated pin list to /usr/lib/fluorite/pins.env and
#   IgnorePkg to /etc/pacman.conf
# - masks bootc's own update timer and enables uupd.timer (the single updater)
set -euo pipefail

declare -A PINS=()
load_pins() {
    local file line pkg ver
    for file in /ctx/build/pins.env /ctx/build/pins-*.env; do
        [[ -f "${file}" ]] || continue
        while IFS= read -r line || [[ -n "${line}" ]]; do
            line="${line%%#*}"
            if [[ "${line}" =~ ^[[:space:]]*(PIN_)?([A-Za-z0-9@._+:-]+)[[:space:]]*=[[:space:]]*([A-Za-z0-9._:+~-]+)[[:space:]]*$ ]]; then
                pkg="${BASH_REMATCH[2]}"
                ver="${BASH_REMATCH[3]}"
                PINS["${pkg}"]="${ver}"
            fi
        done < "${file}"
    done
}
load_pins

COMMON_PACKAGES=(
    base cpio dbus dracut efibootmgr ostree shadow skopeo udev curl jq
    git vim sudo openssh networkmanager zstd btrfs-progs e2fsprogs
    dosfstools xfsprogs linux-firmware intel-ucode amd-ucode
    zram-generator just nftables
    bootc bootupd uupd
)

install_args=()
for pkg in "${COMMON_PACKAGES[@]}"; do
    if [[ -n "${PINS[$pkg]:-}" ]]; then
        install_args+=("${pkg}=${PINS[$pkg]}")
    else
        install_args+=("${pkg}")
    fi
done
pacman -S --needed --noconfirm "${install_args[@]}"

# Gems publishes homebrew and brew-proxy; install them from [gems] once
# available, honoring any pin supplied in pins.env or pins-*.env.
optional_installed=()
for pkg in homebrew brew-proxy; do
    if ! pacman -Si "${pkg}" >/dev/null 2>&1; then
        echo "==> ${pkg} is not yet published in [gems]; skipping" >&2
        continue
    fi
    if [[ -n "${PINS[$pkg]:-}" ]]; then
        pacman -S --needed --noconfirm "${pkg}=${PINS[$pkg]}"
    else
        pacman -S --needed --noconfirm "${pkg}"
    fi
    optional_installed+=("${pkg}")
done

# Pin-all policy: every installed common package gets an exact version even when
# no upstream pin was known at authoring time.
for pkg in "${COMMON_PACKAGES[@]}" "${optional_installed[@]}"; do
    if [[ -z "${PINS[$pkg]:-}" ]]; then
        PINS["${pkg}"]="$(pacman -Q "${pkg}" | awk '{print $2}')"
    fi
done

# Fail on pin drift for any pinned package that is installed in this variant.
for pkg in "${!PINS[@]}"; do
    if installed="$(pacman -Q "${pkg}" 2>/dev/null | awk '{print $2}')" && [[ -n "${installed}" ]]; then
        if [[ "${installed}" != "${PINS[$pkg]}" ]]; then
            echo "ERROR: pin drift for ${pkg}: expected ${PINS[$pkg]}, installed ${installed}" >&2
            exit 1
        fi
    fi
done

mkdir -p /usr/lib/fluorite
: > /usr/lib/fluorite/pins.env
while IFS= read -r pkg; do
    printf '%s=%s\n' "${pkg}" "${PINS[$pkg]}" >> /usr/lib/fluorite/pins.env
done < <(printf '%s\n' "${!PINS[@]}" | sort)

ignore_pkgs="$(printf '%s\n' "${!PINS[@]}" | sort | paste -sd' ' -)"
awk -v line="IgnorePkg = ${ignore_pkgs}" '
    /^[[:space:]]*IgnorePkg[[:space:]]*=/ { next }
    /^[[:space:]]*\[options\]/ { print; print line; next }
    { print }
' /etc/pacman.conf > /etc/pacman.conf.tmp
mv /etc/pacman.conf.tmp /etc/pacman.conf

# uupd is the single updater; bootc's fetch/apply timer must not race it.
systemctl mask bootc-fetch-apply-updates.service bootc-fetch-apply-updates.timer
systemctl enable uupd.timer

pacman -Q bootc bootupd uupd
bootupctl version

echo "==> Phase 10 complete: ${#PINS[@]} pinned packages"
