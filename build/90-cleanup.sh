#!/usr/bin/env bash
# Final cleanup for Arch bootc images: remove build-only users, repositories,
# caches, secrets and compiler/AUR tooling, then verify pin and lint readiness.
#
# Runs after 80-finalize.sh and before the Containerfile's
# `RUN bootc container lint --fatal-warnings`.
# CLEAN_ROOT prefixes every filesystem path and defaults to the real root ("").

set -euo pipefail

CLEAN_ROOT="${CLEAN_ROOT:-}"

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

# Depth-first so nested bind mounts survive while image-owned files and now
# empty parent directories are removed.
clear_runtime_dir() {
	local dir="$1"
	mkdir -p "${dir}"
	find "${dir}" -mindepth 1 -depth -print0 |
		while IFS= read -r -d '' entry; do
			if mountpoint -q "${entry}" 2>/dev/null; then
				continue
			fi
			if [[ -d "${entry}" && ! -L "${entry}" ]]; then
				rmdir "${entry}" 2>/dev/null || true
				continue
			fi
			rm -f -- "${entry}"
		done
}

strip_build_repos() {
	local conf="$1"
	local tmp
	[[ -f "${conf}" ]] || return 0
	tmp="${conf}.fluorite.tmp"
	awk '
		/^[[:space:]]*\[/ {
			name = $0
			sub(/^[[:space:]]*\[/, "", name)
			sub(/\].*$/, "", name)
			skip = (name == "build" || name == "builder" || name == "aur" || name == "local" || name == "packages" || name == "nvidia-build" || name == "kernel-rc")
		}
		!skip { print }
	' "${conf}" >"${tmp}"
	cat "${tmp}" >"${conf}"
	rm -f -- "${tmp}"
}

log "::group:: Remove build-only users and tooling"

# Temporary users created by AUR/kernel/NVIDIA builder stages.
if [[ -z "${CLEAN_ROOT}" ]]; then
	for user in builder makepkg aur; do
		if id -u "${user}" >/dev/null 2>&1; then
			userdel -r "${user}" 2>/dev/null || userdel "${user}"
		fi
		if getent group "${user}" >/dev/null 2>&1; then
			groupdel "${user}" 2>/dev/null || true
		fi
	done
else
	for user in builder makepkg aur; do
		if [[ -f "${CLEAN_ROOT}/etc/passwd" ]]; then
			sed -i -E "/^${user}:/d" "${CLEAN_ROOT}/etc/passwd"
		fi
		if [[ -f "${CLEAN_ROOT}/etc/group" ]]; then
			sed -i -E "/^${user}:/d" "${CLEAN_ROOT}/etc/group"
		fi
	done
fi

if [[ -z "${CLEAN_ROOT}" ]] && command -v pacman >/dev/null 2>&1; then
	build_packages=(base-devel yay dkms gcc)
	# On Arch, makepkg ships inside the pacman package; never remove pacman.
	# Remove makepkg only when a separate package provides it.
	if pacman -Qi makepkg >/dev/null 2>&1; then
		build_packages+=(makepkg)
	fi
	# git is kept by default because Homebrew, mise and ujust recipes need it
	# at runtime; set FLUORITE_REMOVE_GIT=1 to remove it explicitly.
	if [[ "${FLUORITE_REMOVE_GIT:-0}" == "1" ]]; then
		build_packages+=(git)
	fi
	installed_build_packages=()
	for pkg in "${build_packages[@]}"; do
		if pacman -Qi "${pkg}" >/dev/null 2>&1; then
			installed_build_packages+=("${pkg}")
		fi
	done
	if (( ${#installed_build_packages[@]} > 0 )); then
		pacman -Rns --noconfirm "${installed_build_packages[@]}"
	fi
fi

for path in \
	"${CLEAN_ROOT}/output" \
	"${CLEAN_ROOT}/build" \
	"${CLEAN_ROOT}/packages" \
	"${CLEAN_ROOT}/usr/bin/yay" \
	"${CLEAN_ROOT}/usr/bin/paru" \
	"${CLEAN_ROOT}/var/cache/yay" \
	"${CLEAN_ROOT}/var/cache/paru" \
	"${CLEAN_ROOT}/var/tmp/yay" \
	"${CLEAN_ROOT}/root/.cache/yay"; do
	remove_tree "${path}"
done

# CI secrets and MOK private keys must never be baked into a shared image.
for path in \
	"${CLEAN_ROOT}/etc/fluorite/ci-secrets" \
	"${CLEAN_ROOT}/etc/fluorite/mok.key" \
	"${CLEAN_ROOT}/etc/fluorite/mok.crt" \
	"${CLEAN_ROOT}/etc/mok" \
	"${CLEAN_ROOT}/var/lib/mok" \
	"${CLEAN_ROOT}/run/secrets" \
	"${CLEAN_ROOT}/root/.ci"; do
	remove_tree "${path}"
done
for base in "${CLEAN_ROOT}/etc" "${CLEAN_ROOT}/root"; do
	if [[ -d "${base}" ]]; then
		# GNU find's -delete implies -depth, which makes -prune ineffective;
		# filter with -print0 and remove explicitly instead.
		while IFS= read -r -d '' secret; do
			rm -f -- "${secret}"
		done < <(find "${base}" -type f \
			\( -name '*.key' -o -name '*.p12' -o -name '*.pfx' \
			   -o -name 'id_rsa' -o -name 'id_ed25519' \
			   -o -name 'ci-secret*' -o -name 'mok.key' \) \
			-not -path "${CLEAN_ROOT}/etc/pacman.d/*" -print0)
	fi
done

log "::endgroup::"

log "::group:: Finalise pacman and pin sanity"

strip_build_repos "${CLEAN_ROOT}/etc/pacman.conf"
if [[ -d "${CLEAN_ROOT}/etc/pacman.d" ]]; then
	# Keep the base mirrorlist and Gems mirrorlist; drop builder-only lists.
	find "${CLEAN_ROOT}/etc/pacman.d" -maxdepth 1 -type f \
		! -name mirrorlist ! -name 'gems*' -delete
fi

if [[ -z "${CLEAN_ROOT}" ]] && command -v pacman >/dev/null 2>&1; then
	pacman -Scc --noconfirm
	if ! package_count="$(pacman -Q | wc -l)"; then
		echo "::error::pacman -Q failed; /usr/lib/sysimage pacman DB is unusable" >&2
		exit 1
	fi
	log "installed packages: ${package_count}"

	# /usr/lib/fluorite/pins.env is the consolidated pin list written by
	# 10-packages.sh; /ctx/build/pins*.env are the build-time sources.
	pin_files=("${CLEAN_ROOT}/usr/lib/fluorite/pins.env")
	shopt -s nullglob
	pin_files+=("${CLEAN_ROOT}"/ctx/build/pins.env "${CLEAN_ROOT}"/ctx/build/pins-*.env)
	shopt -u nullglob
	for pin_file in "${pin_files[@]}"; do
		[[ -f "${pin_file}" ]] || continue
		while IFS= read -r raw_line || [[ -n "${raw_line}" ]]; do
			raw_line="${raw_line%%#*}"
			if [[ "${raw_line}" =~ ^[[:space:]]*(PIN_)?([A-Za-z0-9@._+:-]+)[[:space:]]*=[[:space:]]*([A-Za-z0-9._:+~-]+)[[:space:]]*$ ]]; then
				pkg="${BASH_REMATCH[2]}"
				expected="${BASH_REMATCH[3]}"
			else
				continue
			fi
			# Variant-specific pins are absent on some images; check only
			# packages that are actually installed.
			if installed="$(pacman -Q "${pkg}" 2>/dev/null)"; then
				actual="${installed#* }"
				if [[ "${actual}" != "${expected}" ]]; then
					echo "::error::pin mismatch for ${pkg}: expected ${expected}, found ${actual}" >&2
					exit 1
				fi
			fi
		done <"${pin_file}"
	done
fi

log "::endgroup::"

log "::group:: Prune build artifacts"

# pacman may have recreated /var/cache or /var/log while cleaning up packages;
# leave /var completely empty for bootc. systemd-tmpfiles restores its layout.
if [[ -d "${CLEAN_ROOT}/var" ]]; then
	find "${CLEAN_ROOT}/var" -mindepth 1 -maxdepth 1 -print0 |
		while IFS= read -r -d '' entry; do
			if mountpoint -q "${entry}" 2>/dev/null; then
				continue
			fi
			rm -rf -- "${entry}"
		done
else
	mkdir -p "${CLEAN_ROOT}/var"
fi
chmod 0755 "${CLEAN_ROOT}/var"
clear_runtime_dir "${CLEAN_ROOT}/run"
clear_runtime_dir "${CLEAN_ROOT}/tmp"

if [[ -d "${CLEAN_ROOT}/etc" ]]; then
	find "${CLEAN_ROOT}/etc" -type f \
		\( -name '*.pacnew' -o -name '*.pacsave' -o -name '*.pacorig' \) -delete
fi
if [[ -d "${CLEAN_ROOT}/etc/ssh" ]]; then
	find "${CLEAN_ROOT}/etc/ssh" -maxdepth 1 \( -type f -o -type l \) \
		-name 'ssh_host_*' -delete
fi

# Emit sysusers.d entries for the final users and groups so bootc's sysusers
# lint passes and systemd-sysusers can recreate them across upgrades. Groups
# are emitted first so user primary groups do not invent duplicate entries.
if [[ -f "${CLEAN_ROOT}/etc/passwd" && -f "${CLEAN_ROOT}/etc/group" ]]; then
	sysusers_file="${CLEAN_ROOT}/usr/lib/sysusers.d/50-fluorite-base.conf"
	mkdir -p "$(dirname "${sysusers_file}")"
	{
		printf '%s\n' '# Generated by build/90-cleanup.sh from the final /etc/passwd and /etc/group.'
		while IFS=: read -r name _ gid _; do
			[[ "${name}" =~ ^[a-zA-Z0-9_.-]+$ ]] || continue
			[[ "${gid}" =~ ^[0-9]+$ ]] || continue
			printf 'g %s %s\n' "${name}" "${gid}"
		done <"${CLEAN_ROOT}/etc/group"
		while IFS=: read -r name _ uid gid _ _ _; do
			[[ "${name}" =~ ^[a-zA-Z0-9_.-]+$ ]] || continue
			[[ "${uid}" =~ ^[0-9]+$ && "${gid}" =~ ^[0-9]+$ ]] || continue
			printf 'u %s %s:%s "-" - -\n' "${name}" "${uid}" "${gid}"
		done <"${CLEAN_ROOT}/etc/passwd"
	} >"${sysusers_file}"
fi

log "::endgroup::"

log "::group:: bootc container lint readiness"

if [[ -z "${CLEAN_ROOT}" ]]; then
	for bin in chcon ostree setpriv skopeo systemctl zstd; do
		if ! command -v "${bin}" >/dev/null 2>&1; then
			echo "::error::missing bootc runtime dependency: ${bin}" >&2
			exit 1
		fi
	done
	for pkg in base-devel yay dkms; do
		if pacman -Qi "${pkg}" >/dev/null 2>&1; then
			echo "::error::build-only package still installed: ${pkg}" >&2
			exit 1
		fi
	done
fi

if [[ ! -L "${CLEAN_ROOT}/ostree" ]] || [[ "$(readlink "${CLEAN_ROOT}/ostree")" != "sysroot/ostree" ]]; then
	echo "::error::/ostree must be a symlink to sysroot/ostree" >&2
	exit 1
fi
if ! grep -qx 'enabled = true' "${CLEAN_ROOT}/usr/lib/ostree/prepare-root.conf" 2>/dev/null; then
	echo "::error::composefs is not enabled in /usr/lib/ostree/prepare-root.conf" >&2
	exit 1
fi
# /run and /tmp may still contain container-runtime injected bind mounts;
# bootc's own nonempty-run-tmp lint accounts for those. /boot and /var are
# owned by this build and must be empty.
for dir in boot var; do
	if [[ -d "${CLEAN_ROOT}/${dir}" ]] &&
		[[ -n "$(find "${CLEAN_ROOT}/${dir}" -mindepth 1 -print -quit)" ]]; then
		echo "::error::/${dir} must be empty in the image" >&2
		exit 1
	fi
done
if [[ -f "${CLEAN_ROOT}/etc/machine-id" ]] && [[ "$(<"${CLEAN_ROOT}/etc/machine-id")" != "uninitialized" ]]; then
	echo "::error::/etc/machine-id must be uninitialized" >&2
	exit 1
fi
if [[ -d "${CLEAN_ROOT}/etc/ssh" ]]; then
	ssh_keys="$(find "${CLEAN_ROOT}/etc/ssh" -maxdepth 1 -type f \
		-name 'ssh_host_*_key' -size +0c -print -quit 2>/dev/null || true)"
	if [[ -n "${ssh_keys}" ]]; then
		echo "::error::SSH host private keys found in /etc/ssh" >&2
		exit 1
	fi
fi
for secret in credential.secret random-seed; do
	if [[ -s "${CLEAN_ROOT}/var/lib/systemd/${secret}" ]]; then
		echo "::error::shared systemd secret found: /var/lib/systemd/${secret}" >&2
		exit 1
	fi
done
if [[ -e "${CLEAN_ROOT}/usr/etc" ]]; then
	echo "::error::/usr/etc must not exist alongside /etc" >&2
	exit 1
fi

log "ready for bootc container lint --fatal-warnings"
log "::endgroup::"
