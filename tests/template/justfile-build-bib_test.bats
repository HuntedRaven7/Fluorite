#!/usr/bin/env bats
# Unit tests for the Bootc Image Builder path in the Arch Justfile:
# `_build-bib`, `build-qcow2`, `build-raw` and `build-iso`, plus the BIB configs.
#
# An ISO must be built against the published ghcr.io/<owner>/<variant>:<tag>
# reference rather than a localhost tag, so an installed system's bootc origin
# can actually pull updates. `podman` and `sudo` are stubbed on PATH so the
# recipes never run a privileged container.
#
# Run with: bats tests/template/justfile-build-bib_test.bats

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/../.."

setup() {
    if ! command -v just &>/dev/null; then
        skip "just is not installed"
    fi
    unset GITHUB_REPOSITORY_OWNER

    TEST_ROOT="${BATS_TEST_TMPDIR:-${BATS_TMPDIR}}/justfile-bib.${BATS_TEST_NUMBER:-0}.$$"
    STUB_BIN="${TEST_ROOT}/stub-bin"
    SANDBOX="${TEST_ROOT}/repo"
    PODMAN_LOG="${TEST_ROOT}/logs/podman.log"
    SUDO_LOG="${TEST_ROOT}/logs/sudo.log"

    mkdir -p "${STUB_BIN}" "${TEST_ROOT}/logs" "${SANDBOX}/iso"
    cp "${REPO_ROOT}/Justfile" "${SANDBOX}/Justfile"
    cp "${REPO_ROOT}/iso/disk.toml" "${SANDBOX}/iso/disk.toml"
    cp "${REPO_ROOT}/iso/iso.toml" "${SANDBOX}/iso/iso.toml"

    export PATH="${STUB_BIN}:${PATH}"
    export PODMAN_LOG SUDO_LOG
    export STUB_BIB_STATUS=0

    cat >"${STUB_BIN}/podman" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${PODMAN_LOG}"
outdir=""
prev=""
for arg in "$@"; do
    [[ "${prev}" == "-v" && "${arg}" == *":/output" ]] && outdir="${arg%%:/output}"
    prev="${arg}"
done
if [[ -n "${outdir}" && "${STUB_BIB_STATUS:-0}" -eq 0 ]]; then
    mkdir -p "${outdir}/qcow2"
    printf 'disk\n' >"${outdir}/qcow2/disk.qcow2"
fi
exit "${STUB_BIB_STATUS:-0}"
EOF
    cat >"${STUB_BIN}/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${SUDO_LOG}"
exec "$@"
EOF
    chmod +x "${STUB_BIN}"/*
}

teardown() {
    chmod -R u+w "${TEST_ROOT}" 2>/dev/null || true
    rm -rf "${TEST_ROOT}"
}

run_just() {
    run env -u SSH_ASKPASS SUDO_USER=bats bash -c "cd '${SANDBOX}' && just \"\$@\"" _ "$@"
}

bib_run_args() {
    grep -m1 -- '--rootfs=btrfs' "${PODMAN_LOG}"
}

@test "build-qcow2: passes the local variant image and qcow2 type to image-builder" {
    run_just build-qcow2 localhost/server stable-testing
    [ "$status" -eq 0 ]
    local args
    args="$(bib_run_args)"
    [[ "${args}" == *"--type qcow2"* ]]
    [[ "${args}" == *"--rootfs=btrfs"* ]]
    [[ "${args}" == *"localhost/server:stable-testing"* ]]
}

@test "build-raw: passes the raw type and disk.toml" {
    run_just build-raw localhost/workstation stable-testing
    [ "$status" -eq 0 ]
    [[ "$(bib_run_args)" == *"--type raw"* ]]
    grep -Fq -- "-v ${SANDBOX}/iso/disk.toml:/config.toml:ro" "${PODMAN_LOG}"
}

@test "build-iso: pulls and tags the published ghcr.io variant reference" {
    run_just build-iso localhost/server stable
    [ "$status" -eq 0 ]
    grep -Fq 'pull ghcr.io/huntedraven7/server:stable' "${PODMAN_LOG}"
    grep -Fq 'tag ghcr.io/huntedraven7/server:stable localhost/server:stable' "${PODMAN_LOG}"
    [[ "$(bib_run_args)" == *"ghcr.io/huntedraven7/server:stable"* ]]
    [[ "$(bib_run_args)" != *"localhost/server:stable"* ]]
    grep -Fq -- "-v ${SANDBOX}/iso/iso.toml:/config.toml:ro" "${PODMAN_LOG}"
}

@test "build-iso: honours GITHUB_REPOSITORY_OWNER for the published reference" {
    GITHUB_REPOSITORY_OWNER="huntedraven7" run_just build-iso localhost/workstation-nvidia stable-testing
    [ "$status" -eq 0 ]
    [[ "$(bib_run_args)" == *"ghcr.io/huntedraven7/workstation-nvidia:stable-testing"* ]]
}

@test "build-qcow2: a failed BIB run leaves no output directory behind" {
    STUB_BIB_STATUS=1 run_just build-qcow2 localhost/server stable-testing
    [ "$status" -ne 0 ]
    [ ! -e "${SANDBOX}/output" ]
}

@test "build-qcow2: a successful BIB run moves the disk into output/" {
    run_just build-qcow2 localhost/server stable-testing
    [ "$status" -eq 0 ]
    [ -f "${SANDBOX}/output/qcow2/disk.qcow2" ]
}
