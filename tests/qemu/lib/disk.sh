#!/usr/bin/env bash
# Build a bootable disk image from a Fluorite OCI image.
# Sourced by run-e2e.sh; not executed directly.

disk_load_tar() {
    local archive="$1"
    local tag="$2"
    log_info "Loading ${archive} as ${tag}"
    # podman load names the image from its tags; retag to our local name.
    local loaded
    loaded=$(podman load --input "${archive}" 2>&1 | awk '/Loaded image:/ {print $NF}' | tail -n 1)
    [[ -n "${loaded}" ]] || die "could not determine loaded image tag from ${archive}"
    podman tag "${loaded}" "${tag}"
    printf '%s\n' "${tag}"
}

# Resolve a CLI image argument (reference, .ref file, .tar archive, OCI layout
# directory) into a podman-compatible image reference.
# Usage: disk_resolve_image <image-or-path> <variant> [suffix] [extra-tag]
disk_resolve_image() {
    local input="$1"
    local variant="$2"
    local suffix="${3:-base}"
    local extra_tag="${4:-}"
    local ref_file
    local tag="localhost/fluorite-e2e-${variant}:${suffix}"

    if [[ -d "${input}" ]]; then
        # A directory of images: look for <variant>.ref, <variant>-<suffix>.ref,
        # <variant>-<extra_tag>.ref, .tar archives, .oci layouts, or an OCI
        # layout directory named <variant>.
        local candidates=()
        if [[ -n "${extra_tag}" ]]; then
            candidates+=(
                "${input}/${variant}-${extra_tag}.ref"
                "${input}/${variant}.${extra_tag}.ref"
                "${input}/${variant}-${extra_tag}.tar"
                "${input}/${variant}.${extra_tag}.tar"
            )
        fi
        candidates+=(
            "${input}/${variant}.ref"
            "${input}/${variant}-${suffix}.ref"
            "${input}/${variant}-${suffix}.tar"
            "${input}/${variant}.tar"
        )
        local candidate
        for candidate in "${candidates[@]}"; do
            [[ -f "${candidate}" ]] || continue
            case "${candidate}" in
                *.ref)
                    read -r ref_file <"${candidate}"
                    [[ -n "${ref_file}" ]] || die "empty image reference in ${candidate}"
                    printf '%s\n' "${ref_file}"
                    ;;
                *.tar)
                    disk_load_tar "${candidate}" "${tag}"
                    ;;
            esac
            return 0
        done
        for candidate in "${input}/${variant}-${suffix}.oci" "${input}/${variant}.oci"; do
            if [[ -d "${candidate}" ]]; then
                printf 'oci-layout:%s:e2e\n' "${candidate}"
                return 0
            fi
        done
        if [[ -d "${input}/${variant}" ]]; then
            printf 'dir:%s/%s\n' "${input}" "${variant}"
            return 0
        fi
        die "no image found for variant '${variant}' in ${input} (expected ${variant}.ref, ${variant}.tar, ${variant}.oci, or ${variant}/)"
    fi

    if [[ -f "${input}" ]]; then
        case "${input}" in
            *.tar) disk_load_tar "${input}" "${tag}" ;;
            *.ref)
                read -r ref_file <"${input}"
                [[ -n "${ref_file}" ]] || die "empty image reference in ${input}"
                printf '%s\n' "${ref_file}"
                ;;
            *) die "unsupported file '${input}' (expected a .ref or .tar file)" ;;
        esac
        return 0
    fi

    printf '%s\n' "${input}"
}

# Generate an ephemeral ed25519 keypair used only for this test run.
# Sets SSH_KEY (private) and SSH_PUB (public).
disk_prepare_ssh_key() {
    SSH_KEY="${WORK_DIR}/id_ed25519"
    SSH_PUB="${WORK_DIR}/id_ed25519.pub"
    ssh-keygen -q -t ed25519 -N '' -f "${SSH_KEY}" -C 'fluorite-e2e'
    chmod 600 "${SSH_KEY}"
}

# Write a bootc-image-builder config with root SSH key and serial console karg.
disk_write_bib_config() {
    local config="$1"
    local pubkey="$2"
    local key_text
    key_text=$(<"${pubkey}")
    cat >"${config}" <<EOF
[[customizations.user]]
name = "root"
ssh-authorized-keys = ["${key_text}"]

[[customizations.kernel]]
append = ["console=ttyS0,115200n8"]
EOF
}

# Build ${WORK_DIR}/disk.raw from ${IMAGE_REF} using the selected backend.
disk_build() {
    local disk="${WORK_DIR}/disk.raw"
    local backend="${DISK_BACKEND:-bootc-install}"

    case "${backend}" in
        bootc-install)
            # `bootc install to-disk` runs inside a privileged container of the
            # very image under test. --via-loopback lets it install into a sparse
            # raw file instead of a host block device; --generic-image avoids
            # host-specific bootloader tuning; --karg enables QEMU's serial console.
            qemu-img create -f raw "${disk}" "${DISK_SIZE}" >/dev/null
            log_info "Installing ${IMAGE_REF} to ${disk} via privileged bootc install to-disk"
            podman run \
                --rm \
                --privileged \
                --net=host \
                --pid=host \
                --security-opt label=disable \
                -v /dev:/dev \
                -v "${WORK_DIR}:/target" \
                --entrypoint /usr/bin/bootc \
                "${IMAGE_REF}" \
                install to-disk \
                    --generic-image \
                    --via-loopback \
                    --wipe \
                    --karg=console=ttyS0,115200n8 \
                    --root-ssh-authorized-keys /target/id_ed25519.pub \
                    /target/disk.raw
            ;;
        image-builder)
            local bib_work="${WORK_DIR}/bib"
            local config="${WORK_DIR}/bib-config.toml"
            mkdir -p "${bib_work}/output"
            disk_write_bib_config "${config}" "${SSH_PUB}"
            local bib_args=(
                --type raw
                --bootc-ref "${IMAGE_REF}"
                --config /config.toml
            )
            if [[ -n "${ROOTFS:-}" ]]; then
                bib_args+=(--rootfs "${ROOTFS}")
            fi
            log_info "Installing ${IMAGE_REF} to ${disk} via image-builder"
            podman run \
                --rm \
                --privileged \
                --net=host \
                --security-opt label=disable \
                -v "${config}:/config.toml:ro" \
                -v "${bib_work}/output:/output" \
                -v /var/lib/containers/storage:/var/lib/containers/storage \
                "${BIB_IMAGE}" \
                "${bib_args[@]}"
            local built="${bib_work}/output/image/disk.raw"
            [[ -f "${built}" ]] || die "image-builder did not produce ${built}"
            mv "${built}" "${disk}"
            ;;
        *)
            die "unknown disk backend '${backend}' (expected bootc-install or image-builder)"
            ;;
    esac

    [[ -s "${disk}" ]] || die "bootable disk image ${disk} was not created"
    log_info "Bootable disk ready: ${disk} ($(du -h "${disk}" | cut -f1) allocated)"
}

# Verify that the OCI image has no baked SSH host keys (and report machine-id state).
# Runs on the image itself, before the guest boots and generates its own keys.
disk_check_image() {
    local check_script
    check_script=$(cat <<'EOF'
set -euo pipefail
keys=$(find /etc/ssh -maxdepth 1 -name 'ssh_host_*' -print 2>/dev/null || true)
if [[ -n "${keys}" ]]; then
    echo "Baked SSH host keys found:"
    echo "${keys}"
    exit 1
fi
echo "No baked SSH host keys in /etc/ssh"
if [[ -f /etc/machine-id ]] && [[ "$(cat /etc/machine-id)" != "uninitialized" ]]; then
    echo "NOTE: /etc/machine-id is baked into the image" >&2
fi
EOF
)
    run_check "image has no baked SSH host keys" \
        podman run --rm --entrypoint /usr/bin/bash "${IMAGE_REF}" -c "${check_script}"
    # Keep the public key text referenced for diagnostics/dry-run consistency.
    [[ -s "${SSH_PUB}" ]] || die "missing generated SSH public key ${SSH_PUB}"
}
