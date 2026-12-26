#!/usr/bin/env bash
# Fluorite QEMU end-to-end test harness (x86_64 only).
# Builds a bootable disk from a built variant OCI image, boots it under QEMU with
# KVM (TCG fallback), and verifies composefs, pins, ujust, variant features,
# persistence, and upgrade/rollback.
set -euo pipefail

HARNESS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${HARNESS_DIR}/../.." && pwd)"
# shellcheck source=tests/qemu/lib/common.sh
source "${HARNESS_DIR}/lib/common.sh"
# shellcheck source=tests/qemu/lib/disk.sh
source "${HARNESS_DIR}/lib/disk.sh"
# shellcheck source=tests/qemu/lib/qemu.sh
source "${HARNESS_DIR}/lib/qemu.sh"
# shellcheck source=tests/qemu/lib/checks.sh
source "${HARNESS_DIR}/lib/checks.sh"

VARIANTS=(server server-nvidia workstation workstation-nvidia)
# shellcheck source=tests/qemu/config/variants.env
# shellcheck disable=SC1091
source "${HARNESS_DIR}/config/variants.env"

IMAGE_INPUT=""
VARIANT=""
SECOND_TAG=""
UPDATE_INPUT=""
DISK_BACKEND="bootc-install"
DISK_IMAGE=""
ROOTFS=""
UPDATER="auto"
OUTPUT_ROOT=""
DISK_SIZE="32G"
VM_RAM="8192"
VM_CPUS="4"
BOOT_TIMEOUT="300"
REBOOT_TIMEOUT="180"
E2E_SSH_PORT="2222"
BIB_IMAGE="quay.io/centos-bootc/bootc-image-builder:latest"
E2E_REQUIRE_GPU="0"
E2E_UPDATER="auto"
DRY_RUN="0"
QEMU_EXTRA_ARGS=()
# Consumed by sourced lib/guest scripts; export so shellcheck sees external use.
export ROOTFS BOOT_TIMEOUT REBOOT_TIMEOUT E2E_SSH_PORT BIB_IMAGE E2E_REQUIRE_GPU E2E_UPDATER
POSITIONAL=()

usage() {
    cat <<'EOF'
Usage: tests/qemu/run-e2e.sh [OPTIONS] [IMAGE-OR-DIR VARIANT [SECOND-TAG]]

Fluorite QEMU end-to-end harness. x86_64 only; aarch64 waits on Gems#23
(https://github.com/HuntedRaven7/Gems/issues/23).

Arguments (positional or flags):
  IMAGE-OR-DIR        Built OCI image ref, .ref/.tar file, or directory of images.
                      A directory may contain <variant>.ref, <variant>.tar,
                      <variant>.oci, or an OCI layout directory <variant>/.
  VARIANT             One of: server, server-nvidia, workstation, workstation-nvidia
  SECOND-TAG          Optional second tag for update/rollback testing; resolved
                      as <base-repo>:<second-tag> or <variant>-<second-tag>.ref
                      when using an image directory.

Options:
  -i, --image REF         Built variant image reference (or directory of images).
  -v, --variant NAME      Variant name (see list above; also accepts 'all' with
                          --image-dir).
      --second-tag TAG    Second tag for update testing (same as positional arg 3).
      --update-image REF  Full reference (or .ref/.tar/OCI path) for the update.
      --disk-backend MODE 'bootc-install' (default: privileged `bootc install
                          to-disk`) or 'image-builder' (`--bootc-ref`).
      --disk-image PATH   Use an already bootable raw disk image; skip building.
      --rootfs TYPE       Pass --rootfs TYPE to image-builder (optional).
      --updater MODE      'auto' (uupd when available, else bootc), 'uupd',
                          or 'bootc' for the upgrade step.
      --require-gpu       Make nvidia-smi / --gpus all checks fatal (default:
                          best-effort on hosted CI without GPU hardware).
      --disk-size SIZE    Sparse raw disk size for bootc-install (default: 32G).
      --ram MB            Guest RAM in MiB (default: 8192).
      --cpus N            Guest vCPUs (default: 4).
      --boot-timeout SEC  Max wait for guest SSH after boot/reboot (default: 300).
      --ssh-port PORT     Preferred host SSH forwarding port (default: 2222).
      --bib-image REF     bootc-image-builder container ref.
      --qemu-arg ARG      Extra argument passed to qemu-system-x86_64 (repeatable).
      --output DIR        Artifact/log directory (default: tests/qemu/results/<variant>).
      --dry-run           Print the resolved plan without building or booting.
  -h, --help              Show this help.

Environment overrides: E2E_SSH_PORT, E2E_REQUIRE_GPU, VM_RAM, VM_CPUS,
BOOT_TIMEOUT, REBOOT_TIMEOUT, BIB_IMAGE, DISK_SIZE, DISK_BACKEND, E2E_UPDATER.

Examples:
  tests/qemu/run-e2e.sh -i localhost/server:stable-testing -v server
  tests/qemu/run-e2e.sh ghcr.io/huntedraven7/workstation:stable-testing workstation stable
  tests/qemu/run-e2e.sh --image-dir output/images --variant all --second-tag stable
  tests/qemu/run-e2e.sh -i oci-layout:/tmp/server.oci:e2e -v server \
      --update-image ghcr.io/huntedraven7/server:stable --require-gpu
EOF
}

while (($# > 0)); do
    case "$1" in
        -i|--image) IMAGE_INPUT="$2"; shift 2 ;;
        -v|--variant) VARIANT="$2"; shift 2 ;;
        --second-tag) SECOND_TAG="$2"; shift 2 ;;
        --update-image) UPDATE_INPUT="$2"; shift 2 ;;
        --disk-backend) DISK_BACKEND="$2"; shift 2 ;;
        --disk-image) DISK_IMAGE="$2"; shift 2 ;;
        --rootfs) ROOTFS="$2"; shift 2 ;;
        --updater) UPDATER="$2"; shift 2 ;;
        --require-gpu) E2E_REQUIRE_GPU="1"; shift ;;
        --disk-size) DISK_SIZE="$2"; shift 2 ;;
        --ram) VM_RAM="$2"; shift 2 ;;
        --cpus) VM_CPUS="$2"; shift 2 ;;
        --boot-timeout) BOOT_TIMEOUT="$2"; REBOOT_TIMEOUT="$2"; shift 2 ;;
        --ssh-port) E2E_SSH_PORT="$2"; shift 2 ;;
        --bib-image) BIB_IMAGE="$2"; shift 2 ;;
        --qemu-arg) QEMU_EXTRA_ARGS+=("$2"); shift 2 ;;
        --output) OUTPUT_ROOT="$2"; shift 2 ;;
        --dry-run) DRY_RUN="1"; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) die "unknown option: $1 (try --help)" ;;
        *) POSITIONAL+=("$1"); shift ;;
    esac
done

# Positional form: IMAGE-OR-DIR [VARIANT [SECOND-TAG [UPDATE-IMAGE]]]
if ((${#POSITIONAL[@]} > 0)); then
    [[ -z "${IMAGE_INPUT}" ]] || die "image specified both as an option and positionally"
    IMAGE_INPUT="${POSITIONAL[0]}"
    if ((${#POSITIONAL[@]} > 1)) && [[ -z "${VARIANT}" ]]; then
        VARIANT="${POSITIONAL[1]}"
    fi
    if ((${#POSITIONAL[@]} > 2)) && [[ -z "${SECOND_TAG}" ]]; then
        SECOND_TAG="${POSITIONAL[2]}"
    fi
    if ((${#POSITIONAL[@]} > 3)) && [[ -z "${UPDATE_INPUT}" ]]; then
        UPDATE_INPUT="${POSITIONAL[3]}"
    fi
fi

[[ -n "${IMAGE_INPUT}" ]] || { usage >&2; die "no image reference or image directory given"; }
[[ -n "${VARIANT}" ]] || { usage >&2; die "no variant given (use -v/--variant)"; }
[[ "${UPDATER}" == auto || "${UPDATER}" == uupd || "${UPDATER}" == bootc ]] \
    || die "--updater must be auto, uupd, or bootc"
[[ "${DISK_BACKEND}" == bootc-install || "${DISK_BACKEND}" == image-builder ]] \
    || die "--disk-backend must be bootc-install or image-builder"
E2E_UPDATER="${UPDATER}"

valid_variant() {
    local candidate="$1" v
    if [[ "${candidate}" == "all" ]]; then
        return 0
    fi
    for v in "${VARIANTS[@]}"; do
        [[ "${v}" == "${candidate}" ]] && return 0
    done
    return 1
}
valid_variant "${VARIANT}" || die "unknown variant '${VARIANT}' (expected one of: ${VARIANTS[*]}, or all with --image-dir)"

if [[ "$(uname -m)" != "x86_64" ]]; then
    die "QEMU E2E harness currently supports x86_64 only (aarch64 waits on Gems#23: https://github.com/HuntedRaven7/Gems/issues/23)"
fi

if [[ "${VARIANT}" == "all" && ! -d "${IMAGE_INPUT}" ]]; then
    die "--variant all requires --image-dir"
fi

# Expand 'all' into the four known variants.
RUN_VARIANTS=()
if [[ "${VARIANT}" == "all" ]]; then
    RUN_VARIANTS=("${VARIANTS[@]}")
else
    RUN_VARIANTS=("${VARIANT}")
fi

compute_update_ref() {
    local variant="$1"
    local base="$2"
    local out=""
    if [[ -n "${UPDATE_INPUT}" ]]; then
        out=$(disk_resolve_image "${UPDATE_INPUT}" "${variant}" update "${SECOND_TAG}")
    elif [[ -n "${SECOND_TAG}" ]]; then
        if [[ -d "${IMAGE_INPUT}" ]]; then
            local found=0 candidate
            for candidate in \
                "${IMAGE_INPUT}/${variant}-${SECOND_TAG}.ref" \
                "${IMAGE_INPUT}/${variant}.${SECOND_TAG}.ref" \
                "${IMAGE_INPUT}/${variant}-${SECOND_TAG}.tar" \
                "${IMAGE_INPUT}/${variant}.${SECOND_TAG}.tar"; do
                if [[ -f "${candidate}" ]]; then
                    found=1
                fi
            done
            if ((found == 0)); then
                log_warn "no second-tag image for '${variant}' (tag ${SECOND_TAG}) in ${IMAGE_INPUT}; upgrading current origin only"
                printf '\n'
                return 0
            fi
            out=$(disk_resolve_image "${IMAGE_INPUT}" "${variant}" update "${SECOND_TAG}")
        elif [[ "${base}" == *@* ]]; then
            die "--second-tag cannot be applied to a digest-pinned reference '${base}'; use --update-image"
        elif [[ "${base}" == *:* ]]; then
            out="${base%:*}:${SECOND_TAG}"
        else
            out="${base}:${SECOND_TAG}"
        fi
    fi
    printf '%s\n' "${out}"
}

run_one() {
    local variant="$1"
    VARIANT="${variant}"
    IMAGE_REF=$(disk_resolve_image "${IMAGE_INPUT}" "${variant}" base "")
    UPDATE_REF=$(compute_update_ref "${variant}" "${IMAGE_REF}")

    WORK_DIR="${OUTPUT_ROOT:-${HARNESS_DIR}/results}/${variant}"
    mkdir -p "${WORK_DIR}"
    e2e_log_init "${WORK_DIR}/checks.log"

    printf '\n=== Fluorite QEMU E2E: %s ===\n' "${variant}"
    log_info "Image:       ${IMAGE_REF}"
    log_info "Update ref:  ${UPDATE_REF:-<upgrade current origin only>}"
    log_info "Profile:     $(variant_profile "${variant}") / $(variant_kernel "${variant}")"
    log_info "Disk backend:${DISK_BACKEND} (size ${DISK_SIZE})"
    log_info "Updater:     ${E2E_UPDATER} (--updater ${UPDATER})"
    log_info "GPU checks:  $( [[ "${E2E_REQUIRE_GPU}" == "1" ]] && printf required || printf 'best-effort' )"
    log_info "QEMU:        x86_64, ${VM_CPUS} vCPU, ${VM_RAM} MiB, $( [[ -w /dev/kvm ]] && printf kvm || printf 'tcg (kvm unavailable)' )"
    log_info "Artifacts:   ${WORK_DIR}"

    if [[ "${DRY_RUN}" == "1" ]]; then
        log_info "Dry run: would build disk, boot QEMU, and run checks for ${variant}"
        return 0
    fi

    for cmd in podman qemu-system-x86_64 qemu-img ssh ssh-keygen jq awk sed; do
        require_command "${cmd}"
    done
    require_root_or_podman
    checks_extract_pins "${REPO_ROOT}"
    disk_prepare_ssh_key

    if [[ -n "${DISK_IMAGE}" ]]; then
        [[ -f "${DISK_IMAGE}" ]] || die "disk image not found: ${DISK_IMAGE}"
        log_info "Using existing disk image ${DISK_IMAGE}"
        cp --reflink=auto "${DISK_IMAGE}" "${WORK_DIR}/disk.raw"
    else
        disk_build
    fi

    checks_run
}

if [[ "${DRY_RUN}" == "1" ]]; then
    log_info "DRY RUN — no images, disks, or VMs will be created"
fi

FAILED_VARIANTS=()
for v in "${RUN_VARIANTS[@]}"; do
    # A subshell with explicit errexit keeps one variant's `die` from aborting
    # the whole multi-variant run.
    if ! ( set -euo pipefail; run_one "${v}" ); then
        FAILED_VARIANTS+=("${v}")
    fi
done

if ((${#FAILED_VARIANTS[@]} > 0)); then
    printf 'E2E FAILED for: %s\n' "${FAILED_VARIANTS[*]}" >&2
    exit 1
fi
printf 'E2E PASSED for: %s\n' "${RUN_VARIANTS[*]}"
