#!/usr/bin/env bash
# QEMU VM lifecycle, serial capture, and SSH transport for the Fluorite E2E harness.
# Sourced by run-e2e.sh; not executed directly.

QEMU_PID=""
OVMF_VARS=""
SERIAL_LOG=""
SSH_PORT=""

qemu_find_firmware() {
    local name="$1"
    local f
    for f in \
        /usr/share/OVMF/"${name}".fd \
        /usr/share/OVMF/"${name}"_4M.fd \
        /usr/share/edk2/ovmf/"${name}".fd \
        /usr/share/edk2/x64/"${name}".4m.fd \
        /usr/share/qemu/"${name}".fd; do
        if [[ -f "${f}" ]]; then
            printf '%s\n' "${f}"
            return 0
        fi
    done
    return 1
}

port_in_use() {
    local port="$1"
    if command -v ss >/dev/null 2>&1; then
        ss -tln 2>/dev/null | awk -v p=":${port}" '$4 ~ (p"$") { found=1 } END { exit !found }'
        return $?
    fi
    local hex
    hex=$(printf '%04X' "${port}")
    awk -v h=":${hex}" '$4 == h && $6 == "0A" { found=1 } END { exit !found }' \
        /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

qemu_choose_ssh_port() {
    local port="${E2E_SSH_PORT:-2222}"
    local limit=$((port + 100))
    while ((port < limit)) && port_in_use "${port}"; do
        port=$((port + 1))
    done
    if ((port >= limit)); then
        die "no free SSH host port found between ${E2E_SSH_PORT:-2222} and ${limit}"
    fi
    printf '%s\n' "${port}"
}

# Start QEMU on ${1} (a raw disk image) with UEFI, user networking, SSH hostfwd,
# and serial console logging into WORK_DIR.
qemu_start() {
    local disk="$1"
    local ovmf_code ovmf_vars_src
    ovmf_code=$(qemu_find_firmware OVMF_CODE) \
        || die "OVMF firmware not found — install ovmf (Arch) or edk2-ovmf (Fedora)"
    ovmf_vars_src=$(qemu_find_firmware OVMF_VARS) \
        || die "OVMF_VARS firmware not found — install ovmf (Arch) or edk2-ovmf (Fedora)"

    OVMF_VARS="${WORK_DIR}/OVMF_VARS.fd"
    cp "${ovmf_vars_src}" "${OVMF_VARS}"
    SERIAL_LOG="${WORK_DIR}/serial.log"
    : >"${SERIAL_LOG}"
    SSH_PORT=$(qemu_choose_ssh_port)

    local -a cpu_args=(-cpu host)
    if [[ -w /dev/kvm ]]; then
        log_info "Using /dev/kvm acceleration (x86_64)"
    else
        cpu_args=(-cpu max)
        log_warn "/dev/kvm unavailable — falling back to TCG emulation (slow)"
    fi

    local qemu_args=(
        -machine q35
        -accel "$( [[ -w /dev/kvm ]] && printf kvm || printf tcg )"
        "${cpu_args[@]}"
        -smp "${VM_CPUS}"
        -m "${VM_RAM}"
        -display none
        -serial "file:${SERIAL_LOG}"
        -device virtio-vga
        -device "virtio-net-pci,netdev=net0"
        -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${SSH_PORT}-:22"
        -drive "if=pflash,format=raw,readonly=on,file=${ovmf_code}"
        -drive "if=pflash,format=raw,file=${OVMF_VARS}"
        -drive "file=${disk},if=virtio,format=raw"
    )
    if ((${#QEMU_EXTRA_ARGS[@]} > 0)); then
        qemu_args+=("${QEMU_EXTRA_ARGS[@]}")
    fi

    log_info "Booting ${disk} (SSH 127.0.0.1:${SSH_PORT}, serial ${SERIAL_LOG})"
    qemu-system-x86_64 "${qemu_args[@]}" \
        >"${WORK_DIR}/qemu.stdout" 2>"${WORK_DIR}/qemu.log" &
    QEMU_PID=$!
    sleep 1
    kill -0 "${QEMU_PID}" 2>/dev/null || die "QEMU exited immediately; see ${WORK_DIR}/qemu.log"
}

# Common ssh options; keeps CI logs clean and avoids host key prompts.
_ssh_opts() {
    printf '%s\n' \
        -o BatchMode=yes \
        -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o ConnectTimeout=10 \
        -o ServerAliveInterval=5 \
        -o ServerAliveCountMax=3 \
        -o LogLevel=ERROR \
        -i "${SSH_KEY}" \
        -p "${SSH_PORT}"
}

guest_cmd() {
    local -a opts=()
    mapfile -t opts < <(_ssh_opts)
    # SC2029: the command string is intentionally expanded locally and executed
    # on the guest by sshd; SC2094: stdin is a local script, never the remote file.
    # shellcheck disable=SC2029,SC2094
    ssh "${opts[@]}" root@127.0.0.1 "$@"
}

# Pipe a guest-side script over SSH, optionally with safe positional arguments.
guest_script() {
    local script="$1"
    shift
    local -a opts=()
    mapfile -t opts < <(_ssh_opts)
    local -a quoted=()
    local arg
    for arg in "$@"; do
        [[ "${arg}" =~ ^[a-zA-Z0-9_./:=@+-]*$ ]] || die "unsafe guest script argument: ${arg}"
        quoted+=("$(printf '%q' "${arg}")")
    done
    # SC2029: "bash -s -- ..." runs on the guest; SC2094: stdin reads the local
    # script while the remote shell only writes /tmp/fluorite-e2e, not ${script}.
    # shellcheck disable=SC2029,SC2094
    ssh "${opts[@]}" root@127.0.0.1 "bash -s -- ${quoted[*]:-}" <"${script}"
}

# Install guest helper/check scripts into the running VM.
guest_upload_scripts() {
    local script_dir="$1"
    local -a opts=()
    mapfile -t opts < <(_ssh_opts)
    local script
    guest_cmd mkdir -p /tmp/fluorite-e2e
    for script in "${script_dir}"/*.sh; do
        [[ -f "${script}" ]] || continue
        # SC2029: the remote path is built locally from the basename; SC2094:
        # stdin reads the local script while sshd writes a different remote path.
        # shellcheck disable=SC2029,SC2094
        ssh "${opts[@]}" root@127.0.0.1 "cat >/tmp/fluorite-e2e/$(basename "${script}")" <"${script}"
        guest_cmd chmod 755 "/tmp/fluorite-e2e/$(basename "${script}")"
    done
}

wait_for_ssh() {
    local timeout="${BOOT_TIMEOUT:-300}"
    local start=${SECONDS}
    local -a opts=()
    mapfile -t opts < <(_ssh_opts)
    log_info "Waiting up to ${timeout}s for guest SSH on port ${SSH_PORT}"
    while ((SECONDS - start < timeout)); do
        if ! kill -0 "${QEMU_PID}" 2>/dev/null; then
            printf 'QEMU terminated while waiting for SSH:\n' >&2
            tail -n 40 "${WORK_DIR}/qemu.log" >&2 || true
            return 1
        fi
        if ssh "${opts[@]}" root@127.0.0.1 true >/dev/null 2>&1; then
            log_info "Guest SSH is ready"
            return 0
        fi
        sleep 2
    done
    printf 'Timed out waiting for guest SSH; serial console tail:\n' >&2
    tail -n 60 "${SERIAL_LOG}" >&2 || true
    printf 'QEMU log tail:\n' >&2
    tail -n 40 "${WORK_DIR}/qemu.log" >&2 || true
    return 1
}

wait_for_ssh_down() {
    local timeout="${REBOOT_TIMEOUT:-180}"
    local start=${SECONDS}
    local -a opts=()
    mapfile -t opts < <(_ssh_opts)
    while ((SECONDS - start < timeout)); do
        if ! ssh "${opts[@]}" root@127.0.0.1 true >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
    done
    printf 'Guest SSH stayed up after reboot request\n' >&2
    return 1
}

guest_boot_id() {
    guest_cmd cat /proc/sys/kernel/random/boot_id
}

# Reboot the guest and confirm that the boot ID changed.
guest_reboot() {
    local before after
    before=$(guest_boot_id)
    log_info "Rebooting guest (boot_id=${before})"
    guest_cmd 'nohup systemctl reboot >/dev/null 2>&1 & disown' || true
    wait_for_ssh_down || return 1
    wait_for_ssh || return 1
    after=$(guest_boot_id)
    if [[ "${before}" == "${after}" ]]; then
        printf 'Guest did not reboot (boot_id unchanged: %s)\n' "${before}" >&2
        return 1
    fi
    log_info "Guest rebooted (boot_id=${after})"
}

qemu_stop() {
    if [[ -n "${QEMU_PID}" ]] && kill -0 "${QEMU_PID}" 2>/dev/null; then
        guest_cmd 'nohup systemctl poweroff >/dev/null 2>&1 & disown' >/dev/null 2>&1 || true
        for _ in {1..15}; do
            kill -0 "${QEMU_PID}" 2>/dev/null || break
            sleep 1
        done
        kill "${QEMU_PID}" 2>/dev/null || true
        wait "${QEMU_PID}" 2>/dev/null || true
    fi
    QEMU_PID=""
    if [[ -n "${OVMF_VARS}" && -f "${OVMF_VARS}" ]]; then
        rm -f "${OVMF_VARS}"
    fi
    OVMF_VARS=""
}

qemu_dump_logs() {
    if [[ -f "${SERIAL_LOG:-}" ]]; then
        log_info "Serial console log: ${SERIAL_LOG}"
    fi
    if [[ -f "${WORK_DIR}/qemu.log" ]]; then
        log_info "QEMU log: ${WORK_DIR}/qemu.log"
    fi
    if [[ -f "${WORK_DIR}/checks.log" ]]; then
        log_info "Check log: ${WORK_DIR}/checks.log"
    fi
}
