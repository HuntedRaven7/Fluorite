# syntax=docker/dockerfile:1.29@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
###############################################################################
# Fluorite — Arch Linux bootc image family (x86_64)
# Name: fluorite
#
# One Containerfile, four variants selected with `ARG VARIANT`:
#   server              pinned linux-lts + ZFS options, text console
#   server-nvidia       server + precompiled NVIDIA kernel modules + CDI
#   workstation         pinned RC kernel, Ly + Umbriel + Quickshell, mise
#   workstation-nvidia  workstation + precompiled NVIDIA kernel modules
#
# Published as ghcr.io/huntedraven7/<variant>:<stream>. There are no upstream
# OCI layers (no projectbluefin/common, no ublue-os/brew): bootc, bootupd, uupd,
# homebrew, and brew-proxy come from the signed Gems Arch repository.
#
# The name above and ARG IMAGE_NAME below are the local fallback identity used
# by OCI metadata; Justfile's IMAGE_NAME default and artifacthub-repo.yml's
# repositoryID must match it.
###############################################################################

###############################################################################
# CONTEXT STAGE
###############################################################################
# Local build phases (build/), custom declarations (custom/), and the optional
# system_files/ and packaging/ trees. Optional trees are copied when present so
# a checkout without them still builds.
FROM archlinux:latest AS ctx
COPY . /ctx-src
RUN <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p /build /custom
cp -a /ctx-src/build/. /build/
cp -a /ctx-src/custom/. /custom/
if [[ -d /ctx-src/system_files ]]; then
    cp -a /ctx-src/system_files/. /system_files/
fi
if [[ -d /ctx-src/packaging ]]; then
    cp -a /ctx-src/packaging/. /packaging/
fi
rm -rf /ctx-src
EOF

###############################################################################
# BUILDER: RC KERNEL (workstation* only)
###############################################################################
# Compiles our own packaging/linux-rc/PKGBUILD in an isolated stage and extracts
# only the package payload into /out. No compiler toolchain reaches the final
# image; server* builds produce an empty /out.
FROM archlinux:latest AS kernel-rc
ARG VARIANT=server
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache/pacman/pkg <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p /out
case "${VARIANT}" in
    workstation*) ;;
    *) echo "==> kernel-rc: skipped for ${VARIANT}"; exit 0 ;;
esac

pacman -Sy --noconfirm
pacman -S --needed --noconfirm base-devel sudo
useradd -m -s /bin/bash builder
printf 'builder ALL=(ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/builder
chmod 0440 /etc/sudoers.d/builder
install -d -o builder -g builder /build
if [[ ! -f /ctx/packaging/linux-rc/PKGBUILD ]]; then
    echo "ERROR: /ctx/packaging/linux-rc/PKGBUILD is required for workstation variants" >&2
    exit 1
fi
cp -a /ctx/packaging/linux-rc/. /build/
chown -R builder:builder /build
# Checksums are pinned in the PKGBUILD; skip keyserver-dependent PGP checks
# in the isolated builder stage (source is a pinned signed kernel.org git tag).
runuser -u builder -- env HOME=/home/builder bash -c \
    'cd /build && makepkg -s --noconfirm --nocheck --skippgpcheck'

shopt -s nullglob
packages=(/build/*.pkg.tar.zst)
if (( ${#packages[@]} == 0 )); then
    echo "ERROR: makepkg produced no linux-rc package" >&2
    exit 1
fi
mkdir -p /out/packages
cp -a "${packages[@]}" /out/packages/
EOF

###############################################################################
# BUILDER: ZFS LTS MODULE (server* only)
###############################################################################
# Builds the pinned zfs-linux-lts module against the pinned linux-lts-headers
# and extracts only the resulting .ko files. workstation* produces an empty /out.
FROM archlinux:latest AS kernel-lts
ARG VARIANT=server
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache/pacman/pkg <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p /out
case "${VARIANT}" in
    server*) ;;
    *) echo "==> kernel-lts: skipped for ${VARIANT}"; exit 0 ;;
esac

pin_value() {
    local key=$1 file line value=""
    for file in /ctx/build/pins.env /ctx/build/pins-*.env; do
        [[ -f "${file}" ]] || continue
        while IFS= read -r line || [[ -n "${line}" ]]; do
            line="${line%%#*}"
            if [[ "${line}" =~ ^[[:space:]]*(PIN_)?([A-Za-z0-9@._+:-]+)[[:space:]]*=[[:space:]]*([A-Za-z0-9._:+~-]+)[[:space:]]*$ ]]; then
                if [[ -z "${value}" && "${BASH_REMATCH[2]}" == "${key}" ]]; then
                    value="${BASH_REMATCH[3]}"
                fi
            fi
        done < "${file}"
    done
    [[ -n "${value}" ]] && printf '%s\n' "${value}"
}

lts_ver="$(pin_value linux-lts)"
zfs_ver="$(pin_value zfs-linux-lts)"
[[ -n "${lts_ver}" && -n "${zfs_ver}" ]] || { echo "ERROR: linux-lts and zfs-linux-lts must be pinned" >&2; exit 1; }
echo "==> Building ZFS modules for linux-lts=${lts_ver} (zfs=${zfs_ver})"

pacman -Sy --noconfirm
pacman -S --needed --noconfirm base-devel sudo "linux-lts=${lts_ver}" "linux-lts-headers=${lts_ver}"
useradd -m -s /bin/bash builder
printf 'builder ALL=(ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/builder
chmod 0440 /etc/sudoers.d/builder
install -d -o builder -g builder /build
for pkg in zfs-utils zfs-linux-lts; do
    curl --fail --location --retry 3 --silent --show-error \
        "https://aur.archlinux.org/cgit/aur.git/snapshot/${pkg}.tar.gz" \
        -o "/tmp/${pkg}.tar.gz"
    mkdir -p "/build/${pkg}"
    tar -xzf "/tmp/${pkg}.tar.gz" -C "/build/${pkg}" --strip-components=1
done
chown -R builder:builder /build
runuser -u builder -- env HOME=/home/builder bash -c \
    'cd /build/zfs-utils && makepkg -s --noconfirm --nocheck --skippgpcheck'
# zfs-linux-lts declares an exact zfs-utils dependency; its matching package
# was just built above, so skip makepkg's dependency resolution for it.
runuser -u builder -- env HOME=/home/builder bash -c \
    'cd /build/zfs-linux-lts && makepkg -s --noconfirm --nocheck --nodeps --skippgpcheck'

shopt -s nullglob
packages=(/build/zfs-utils/*.pkg.tar.zst /build/zfs-linux-lts/*.pkg.tar.zst)
if (( ${#packages[@]} == 0 )); then
    echo "ERROR: makepkg produced no ZFS packages" >&2
    exit 1
fi
mkdir -p /out/packages
cp -a "${packages[@]}" /out/packages/
EOF

###############################################################################
# BUILDER: NVIDIA DKMS MODULES (*-nvidia only)
###############################################################################
# Compiles nvidia-open-dkms against the exact pinned kernel headers (RC headers
# come from kernel-rc; LTS headers come from Arch). Only .ko files reach /out.
FROM archlinux:latest AS nvidia-build
ARG VARIANT=server
COPY --from=kernel-rc /out/packages/ /packages/
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache/pacman/pkg <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p /out
case "${VARIANT}" in
    *-nvidia) ;;
    *) echo "==> nvidia-build: skipped for ${VARIANT}"; exit 0 ;;
esac

pin_value() {
    local key=$1 file line value=""
    for file in /ctx/build/pins.env /ctx/build/pins-*.env; do
        [[ -f "${file}" ]] || continue
        while IFS= read -r line || [[ -n "${line}" ]]; do
            line="${line%%#*}"
            if [[ "${line}" =~ ^[[:space:]]*(PIN_)?([A-Za-z0-9@._+:-]+)[[:space:]]*=[[:space:]]*([A-Za-z0-9._:+~-]+)[[:space:]]*$ ]]; then
                if [[ -z "${value}" && "${BASH_REMATCH[2]}" == "${key}" ]]; then
                    value="${BASH_REMATCH[3]}"
                fi
            fi
        done < "${file}"
    done
    [[ -n "${value}" ]] && printf '%s\n' "${value}"
}

case "${VARIANT}" in
    server-*)
        pacman -Sy --noconfirm
        pacman -S --needed --noconfirm "linux-lts-headers=$(pin_value linux-lts-headers)"
        ;;
    *)
        pacman -Sy --noconfirm
        # shellcheck disable=SC2086
        pacman -U --noconfirm /packages/linux-rc-headers-*.pkg.tar.zst
        ;;
esac
kver="$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | tail -n1)"
[[ -n "${kver}" && -d "/usr/lib/modules/${kver}/build" ]] || { echo "ERROR: kernel headers for ${kver} not found" >&2; exit 1; }

pacman -S --needed --noconfirm base-devel dkms "nvidia-open-dkms=$(pin_value nvidia-open-dkms)"
src_dir="$(find /usr/src -mindepth 1 -maxdepth 1 -type d -name 'nvidia*' | sort | head -n1)"
[[ -n "${src_dir}" ]] || { echo "ERROR: nvidia-open-dkms source not found in /usr/src" >&2; exit 1; }
name="$(basename "${src_dir}")"
mod_ver="${name#*-}"
mod_name="${name%-*}"
[[ -n "${mod_ver}" && -n "${mod_name}" ]] || { echo "ERROR: cannot parse DKMS source directory ${name}" >&2; exit 1; }

dkms add -m "${mod_name}" -v "${mod_ver}" || true
dkms install -m "${mod_name}" -v "${mod_ver}" -k "${kver}"
out_dir="/out/usr/lib/modules/${kver}/updates/dkms"
mkdir -p "${out_dir}"
shopt -s nullglob
modules=("/usr/lib/modules/${kver}/updates/dkms/"*.ko*)
if (( ${#modules[@]} == 0 )); then
    echo "ERROR: DKMS produced no NVIDIA modules for ${kver}" >&2
    exit 1
fi
cp -a "${modules[@]}" "${out_dir}/"
EOF

###############################################################################
# FINAL SYSTEM IMAGE
###############################################################################
FROM archlinux:latest AS system
ARG VARIANT=server
ARG IMAGE_NAME="fluorite"
ARG IMAGE_VENDOR="huntedraven7"
ARG BASE_IMAGE_NAME="archlinux"
ARG VERSION=""
ARG IMAGE_REF="main"

# Compiled artifacts only: no builder users, compilers, or DKMS sources.
COPY --from=kernel-rc /out/packages/ /packages/
COPY --from=kernel-lts /out/packages/ /packages/
COPY --from=nvidia-build /out/ /
ENV KERNEL_PACKAGE_DIR=/packages

### PHASES
## Exactly one RUN per phase, in order. /ctx is the context stage bind mount;
## /usr/lib/sysimage/pacman/cache/pkg is a cache mount so downloads do not bloat
## image layers while the pacman DB persists in /usr/lib/sysimage/pacman.
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/usr/lib/sysimage/pacman/cache/pkg \
    --mount=type=tmpfs,dst=/boot \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/00-setup.sh

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/usr/lib/sysimage/pacman/cache/pkg \
    --mount=type=tmpfs,dst=/boot \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/10-packages.sh

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/usr/lib/sysimage/pacman/cache/pkg \
    --mount=type=tmpfs,dst=/boot \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/20-kernel.sh

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/usr/lib/sysimage/pacman/cache/pkg \
    --mount=type=tmpfs,dst=/boot \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/30-runtime.sh

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/usr/lib/sysimage/pacman/cache/pkg \
    --mount=type=tmpfs,dst=/boot \
    --mount=type=tmpfs,dst=/tmp \
    /bin/bash -c 'case "${VARIANT}" in *-nvidia) exec /ctx/build/40-nvidia.sh ;; *) echo "==> Phase 40 skipped for ${VARIANT}" ;; esac'

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/usr/lib/sysimage/pacman/cache/pkg \
    --mount=type=tmpfs,dst=/boot \
    --mount=type=tmpfs,dst=/tmp \
    /bin/bash -c 'case "${VARIANT}" in workstation*) exec /ctx/build/50-workstation.sh ;; *) echo "==> Phase 50 skipped for ${VARIANT}" ;; esac'

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/usr/lib/sysimage/pacman/cache/pkg \
    --mount=type=tmpfs,dst=/boot \
    --mount=type=tmpfs,dst=/tmp \
    /bin/bash -c 'case "${VARIANT}" in server*) exec /ctx/build/60-server.sh ;; *) echo "==> Phase 60 skipped for ${VARIANT}" ;; esac'

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=tmpfs,dst=/boot \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/70-initramfs.sh

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=tmpfs,dst=/boot \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/80-finalize.sh

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=tmpfs,dst=/boot \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/90-cleanup.sh

### IMAGE METADATA
## Volatile values are declared last so a new commit or timestamp only
## invalidates the label layer, never the package or phase layers above.
ARG SHA_HEAD_SHORT=""
ARG IMAGE_CREATED=""
ARG IMAGE_DESC="Fluorite — Arch Linux bootc image"
ARG IMAGE_LOGO_URL="https://raw.githubusercontent.com/HuntedRaven7/Fluorite/main/assets/logo.png"
ARG IMAGE_KEYWORDS="bootc,archlinux,composefs,fluorite"
ARG UBLUE_IMAGE_TAG="stable"

LABEL org.opencontainers.image.title="${IMAGE_NAME}" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${SHA_HEAD_SHORT}" \
      org.opencontainers.image.description="${IMAGE_DESC}" \
      org.opencontainers.image.source="https://github.com/${IMAGE_VENDOR}/${IMAGE_NAME}/blob/${IMAGE_REF}/Containerfile" \
      org.opencontainers.image.url="https://github.com/${IMAGE_VENDOR}/${IMAGE_NAME}" \
      org.opencontainers.image.vendor="${IMAGE_VENDOR}" \
      org.opencontainers.image.created="${IMAGE_CREATED}" \
      io.artifacthub.package.readme-url="https://raw.githubusercontent.com/${IMAGE_VENDOR}/${IMAGE_NAME}/refs/heads/main/README.md" \
      io.artifacthub.package.logo-url="${IMAGE_LOGO_URL}" \
      io.artifacthub.package.keywords="${IMAGE_KEYWORDS}" \
      io.artifacthub.package.license="Apache-2.0" \
      io.artifacthub.package.deprecated="false" \
      containers.bootc="1"

CMD ["/usr/lib/systemd/systemd"]

### LINTING
RUN bootc container lint --fatal-warnings

###############################################################################
# OPTIONAL RECHUNKING (ENABLE_RECHUNKING)
###############################################################################
# When chunkah rechunking is enabled, append this stage and target it:
#
#   FROM quay.io/centos-bootc/bootc-image-builder:latest AS chunkah
#   COPY --from=system / /rootfs
#   RUN chunkah rechunk --rootfs /rootfs --output /rechunked
#   FROM scratch AS rechunked
#   COPY --from=chunkah /rechunked /
#
# Standard ostree-backed composefs ships first; sealed composefs-native UKI and
# Secure Boot are a later phase.
