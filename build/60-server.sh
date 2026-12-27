#!/usr/bin/env bash
set -euo pipefail

###############################################################################
# Server stack (server, server-nvidia)
###############################################################################
# Gated to server* variants. Installs the pinned headless server package set,
# the Arch ujust wrapper plus system justfile, and the default nftables policy
# with selectable firewall profiles.
#
# Docker is installed but deliberately NOT enabled at build time: the operator
# enables and configures it with `ujust configure-docker` on the running host.
# There is no desktop, Wayland/X11, Umbriel/Quickshell/Ly, or mise here.
###############################################################################

VARIANT="${VARIANT:-${IMAGE_NAME:-}}"
case "${VARIANT}" in
    server|server-nvidia) ;;
    *)
        echo "==> 60-server.sh: skipping non-server variant '${VARIANT:-unknown}'"
        exit 0
        ;;
esac

CTX_DIR="${CTX_DIR:-/ctx}"
PINS_FILE="${PINS_FILE:-${CTX_DIR}/build/pins-server.env}"
# shellcheck source=/dev/null
source "${PINS_FILE}"

echo "::group:: Install pinned server packages"

SERVER_PACKAGES=(
    docker nftables openssh zfs-utils rsync tmux vim jq curl
    podman skopeo chrony smartmontools zram-generator just
)

package_specs=()
for package in "${SERVER_PACKAGES[@]}"; do
    pin="${!package:-}"
    if [[ -z "${pin}" ]]; then
        echo "ERROR: missing pin for '${package}' in ${PINS_FILE}" >&2
        exit 1
    fi
    package_specs+=("${package}=${pin}")
done

# zfs-utils is provided by the #6 isolated AUR builder stage alongside the
# pinned zfs-linux-lts / linux-lts kernel; --needed skips it when already installed.
pacman -S --needed --noconfirm --noprogressbar "${package_specs[@]}"

echo "::endgroup::"

echo "::group:: Install ujust wrapper and system justfile"

"${CTX_DIR}/custom/ujust/install.sh" "${CTX_DIR}/custom/ujust"

echo "::endgroup::"

echo "::group:: Install nftables default policy and firewall profiles"

NFTABLES_SHARE="/usr/share/fluorite/nftables"
install -d -m 0755 "${NFTABLES_SHARE}"

for profile in ssh-only docker closed; do
    profile_file="${CTX_DIR}/custom/ujust/nftables/${profile}.conf"
    install -m 0644 "${profile_file}" "${NFTABLES_SHARE}/${profile}.conf"
    nft -c -f "${NFTABLES_SHARE}/${profile}.conf"
done

install -m 0644 "${NFTABLES_SHARE}/ssh-only.conf" /etc/nftables.conf
nft -c -f /etc/nftables.conf

echo "::endgroup::"

echo "::group:: Confirm Docker is disabled until configured"

if systemctl is-enabled --quiet docker.service 2>/dev/null ||
   systemctl is-enabled --quiet docker.socket 2>/dev/null; then
    systemctl disable docker.service docker.socket
fi

echo "::endgroup::"
