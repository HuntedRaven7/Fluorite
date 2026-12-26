#!/usr/bin/env bash
set -euo pipefail

###############################################################################
# NVIDIA pinned integration for server-nvidia and workstation-nvidia
###############################################################################
# Gated to *-nvidia variants: on server and workstation this script is a no-op,
# so non-NVIDIA images contain no NVIDIA packages, modules, or kargs.
#
# Why DKMS at build time: Arch's prebuilt nvidia-open targets core/linux and
# will not load on linux-lts (server-nvidia) or our RC kernel (workstation-nvidia).
# nvidia-open-dkms is compiled in the isolated `nvidia-build` Containerfile stage
# against the exact pinned kernel headers; only the resulting .ko files, the
# NVIDIA modprobe option, and the license are copied into the final image. No
# dkms, gcc, make, base-devel, or kernel headers are installed in the final image.
#
# Two modes:
#   /ctx/build/40-nvidia.sh --build-modules   # inside `FROM archlinux:latest AS nvidia-build`
#   /ctx/build/40-nvidia.sh                   # inside the final system stage
#
# Containerfile contract for the builder stage (coordinate with the Containerfile
# owner; KVER must be the exact kernel release of the pinned kernel in the image):
#
#   FROM archlinux:latest AS nvidia-build
#   ARG VARIANT
#   ARG KVER
#   # server-nvidia: install pinned linux-lts-headers from build/pins.env.
#   # workstation-nvidia: copy/install linux-rc-headers from the kernel-rc stage
#   # (or build/pins.env's pinned linux-rc package), matching $KVER.
#   RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
#       --mount=type=cache,dst=/var/cache/pacman/pkg \
#       VARIANT=$VARIANT KVER=$KVER /ctx/build/40-nvidia.sh --build-modules
#
# The builder writes /nvidia-modules/{KVER,modules/*.ko*,modprobe.d/,licenses/}.
# The final system stage must mount that directory read-only and run this script
# after build/20-kernel.sh (so /usr/lib/modules/$KVER exists) and before
# build/70-initramfs.sh:
#
#   RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
#       --mount=type=bind,from=nvidia-build,source=/nvidia-modules,target=/nvidia-modules,ro \
#       --mount=type=cache,dst=/var/cache/pacman/pkg \
#       VARIANT=$VARIANT /ctx/build/40-nvidia.sh
#
# Initramfs hook (owned by build/70-initramfs.sh): this script installs modules
# into /usr/lib/modules/$KVER/updates/dkms/ and runs depmod -a "$KVER", but
# intentionally does NOT rebuild initramfs. 70-initramfs.sh must run afterwards
# with --kver "$KVER" so dracut picks up the NVIDIA modules and the GSP firmware
# in /usr/lib/firmware/nvidia/ (add_drivers+=" nvidia nvidia-drm nvidia-modeset
# nvidia-uvm " is recommended for early modeset with nvidia-drm.modeset=1).
#
# Optional MOK signing: pass MOK_PRIV_KEY and MOK_CERT to --build-modules to
# sign the built modules with the kernel's scripts/sign-file. Standard nonsealed
# images ship unsigned modules and require Secure Boot off or MOK enrollment
# (follow-up with O3 sealed/Secure Boot work).
###############################################################################

NVIDIA_PINS_FILE="${NVIDIA_PINS_FILE:-/ctx/build/pins-nvidia.env}"
STAGE_OUTPUT="${NVIDIA_STAGE_OUTPUT:-/nvidia-modules}"
VARIANT="${VARIANT:-}"
KVER="${KVER:-}"
MOK_PRIV_KEY="${MOK_PRIV_KEY:-}"
MOK_CERT="${MOK_CERT:-}"

nvidia_log() { printf '==> [nvidia] %s\n' "$*"; }
nvidia_die() { printf 'ERROR [nvidia]: %s\n' "$*" >&2; exit 1; }

nvidia_is_nvidia_variant() {
	[[ "$VARIANT" == "server-nvidia" || "$VARIANT" == "workstation-nvidia" ]]
}

# Hard gate before touching any file on non-NVIDIA variants.
nvidia_is_nvidia_variant || exit 0

if [[ ! -f "$NVIDIA_PINS_FILE" ]]; then
	NVIDIA_PINS_FILE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/pins-nvidia.env"
fi
[[ -f "$NVIDIA_PINS_FILE" ]] || nvidia_die "missing NVIDIA pin file: $NVIDIA_PINS_FILE"
# shellcheck source=/dev/null
source "$NVIDIA_PINS_FILE"

nvidia_pacman_install() {
	pacman -S --needed --noconfirm --noprogressbar "$@"
}

nvidia_require_version() {
	local pkg="$1" expected="$2" actual
	actual="$(pacman -Q "$pkg" 2>/dev/null | awk '{print $2}')" || \
		nvidia_die "${pkg} is not installed"
	[[ "$actual" == "$expected" ]] || \
		nvidia_die "pinned version mismatch for ${pkg}: expected ${expected}, got ${actual}"
}

nvidia_module_files() {
	local dir="$1"
	shopt -s nullglob
	local -a files=(
		"$dir"/*.ko
		"$dir"/*.ko.zst
		"$dir"/*.ko.xz
		"$dir"/*.ko.gz
	)
	shopt -u nullglob
	if ((${#files[@]} == 0)); then
		return 0
	fi
	printf '%s\n' "${files[@]}"
}

nvidia_check_vermagic() {
	local file="$1" expected="$2" got
	got="$(modinfo -F vermagic "$file" | awk 'NR==1 {print $1}')"
	[[ "$got" == "$expected" ]] || \
		nvidia_die "vermagic mismatch for $(basename "$file"): ${got} != ${expected}"
}

# ---------------------------------------------------------------------------
# Builder stage: compile nvidia-open-dkms against the exact pinned headers
# ---------------------------------------------------------------------------
nvidia_build_modules() {
	local headers_pkg
	case "$VARIANT" in
		server-nvidia) headers_pkg="linux-lts-headers" ;;
		workstation-nvidia) headers_pkg="linux-rc-headers" ;;
		*) nvidia_die "--build-modules requires VARIANT=server-nvidia or workstation-nvidia" ;;
	esac

	# Prefer KVER supplied by the Containerfile; otherwise infer it from the
	# single installed headers tree in the isolated builder stage.
	if [[ -z "$KVER" ]]; then
		local -a builds=()
		shopt -s nullglob
		builds=(/usr/lib/modules/*/build)
		shopt -u nullglob
		((${#builds[@]} == 1)) || \
			nvidia_die "pass KVER=<exact kernel release> to --build-modules"
		KVER="$(basename "$(dirname "${builds[0]}")")"
	fi

	# The Containerfile is expected to install the pinned headers for $KVER
	# before invoking this function (linux-lts-headers from pins.env, or the
	# locally built linux-rc-headers from the kernel-rc stage). Fall back to a
	# pinned pacman install only when the headers tree is missing.
	if [[ ! -d "/usr/lib/modules/${KVER}/build" ]]; then
		local pins_env=/ctx/build/pins.env
		local header_ver=""
		if [[ -f "$pins_env" ]]; then
			# shellcheck source=/dev/null
			source "$pins_env"
			case "$headers_pkg" in
				linux-lts-headers) header_ver="${LINUX_LTS_HEADERS_VER:-}" ;;
				linux-rc-headers) header_ver="${LINUX_RC_HEADERS_VER:-}" ;;
			esac
		fi
		local headers_spec="$headers_pkg"
		[[ -z "$header_ver" ]] || headers_spec="${headers_pkg}=${header_ver}"
		nvidia_log "installing ${headers_spec}"
		pacman -Sy --noconfirm --noprogressbar
		nvidia_pacman_install "$headers_spec"
	fi
	[[ -d "/usr/lib/modules/${KVER}/build" ]] || \
		nvidia_die "kernel headers for ${KVER} missing at /usr/lib/modules/${KVER}/build"

	nvidia_log "installing pinned nvidia-open-dkms ${NVIDIA_DKMS_VER} and build tools"
	pacman -Sy --noconfirm --noprogressbar
	nvidia_pacman_install \
		"nvidia-open-dkms=${NVIDIA_DKMS_VER}" \
		"nvidia-utils=${NVIDIA_UTILS_VER}" \
		base-devel dkms
	nvidia_require_version nvidia-open-dkms "$NVIDIA_DKMS_VER"
	nvidia_require_version nvidia-utils "$NVIDIA_UTILS_VER"

	local dkms_conf
	dkms_conf="$(find /usr/src -maxdepth 2 -type f -path '/usr/src/nvidia-*/dkms.conf' | head -n1)"
	[[ -n "$dkms_conf" ]] || nvidia_die "nvidia dkms.conf not found under /usr/src"
	local dkms_name dkms_ver
	dkms_name="$(awk -F= '/^[[:space:]]*PACKAGE_NAME[[:space:]]*=/ {gsub(/["[:space:]]/, "", $2); print $2; exit}' "$dkms_conf")"
	dkms_ver="$(awk -F= '/^[[:space:]]*PACKAGE_VERSION[[:space:]]*=/ {gsub(/["[:space:]]/, "", $2); print $2; exit}' "$dkms_conf")"
	[[ -n "$dkms_name" && -n "$dkms_ver" ]] || nvidia_die "cannot parse ${dkms_conf}"

	nvidia_log "building DKMS modules ${dkms_name}/${dkms_ver} for ${KVER}"
	dkms build -m "$dkms_name" -v "$dkms_ver" -k "$KVER"

	local src_dir
	src_dir="/var/lib/dkms/${dkms_name}/${dkms_ver}/${KVER}/$(uname -m)/module"
	[[ -d "$src_dir" ]] || nvidia_die "DKMS build output not found at ${src_dir}"

	local -a built=()
	mapfile -t built < <(nvidia_module_files "$src_dir")
	((${#built[@]} == 5)) || \
		nvidia_die "expected 5 NVIDIA modules from DKMS, found ${#built[@]} in ${src_dir}"

	local expected f base found
	for expected in nvidia nvidia-modeset nvidia-uvm nvidia-drm nvidia-peermem; do
		found=0
		for f in "${built[@]}"; do
			base="$(basename "$f")"
			if [[ "$base" == "${expected}.ko" || "$base" == "${expected}.ko."* ]]; then
				found=1
				break
			fi
		done
		((found == 1)) || nvidia_die "DKMS build did not produce ${expected}.ko for ${KVER}"
	done

	install -dm755 "${STAGE_OUTPUT}/modules" "${STAGE_OUTPUT}/modprobe.d" "${STAGE_OUTPUT}/licenses"
	printf '%s\n' "$KVER" >"${STAGE_OUTPUT}/KVER"

	local sign_file=""
	if [[ -n "$MOK_PRIV_KEY" || -n "$MOK_CERT" ]]; then
		[[ -n "$MOK_PRIV_KEY" && -n "$MOK_CERT" ]] || \
			nvidia_die "MOK signing requires both MOK_PRIV_KEY and MOK_CERT"
		sign_file="/usr/lib/modules/${KVER}/build/scripts/sign-file"
		[[ -x "$sign_file" ]] || nvidia_die "MOK signing requested but ${sign_file} is missing"
	fi

	for f in "${built[@]}"; do
		nvidia_check_vermagic "$f" "$KVER"
		if [[ -n "$sign_file" ]]; then
			"$sign_file" sha256 "$MOK_PRIV_KEY" "$MOK_CERT" "$f"
		fi
		install -m644 "$f" "${STAGE_OUTPUT}/modules/$(basename "$f")"
	done

	# nvidia-open-dkms ships this modprobe option; carry it into the final image
	# because only compiled modules (not the DKMS package) are copied there.
	if [[ -f /usr/lib/modprobe.d/nvidia-open.conf ]]; then
		install -m644 /usr/lib/modprobe.d/nvidia-open.conf \
			"${STAGE_OUTPUT}/modprobe.d/nvidia-open.conf"
	fi
	if [[ -f /usr/share/licenses/nvidia-open-dkms/LICENSE ]]; then
		install -m644 /usr/share/licenses/nvidia-open-dkms/LICENSE \
			"${STAGE_OUTPUT}/licenses/nvidia-open-dkms/LICENSE"
	fi

	nvidia_log "staged ${#built[@]} modules for ${KVER} in ${STAGE_OUTPUT}"
}

# ---------------------------------------------------------------------------
# Final image stage: userspace, compiled modules, kargs, CDI spec
# ---------------------------------------------------------------------------
nvidia_add_ignorepkg() {
	local conf=/etc/pacman.conf
	local -a pkgs=("$@")
	local raw
	raw="$(awk -F= '/^[[:space:]]*IgnorePkg[[:space:]]*=/ {sub(/^[^=]*=/, "", $0); print $0}' "$conf")"

	local -A seen=()
	local -a merged=()
	local p
	# shellcheck disable=SC2086
	for p in $raw "${pkgs[@]}"; do
		if [[ -n "$p" && -z "${seen[$p]:-}" ]]; then
			seen["$p"]=1
			merged+=("$p")
		fi
	done
	((${#merged[@]} > 0)) || return 0
	local joined
	joined="$(IFS=' '; printf '%s' "${merged[*]}")"

	local has_line=0
	if [[ -n "$raw" ]]; then
		has_line=1
	fi

	local tmp
	tmp="$(mktemp "${conf}.XXXXXX")"
	if ((has_line)); then
		awk -v line="IgnorePkg = ${joined}" '
			/^[[:space:]]*IgnorePkg[[:space:]]*=/ {
				if (!done) { print line; done = 1 }
				next
			}
			{ print }
		' "$conf" >"$tmp"
	else
		awk -v line="IgnorePkg = ${joined}" '
			/^[[:space:]]*\[options\]/ && !done { print; print line; done = 1; next }
			{ print }
		' "$conf" >"$tmp"
	fi
	cat "$tmp" >"$conf"
	rm -f "$tmp"
}

nvidia_write_fallback_cdi() {
	# Used only when the build sandbox has no GPU for nvidia-ctk cdi generate.
	# On real GPU hardware ujust configure-nvidia-container-toolkit (issue #9)
	# or nvidia-cdi-refresh.service should regenerate the host-specific spec.
	cat >/etc/cdi/nvidia.yaml <<'EOF'
cdiVersion: 0.5.0
kind: nvidia.com/gpu
devices:
  - name: all
    containerEdits:
      deviceNodes:
        - path: /dev/nvidiactl
        - path: /dev/nvidia-uvm
        - path: /dev/nvidia-uvm-tools
        - path: /dev/nvidia-modeset
        - path: /dev/nvidia0
      env:
        - NVIDIA_VISIBLE_DEVICES=all
        - NVIDIA_DRIVER_CAPABILITIES=compute,utility,graphics
EOF
}

nvidia_install_final() {
	local kver
	if [[ -f "${STAGE_OUTPUT}/KVER" ]]; then
		kver="$(tr -d '[:space:]' <"${STAGE_OUTPUT}/KVER")"
	else
		kver="$KVER"
	fi
	[[ -n "$kver" ]] || nvidia_die "no KVER from nvidia-build stage; mount ${STAGE_OUTPUT} or pass KVER="
	[[ -d "/usr/lib/modules/${kver}" ]] || \
		nvidia_die "kernel ${kver} is not installed in the final root"

	local -a ignore_pkgs=()
	read -r -a ignore_pkgs <<<"$NVIDIA_IGNORE_PKGS"
	nvidia_add_ignorepkg "${ignore_pkgs[@]}"

	local -a pkgs=("nvidia-utils=${NVIDIA_UTILS_VER}")
	if [[ "$VARIANT" == "server-nvidia" ]]; then
		pkgs+=(
			"nvidia-container-toolkit=${NVIDIA_CONTAINER_TOOLKIT_VER}"
			"libnvidia-container=${LIBNVIDIA_CONTAINER_VER}"
		)
	else
		# Workstation multimedia: nvidia-utils provides the Vulkan ICD and
		# libva/egl-wayland consumers need the loader (--needed is idempotent).
		pkgs+=(vulkan-icd-loader libva)
	fi
	nvidia_log "installing pinned userspace packages: ${pkgs[*]}"
	nvidia_pacman_install "${pkgs[@]}"
	nvidia_require_version nvidia-utils "$NVIDIA_UTILS_VER"
	if [[ "$VARIANT" == "server-nvidia" ]]; then
		nvidia_require_version nvidia-container-toolkit "$NVIDIA_CONTAINER_TOOLKIT_VER"
		nvidia_require_version libnvidia-container "$LIBNVIDIA_CONTAINER_VER"
	fi

	local target="/usr/lib/modules/${kver}/updates/dkms"
	install -dm755 "$target"
	local -a built=()
	mapfile -t built < <(nvidia_module_files "${STAGE_OUTPUT}/modules")
	((${#built[@]} > 0)) || nvidia_die "no compiled NVIDIA .ko files in ${STAGE_OUTPUT}/modules"

	local f base
	for f in "${built[@]}"; do
		base="$(basename "$f")"
		install -m644 "$f" "${target}/${base}"
		nvidia_check_vermagic "${target}/${base}" "$kver"
	done
	if [[ -f "${STAGE_OUTPUT}/modprobe.d/nvidia-open.conf" ]]; then
		install -Dm644 "${STAGE_OUTPUT}/modprobe.d/nvidia-open.conf" \
			/usr/lib/modprobe.d/nvidia-open.conf
	fi
	if [[ -f "${STAGE_OUTPUT}/licenses/nvidia-open-dkms/LICENSE" ]]; then
		install -Dm644 "${STAGE_OUTPUT}/licenses/nvidia-open-dkms/LICENSE" \
			/usr/share/licenses/nvidia-open-dkms/LICENSE
	fi

	depmod -a "$kver"
	grep -q "updates/dkms/nvidia.ko" "/usr/lib/modules/${kver}/modules.dep" || \
		nvidia_die "depmod did not index updates/dkms/nvidia.ko for ${kver}"

	# Do not rebuild initramfs here: build/70-initramfs.sh owns it and must run
	# after this phase so the NVIDIA modules and GSP firmware are included.
	install -dm755 /usr/lib/bootc/kargs.d
	cat >/usr/lib/bootc/kargs.d/50-nvidia.toml <<'EOF'
# Enable kernel modesetting for nvidia-drm (required for Wayland).
kargs = ["nvidia-drm.modeset=1"]
EOF

	# Avoid Mesa's nouveau Vulkan ICD advertising a device NVIDIA owns.
	rm -f /usr/share/vulkan/icd.d/nouveau_icd.*.json

	if [[ "$VARIANT" == "server-nvidia" ]]; then
		install -dm755 /etc/cdi
		if ! nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml; then
			nvidia_log "no GPU in build sandbox; writing fallback CDI spec"
			nvidia_write_fallback_cdi
		elif ! grep -qE '^[[:space:]]*-[[:space:]]*name:' /etc/cdi/nvidia.yaml; then
			nvidia_log "nvidia-ctk produced an empty CDI spec; writing fallback"
			nvidia_write_fallback_cdi
		fi
		# Docker stays disabled until ujust configure-docker; the Docker runtime
		# and CDI configuration are handled by ujust configure-nvidia-container-toolkit.
	fi

	nvidia_log "NVIDIA modules for ${kver}, userspace, kargs, and pins ready"
}

case "${1:-}" in
	--build-modules)
		nvidia_build_modules
		;;
	"")
		nvidia_install_final
		;;
	*)
		nvidia_die "unknown argument: ${1} (expected --build-modules or no argument)"
		;;
esac
