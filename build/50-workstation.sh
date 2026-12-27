#!/usr/bin/env bash
set -euo pipefail

###############################################################################
# Workstation desktop: Ly -> Umbriel -> Quickshell, plus mise
###############################################################################
#
# Gated to workstation* variants. The Containerfile calls this phase only for
# those tags; the VARIANT / IMAGE_NAME / FLUORITE_VARIANT check below is the
# backstop for callers that invoke all phases uniformly.
#
# All packages come from Arch core/extra and are pinned in
# build/pins-workstation.env, with matching IgnorePkg entries in pacman.conf.
# No KDE/GNOME/Niri/Noctalia/SDDM/greetd packages are installed.
#
# Configuration seeds live in custom/config/ and are installed both under
# /usr/share/fluorite/ (canonical image defaults) and /etc/skel/.config/
# (defaults for newly created users). System configuration (/etc/ly/config.ini,
# /etc/mise/config.toml, /etc/profile.d/mise.sh) is written by this script.
###############################################################################

echo "::group:: Workstation desktop phase"

# Resolve the variant from the build environment, falling back to os-release
# when no argument was supplied.
VARIANT="${VARIANT:-${IMAGE_NAME:-${FLUORITE_VARIANT:-}}}"
if [[ -z "${VARIANT}" && -r /etc/os-release ]]; then
	VARIANT="$(sed -n 's/^VARIANT_ID="\?\([^"]*\)"\?.*/\1/p' /etc/os-release)"
fi
case "${VARIANT}" in
	server|server-nvidia)
		echo "Skipping workstation desktop for ${VARIANT}"
		echo "::endgroup::"
		exit 0
		;;
	workstation|workstation-nvidia|"")
		;;
	*)
		echo "::error::unknown image variant: ${VARIANT}" >&2
		exit 1
		;;
esac

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
PINS_FILE="${PINS_FILE:-/ctx/build/pins-workstation.env}"
if [[ ! -f "${PINS_FILE}" ]]; then
	PINS_FILE="${script_dir}/pins-workstation.env"
fi
if [[ ! -f "${PINS_FILE}" ]]; then
	echo "::error::missing workstation pin file: ${PINS_FILE}" >&2
	exit 1
fi

SEED_DIR="/ctx/custom/config"
if [[ ! -d "${SEED_DIR}" ]]; then
	SEED_DIR="${script_dir}/../custom/config"
fi
if [[ ! -d "${SEED_DIR}" ]]; then
	echo "::error::missing workstation config seeds: ${SEED_DIR}" >&2
	exit 1
fi

# Each line in the pin file is `name=pkgver-pkgrel`, which is exactly the
# pacman version constraint syntax.
mapfile -t pins < <(
	sed -n -E 's/^[[:space:]]*([A-Za-z0-9@._+-]+=[^[:space:]#]+).*/\1/p' \
		"${PINS_FILE}" | LC_ALL=C sort -u
)
if (( ${#pins[@]} == 0 )); then
	echo "::error::no pins parsed from ${PINS_FILE}" >&2
	exit 1
fi

echo "::group:: Install pinned workstation packages"
pacman -S --needed --noconfirm --noprogressbar "${pins[@]}"
echo "::endgroup::"

# Merge Into IgnorePkg without clobbering pins written by earlier phases.
# IgnorePkg takes package names, not `name=version` constraints.
merge_ignore_pkg() {
	local conf=/etc/pacman.conf
	local -a existing=() merged=()
	local -A seen=()
	local line item tmp

	while IFS= read -r line; do
		[[ "${line}" =~ ^[[:space:]]*IgnorePkg[[:space:]]*= ]] || continue
		line="${line#*=}"
		line="${line//,/ }"
		local -a row=()
		read -r -a row <<<"${line}"
		existing+=("${row[@]}")
	done <"${conf}"

	for item in "${existing[@]}"; do
		item="${item%%=*}"
		[[ -n "${item}" ]] || continue
		[[ -n "${seen["${item}"]:-}" ]] && continue
		seen["${item}"]=1
		merged+=("${item}")
	done
	for item in "${pins[@]}"; do
		item="${item%%=*}"
		[[ -n "${seen["${item}"]:-}" ]] && continue
		seen["${item}"]=1
		merged+=("${item}")
	done

	tmp="$(mktemp)"
	if grep -q '^[[:space:]]*\[options\]' "${conf}"; then
		awk -v line="IgnorePkg = ${merged[*]}" '
			/^[[:space:]]*IgnorePkg[[:space:]]*=/ { next }
			{ print }
			/^[[:space:]]*\[options\]/ { print line }
		' "${conf}" >"${tmp}"
	else
		cp "${conf}" "${tmp}"
		printf '\n[options]\nIgnorePkg = %s\n' "${merged[*]}" >>"${tmp}"
	fi
	cat "${tmp}" >"${conf}"
	rm -f "${tmp}"
}

echo "::group:: Pin workstation packages in pacman.conf"
merge_ignore_pkg
echo "::endgroup::"

echo "::group:: Seed workstation configuration"
install -d -m0755 /usr/share/fluorite/umbriel \
	/usr/share/fluorite/quickshell \
	/usr/share/fluorite/mise \
	/usr/share/fluorite/ly
install -d -m0755 /etc/skel/.config/umbriel \
	/etc/skel/.config/quickshell \
	/etc/skel/.config/mise \
	/etc/mise \
	/etc/profile.d

install -m0644 "${SEED_DIR}/umbriel/config.toml" /usr/share/fluorite/umbriel/config.toml
install -m0644 "${SEED_DIR}/quickshell/shell.qml" /usr/share/fluorite/quickshell/shell.qml
install -m0644 "${SEED_DIR}/mise/config.toml" /usr/share/fluorite/mise/config.toml

install -m0644 /usr/share/fluorite/umbriel/config.toml /etc/skel/.config/umbriel/config.toml
install -m0644 /usr/share/fluorite/quickshell/shell.qml /etc/skel/.config/quickshell/shell.qml
install -m0644 /usr/share/fluorite/mise/config.toml /etc/skel/.config/mise/config.toml

# Ly's packaged config.ini is the default; keep an immutable copy as the image
# reference and only seed it if the package did not install one.
if [[ -f /etc/ly/config.ini ]]; then
	install -m0644 /etc/ly/config.ini /usr/share/fluorite/ly/config.ini
elif [[ -f /usr/share/fluorite/ly/config.ini ]]; then
	install -m0644 /usr/share/fluorite/ly/config.ini /etc/ly/config.ini
fi

# Ensure the Wayland session entry launches Umbriel via start-umbriel.
SESSION_FILE=/usr/share/wayland-sessions/umbriel.desktop
if [[ ! -f "${SESSION_FILE}" ]] || ! grep -q '^Exec=start-umbriel' "${SESSION_FILE}"; then
	cat >"${SESSION_FILE}" <<'EOF'
[Desktop Entry]
Name=Umbriel
Comment=Umbriel Wayland Compositor
Exec=start-umbriel
Type=Application
DesktopNames=Umbriel
EOF
	chmod 0644 "${SESSION_FILE}"
fi
echo "::endgroup::"

echo "::group:: Configure mise (workstation only)"
cat >/etc/mise/config.toml <<'EOF'
# System-wide mise configuration for Fluorite workstation images.
# Per-user overrides live in ~/.config/mise/config.toml (seeded from /etc/skel).
[settings]
EOF
cat >/etc/profile.d/mise.sh <<'EOF'
# Activate mise for login shells on Fluorite workstation images.
if command -v mise >/dev/null 2>&1; then
	if [ -n "${BASH_VERSION:-}" ]; then
		eval "$(mise activate bash)"
	elif [ -n "${ZSH_VERSION:-}" ]; then
		eval "$(mise activate zsh)"
	else
		eval "$(mise activate sh)"
	fi
fi
EOF
chmod 0644 /etc/mise/config.toml /etc/profile.d/mise.sh
echo "::endgroup::"

echo "::group:: Enable Ly and desktop services"
systemctl enable ly@tty2.service
for dm in sddm.service gdm.service lightdm.service greetd.service xdm.service lxdm.service; do
	systemctl mask "${dm}"
done
systemctl enable dbus.service NetworkManager.service bluetooth.service
systemctl --global enable pipewire.service pipewire-pulse.service wireplumber.service
echo "::endgroup::"

echo "::group:: Verify workstation desktop"
command -v start-umbriel >/dev/null
command -v quickshell >/dev/null
command -v mise >/dev/null
mise --version >/dev/null
grep -q '^Exec=start-umbriel' "${SESSION_FILE}"
for forbidden in plasma-desktop sddm gnome-shell gdm niri noctalia greetd; do
	if pacman -Q "${forbidden}" >/dev/null 2>&1; then
		echo "::error::forbidden desktop package installed: ${forbidden}" >&2
		exit 1
	fi
done
echo "::endgroup::"

echo "Workstation desktop phase complete!"
