#!/usr/bin/env bash
# Finalize the Arch rootfs into the standard ostree-backed composefs layout
# expected by bootc. Adapted from Tartaria's 05-finalize.sh for Fluorite.
#
# Runs after every package/install phase (including 70-initramfs.sh) and before
# 90-cleanup.sh. FINALIZE_ROOT prefixes every filesystem path and defaults to
# the real root ("" -> "/").

set -euo pipefail

ROOT="${FINALIZE_ROOT:-}"

log() {
	printf '%s\n' "$*"
}

remove_tree() {
	local target="$1"
	[[ -e "${target}" || -L "${target}" ]] || return 0
	if mountpoint -q "${target}" 2>/dev/null; then
		log "skipping mounted path: ${target}"
		return 0
	fi
	rm -rf -- "${target}"
}

link_relative() {
	local target="$1"
	local path="$2"
	remove_tree "${path}"
	ln -sT -- "${target}" "${path}"
}

log "::group:: Finalize bootc rootfs layout"

# Remove the directories that must not be baked into an image. /var is recreated
# empty below; systemd-tmpfiles recreates its state directories on first boot
# from /usr/lib/tmpfiles.d/50-fluorite-base-dirs.conf.
for path in \
	"${ROOT}/boot" \
	"${ROOT}/home" \
	"${ROOT}/root" \
	"${ROOT}/srv" \
	"${ROOT}/mnt" \
	"${ROOT}/var" \
	"${ROOT}/opt" \
	"${ROOT}/output" \
	"${ROOT}/usr/local" \
	"${ROOT}/usr/lib/sysimage/log" \
	"${ROOT}/usr/lib/sysimage/cache/pacman/pkg"; do
	remove_tree "${path}"
done

# Pacman's relocated cache may hold other stale entries; never touch the DB.
if [[ -d "${ROOT}/usr/lib/sysimage/cache" ]]; then
	find "${ROOT}/usr/lib/sysimage/cache" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
fi

# Leftover build directories from builder stages, if any are present.
for leftover in build packages; do
	remove_tree "${ROOT}/${leftover}"
done

# Recreate the API and bootc base directories.
mkdir -p "${ROOT}/sysroot" "${ROOT}/boot" "${ROOT}/usr/lib/ostree" "${ROOT}/var" \
	"${ROOT}/run" "${ROOT}/tmp" "${ROOT}/etc"
chmod 0755 "${ROOT}/sysroot" "${ROOT}/boot" "${ROOT}/usr/lib/ostree" "${ROOT}/var" "${ROOT}/run"
chmod 1777 "${ROOT}/tmp"

# The Containerfile stages system_files/ under /ctx/system_files rather than
# copying it directly into the image; install the static overlays owned here.
# Other phases read /ctx/system_files selectively (e.g. 30-runtime.sh).
ctx_system_files="${ROOT}/ctx/system_files"
if [[ -d "${ctx_system_files}" ]]; then
	for rel in \
		usr/lib/tmpfiles.d/50-fluorite-base-dirs.conf \
		usr/lib/NetworkManager/conf.d/10-fluorite-keyfile.conf; do
		if [[ -f "${ctx_system_files}/${rel}" ]]; then
			install -Dm0644 "${ctx_system_files}/${rel}" "${ROOT}/${rel}"
		fi
	done
fi

# Standard ostree-backed composefs layout (sealed composefs-native UKI is
# deferred per O3). Relative symlink targets are required by bootc lint.
link_relative sysroot/ostree "${ROOT}/ostree"
link_relative var/home "${ROOT}/home"
link_relative var/roothome "${ROOT}/root"
link_relative var/opt "${ROOT}/opt"
link_relative var/mnt "${ROOT}/mnt"
link_relative var/srv "${ROOT}/srv"
# Relative to /usr, /var/usrlocal is ../var/usrlocal.
link_relative ../var/usrlocal "${ROOT}/usr/local"

mkdir -p "${ROOT}/usr/lib/ostree"
cat >"${ROOT}/usr/lib/ostree/prepare-root.conf" <<'EOF'
[composefs]
enabled = true

[sysroot]
readonly = true
EOF
chmod 0644 "${ROOT}/usr/lib/ostree/prepare-root.conf"

# First-boot machine identity: an uninitialized /etc/machine-id lets systemd
# generate a unique ID per deployed system (and keeps bootc lint happy).
rm -f -- "${ROOT}/etc/machine-id" "${ROOT}/var/lib/dbus/machine-id"
printf 'uninitialized\n' >"${ROOT}/etc/machine-id"
chmod 0644 "${ROOT}/etc/machine-id"

# Fluorite branding in /usr/lib/os-release, symlinked from /etc/os-release.
# Leave an existing Fluorite os-release intact so a phase that sets VARIANT_ID
# or VERSION_ID is not clobbered.
os_release="${ROOT}/usr/lib/os-release"
if [[ ! -f "${os_release}" ]] || ! grep -q '^ID=fluorite$' "${os_release}"; then
	{
		printf '%s\n' \
			'NAME="Fluorite"' \
			'PRETTY_NAME="Fluorite (Arch Linux)"' \
			'ID=fluorite' \
			'ID_LIKE=arch' \
			'ANSI_COLOR="0;36"' \
			'HOME_URL="https://github.com/HuntedRaven7/Fluorite"' \
			'SUPPORT_URL="https://github.com/HuntedRaven7/Fluorite/issues"' \
			'BUG_REPORT_URL="https://github.com/HuntedRaven7/Fluorite/issues"' \
			'LOGO=fluorite'
		if [[ -n "${VARIANT:-}" ]]; then
			printf 'VARIANT_ID=%s\n' "${VARIANT}"
		fi
	} >"${os_release}"
	chmod 0644 "${os_release}"
fi
ln -sfn /usr/lib/os-release "${ROOT}/etc/os-release"

# New users get homes under /var/home, the writable persistent location.
useradd_defaults="${ROOT}/etc/default/useradd"
mkdir -p "$(dirname "${useradd_defaults}")"
if [[ -f "${useradd_defaults}" ]]; then
	if grep -q '^HOME=' "${useradd_defaults}"; then
		sed -i -E 's|^HOME=.*|HOME=/var/home|' "${useradd_defaults}"
	else
		printf 'HOME=/var/home\n' >>"${useradd_defaults}"
	fi
else
	printf 'HOME=/var/home\n' >"${useradd_defaults}"
fi

# Keep fontconfig caches in /usr (part of the immutable image) rather than
# /var/cache, so they never go stale across bootc upgrades.
fonts_conf="${ROOT}/etc/fonts/fonts.conf"
if [[ -f "${fonts_conf}" ]]; then
	if grep -q '/var/cache/fontconfig' "${fonts_conf}"; then
		sed -i 's|/var/cache/fontconfig|/usr/lib/fontconfig/cache|g' "${fonts_conf}"
	elif ! grep -q '/usr/lib/fontconfig/cache' "${fonts_conf}"; then
		sed -i 's|</fontconfig>|  <cachedir>/usr/lib/fontconfig/cache</cachedir>\n</fontconfig>|' "${fonts_conf}"
	fi
fi
mkdir -p "${ROOT}/usr/lib/fontconfig/cache"
if [[ -z "${ROOT}" ]] && command -v fc-cache >/dev/null 2>&1; then
	fc-cache -rsfv
fi

# Lock down polkit rules when polkit is installed.
if getent group polkitd >/dev/null 2>&1; then
	polkit_dir="${ROOT}/etc/polkit-1"
	polkit_rules="${polkit_dir}/rules.d"
	if [[ -d "${polkit_rules}" ]]; then
		chown root:polkitd "${polkit_rules}"
		chmod 0750 "${polkit_rules}"
	fi
	if [[ -d "${polkit_dir}" ]]; then
		chown root:polkitd "${polkit_dir}"
		chmod 0750 "${polkit_dir}"
	fi
fi

sudoers="${ROOT}/etc/sudoers"
if [[ -f "${sudoers}" ]]; then
	chmod 0440 "${sudoers}"
	if command -v visudo >/dev/null 2>&1; then
		visudo -cf "${sudoers}"
	fi
fi
if [[ -d "${ROOT}/etc/sudoers.d" ]]; then
	find "${ROOT}/etc/sudoers.d" -maxdepth 1 -type f -exec chmod 0440 -- {} +
fi

# Network consistency: NetworkManager owns connectivity when installed; with
# no NetworkManager and no shipped .network units, provide a wired DHCP fallback.
if ! command -v NetworkManager >/dev/null 2>&1 && [[ ! -d "${ROOT}/usr/lib/NetworkManager" ]]; then
	network_dir="${ROOT}/usr/lib/systemd/network"
	shopt -s nullglob
	network_files=("${network_dir}"/*.network "${ROOT}/etc/systemd/network"/*.network)
	shopt -u nullglob
	if (( ${#network_files[@]} == 0 )); then
		mkdir -p "${network_dir}"
		cat >"${network_dir}/99-fluorite-dhcp.network" <<'EOF'
[Match]
Name=en*

[Network]
DHCP=yes
EOF
	fi
fi

# /etc/nftables.conf is owned by 60-server.sh; validate it if present.
if [[ -f "${ROOT}/etc/nftables.conf" ]] && command -v nft >/dev/null 2>&1; then
	nft -c -f "${ROOT}/etc/nftables.conf"
fi

# Fail fast if the layout bootc requires is not in place.
if [[ ! -d "${ROOT}/sysroot" || ! -d "${ROOT}/boot" ]]; then
	echo "::error::missing /sysroot or /boot after finalize" >&2
	exit 1
fi
if [[ -n "$(find "${ROOT}/boot" -mindepth 1 -print -quit)" ]]; then
	echo "::error::/boot must be empty in the image" >&2
	exit 1
fi
if [[ "$(readlink "${ROOT}/ostree")" != "sysroot/ostree" ]]; then
	echo "::error::/ostree must be a symlink to sysroot/ostree" >&2
	exit 1
fi
if ! grep -qx 'enabled = true' "${ROOT}/usr/lib/ostree/prepare-root.conf"; then
	echo "::error::composefs is not enabled in /usr/lib/ostree/prepare-root.conf" >&2
	exit 1
fi
if [[ "$(<"${ROOT}/etc/machine-id")" != "uninitialized" ]]; then
	echo "::error::/etc/machine-id must be uninitialized" >&2
	exit 1
fi

log "::endgroup::"
