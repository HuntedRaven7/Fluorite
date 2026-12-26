#!/usr/bin/env bats
# Contract: the Arch four-variant gates in build scripts and Containerfile.
#
# Workstation-only (mise, Ly, Umbriel, Quickshell), server-only (ZFS, Docker,
# nftables) and *-nvidia-only (NVIDIA userspace + DKMS-built modules) stacks
# must never leak across variants. Builder toolchains stay in isolated stages,
# and no projectbluefin/common or ublue-os/brew layer enters the image.
#
# Run with: bats tests/template/arch-variant-gates_test.bats

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
CONTAINERFILE="${REPO_ROOT}/Containerfile"

@test "variant gates: Containerfile uses archlinux:latest and one RUN per phase" {
    grep -q '^FROM archlinux:latest AS ctx$' "${CONTAINERFILE}"
    grep -q '^FROM archlinux:latest AS system$' "${CONTAINERFILE}"
    grep -q '^ARG VARIANT=server$' "${CONTAINERFILE}"
    for phase in 00-setup 10-packages 20-kernel 30-runtime 40-nvidia 50-workstation 60-server 70-initramfs 80-finalize 90-cleanup; do
        grep -Fq "/ctx/build/${phase}.sh" "${CONTAINERFILE}"
    done
    grep -q '^LABEL containers.bootc="1"' "${CONTAINERFILE}" || \
        grep -q 'containers.bootc="1"' "${CONTAINERFILE}"
    grep -q '^RUN bootc container lint --fatal-warnings$' "${CONTAINERFILE}"
}

@test "variant gates: no Common or Brew OCI layers in active Containerfile lines" {
    run bash -c "grep -nE 'COPY --from=ghcr\.io/(projectbluefin|ublue-os)|projectbluefin/common|ublue-os/brew' '${CONTAINERFILE}' | grep -vE '^[0-9]+:[[:space:]]*#'"
    [ "$status" -ne 0 ]
    grep -Fq 'ENABLE_RECHUNKING' "${CONTAINERFILE}"
}

@test "variant gates: NVIDIA phase is a no-op on non-NVIDIA variants" {
    local nvidia_script="${REPO_ROOT}/build/40-nvidia.sh"
    grep -q 'nvidia_is_nvidia_variant || exit 0' "${nvidia_script}"
    run env VARIANT=server bash "${nvidia_script}"
    [ "$status" -eq 0 ]
    run env VARIANT=workstation bash "${nvidia_script}"
    [ "$status" -eq 0 ]
    grep -q 'server-nvidia) headers_pkg="linux-lts-headers"' "${nvidia_script}"
    grep -q 'workstation-nvidia) headers_pkg="linux-rc-headers"' "${nvidia_script}"
    grep -q 'nvidia_check_vermagic' "${nvidia_script}"
}

@test "variant gates: mise and the desktop stack are workstation-only" {
    local ws="${REPO_ROOT}/build/50-workstation.sh"
    grep -q 'workstation|workstation-nvidia' "${ws}"
    grep -q 'server|server-nvidia' "${ws}"
    grep -q 'mise' "${ws}"
    grep -Fq '/ctx/build/50-workstation.sh' "${CONTAINERFILE}"
    local pins="${REPO_ROOT}/build/pins-workstation.env"
    for pkg in ly umbriel quickshell xdg-desktop-portal-umbriel mise; do
        grep -qE "^${pkg}=" "${pins}"
    done
}

@test "variant gates: ZFS, Docker and nftables are server-only" {
    local srv="${REPO_ROOT}/build/60-server.sh"
    grep -q 'server|server-nvidia' "${srv}"
    grep -q 'docker' "${srv}"
    grep -q 'nftables' "${srv}"
    grep -q 'zfs' "${srv}"
    grep -Fq '/ctx/build/60-server.sh' "${CONTAINERFILE}"
}

@test "variant gates: build toolchains are confined to builder stages" {
    local final_stage
    final_stage="$(awk '/^FROM[[:space:]]+.*AS[[:space:]]+system/{found=1} found' "${CONTAINERFILE}")"
    run grep -nE 'pacman -S.*(base-devel|yay|dkms|gcc)|makepkg' <<<"${final_stage}"
    [ "$status" -ne 0 ]
    grep -q 'build_packages=(base-devel yay dkms gcc)' "${REPO_ROOT}/build/90-cleanup.sh"
}
