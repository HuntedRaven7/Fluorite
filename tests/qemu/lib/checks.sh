#!/usr/bin/env bash
# Orchestration of host-side, boot, variant, persistence, and update/rollback checks.
# Sourced by run-e2e.sh; not executed directly.

# Parse build/pins*.env into a merged `name version` map and a variant-specific
# required-package list. Pin files are read in sorted order (later files win).
checks_extract_pins() {
    local repo_root="$1"
    local out="${WORK_DIR}/pins.expected"
    local required="${WORK_DIR}/pins.required"
    local pins_files=()
    local f required_pkgs=() kernel
    while IFS= read -r -d '' f; do
        pins_files+=("${f}")
    done < <(find "${repo_root}/build" -maxdepth 1 -type f -name 'pins*.env' -print0 2>/dev/null | sort -z)
    if ((${#pins_files[@]} == 0)); then
        die "no build/pins*.env found under ${repo_root}/build — pin files are required"
    fi
    for f in "${pins_files[@]}"; do
        log_info "Reading pins from ${f}"
    done
    # tac + sort -u -k1,1 keeps the last definition of each package.
    for f in "${pins_files[@]}"; do
        sed -nE "s/^[[:space:]]*(export[[:space:]]+)?([A-Za-z0-9_@.+.-]+)=[\"']?([^\"'#[:space:]]+)[\"']?.*\$/\2 \3/p" \
            "${f}"
    done | tac | sort -k1,1 -u | sort >"${out}"
    [[ -s "${out}" ]] || die "no pins parsed from ${pins_files[*]}"

    required_pkgs=(bootc bootupd uupd homebrew brew-proxy nftables just)
    case "${VARIANT}" in
        server*)
            required_pkgs+=(docker openssh zfs-utils)
            kernel="linux-lts"
            ;;
        workstation*)
            required_pkgs+=(ly umbriel quickshell xdg-desktop-portal-umbriel mise)
            kernel="linux-rc"
            ;;
    esac
    case "${VARIANT}" in
        *-nvidia) required_pkgs+=(nvidia-utils nvidia-container-toolkit) ;;
    esac
    required_pkgs+=("${kernel}")
    printf '%s\n' "${required_pkgs[@]}" | sort -u >"${required}"

    log_info "Expecting $(wc -l <"${out}") pin definitions; $(wc -l <"${required}") required packages for ${VARIANT}"
    PINS_FILE="${out}"
    PINS_REQUIRED_FILE="${required}"
}

# Full E2E flow for one variant.
checks_run() {
    local scripts="${HARNESS_DIR}/guest"
    local pins_guest="/tmp/fluorite-e2e/pins.expected"
    local required_guest="/tmp/fluorite-e2e/pins.required"
    local machine_id marker_value

    disk_check_image

    if ! qemu_start "${WORK_DIR}/disk.raw"; then
        qemu_dump_logs
        return 1
    fi

    guest_upload_scripts "${scripts}"
    guest_cmd "cat >${pins_guest}" <"${PINS_FILE}" || die "failed to upload pins file to guest"
    guest_cmd "cat >${required_guest}" <"${PINS_REQUIRED_FILE}" || die "failed to upload required pins file to guest"

    marker_value=$(date -u +%Y%m%dT%H%M%SZ)-"${VARIANT}"
    machine_id=$(guest_script "${scripts}/seed-state.sh" "${marker_value}" | sed -nE 's/^machine-id: //p')
    if [[ ! "${machine_id}" =~ ^[0-9a-f]{32}$ ]]; then
        die "could not read a valid machine-id from guest (got '${machine_id}')"
    fi

    log_info "=== Common checks (${VARIANT}) ==="
    run_check "composefs, fs-verity, bootc status, pins, uupd, ujust, /etc+/var, machine-id" \
        guest_script "${scripts}/check-base.sh" "${pins_guest}" "${required_guest}"

    log_info "=== Variant checks (${VARIANT}) ==="
    run_check "${VARIANT} checks" guest_script "${scripts}/check-${VARIANT}.sh"

    log_info "=== Reboot persistence (${VARIANT}) ==="
    if run_check "guest reboot" guest_reboot; then
        run_check "state after reboot" guest_script "${scripts}/verify-state.sh" "${machine_id}" "${pins_guest}" "${required_guest}"
    fi

    if [[ -n "${UPDATE_REF:-}" ]]; then
        log_info "=== Update and rollback (${VARIANT}) -> ${UPDATE_REF} ==="
        if run_check "upgrade via uupd --apply / bootc upgrade" \
            guest_script "${scripts}/upgrade.sh" "${UPDATE_REF}"; then
            if run_check "reboot into updated deployment" guest_reboot; then
                run_check "state after update" guest_script "${scripts}/verify-state.sh" "${machine_id}" "${pins_guest}" "${required_guest}"
            fi
            if run_check "bootc rollback" guest_script "${scripts}/rollback.sh"; then
                if run_check "reboot into rolled-back deployment" guest_reboot; then
                    run_check "state after rollback" guest_script "${scripts}/verify-state.sh" "${machine_id}" "${pins_guest}" "${required_guest}"
                fi
            fi
        fi
    fi

    qemu_stop
    qemu_dump_logs
    e2e_summary
}
