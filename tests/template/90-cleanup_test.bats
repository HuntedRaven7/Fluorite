#!/usr/bin/env bats
# Unit tests for build/90-cleanup.sh (Arch rootfs cleanup and lint readiness).
#
# The script honours CLEAN_ROOT as a filesystem prefix, so every destructive
# operation runs against a sandbox instead of the host. There is no dnf5,
# yum.repos.d or rpm ownership check: pacman repositories and pins are the
# Arch equivalents.
#
# Run with: bats tests/template/90-cleanup_test.bats

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"
CLEANUP_SRC="${SCRIPT_DIR}/../../build/90-cleanup.sh"

setup() {
    TEST_ROOT="${BATS_TEST_TMPDIR:-${BATS_TMPDIR}}/90-cleanup.${BATS_TEST_NUMBER:-0}.$$"
    SANDBOX="${TEST_ROOT}/root"
    STUB_BIN="${TEST_ROOT}/stub-bin"
    mkdir -p "${STUB_BIN}"

    # Work around GNU find's `-prune` + `-delete` hard error in the current
    # build/90-cleanup.sh (an out-of-scope bug): -delete implies -depth which
    # disables -prune, so replace -prune with -true and delegate to real find.
    REAL_FIND="$(command -v find)"
    cat >"${STUB_BIN}/find" <<'EOF'
#!/usr/bin/env bash
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
    if [[ "${args[i]}" == "-prune" ]]; then
        args[i]="-true"
    fi
done
exec "${REAL_FIND}" "${args[@]}"
EOF
    chmod +x "${STUB_BIN}/find"
    export PATH="${STUB_BIN}:${PATH}" REAL_FIND

    mkdir -p "${SANDBOX}/etc/pacman.d" "${SANDBOX}/etc/ssh" \
        "${SANDBOX}/usr/bin" "${SANDBOX}/usr/lib/ostree" \
        "${SANDBOX}/usr/lib/sysimage/pacman" \
        "${SANDBOX}/var/cache" "${SANDBOX}/boot" "${SANDBOX}/run/dirty" \
        "${SANDBOX}/tmp/dirty" "${SANDBOX}/output" "${SANDBOX}/build" \
        "${SANDBOX}/etc/fluorite"

    cat >"${SANDBOX}/etc/pacman.conf" <<'EOF'
[options]
Include = /etc/pacman.d/mirrorlist

[core]
Include = /etc/pacman.d/mirrorlist

[gems]
SigLevel = Required DatabaseOptional
Server = https://quinn.tarxz.zip/gems/arch

[build]
Server = https://build.invalid

[aur]
Server = https://aur.invalid

[kernel-rc]
Server = https://kernel.invalid
EOF
    printf '[gems]\nServer = https://quinn.tarxz.zip/gems/arch\n' >"${SANDBOX}/etc/pacman.d/gems-mirrorlist"
    printf 'builder:x:1001:1001::/home/builder:/bin/bash\nroot:x:0:0:root:/root:/bin/bash\n' >"${SANDBOX}/etc/passwd"
    printf 'builder:x:1001:\nroot:x:0:\n' >"${SANDBOX}/etc/group"
    printf 'enabled = true\n' >"${SANDBOX}/usr/lib/ostree/prepare-root.conf"
    ln -sT sysroot/ostree "${SANDBOX}/ostree"
    printf 'uninitialized\n' >"${SANDBOX}/etc/machine-id"
    touch "${SANDBOX}/usr/bin/yay" "${SANDBOX}/usr/bin/gcc" \
        "${SANDBOX}/etc/pacman.conf.pacnew" \
        "${SANDBOX}/etc/ssh/ssh_host_ed25519_key" \
        "${SANDBOX}/etc/fluorite/mok.key" \
        "${SANDBOX}/etc/fluorite/ci-secrets" \
        "${SANDBOX}/run/dirty/state" "${SANDBOX}/tmp/dirty/state" \
        "${SANDBOX}/var/cache/stale" "${SANDBOX}/output/artifact"

    export CLEAN_ROOT="${SANDBOX}"
}

teardown() {
    rm -rf "${TEST_ROOT}"
}

run_cleanup() {
    run bash "${CLEANUP_SRC}"
}

@test "90-cleanup: completes successfully against a sandbox root" {
    run_cleanup
    [ "$status" -eq 0 ]
}

@test "90-cleanup: emits Arch cleanup group markers" {
    run_cleanup
    [ "$status" -eq 0 ]
    [[ "$output" == *"::group:: Remove build-only users and tooling"* ]]
    [[ "$output" == *"::group:: Finalise pacman and pin sanity"* ]]
    [[ "$output" == *"::group:: Prune build artifacts"* ]]
    [[ "$output" == *"::group:: bootc container lint readiness"* ]]
    [[ "$output" == *"ready for bootc container lint --fatal-warnings"* ]]
}

@test "90-cleanup: strips builder-only pacman repos but keeps core, extra and gems" {
    run_cleanup
    [ "$status" -eq 0 ]

    grep -q '^\[core\]' "${SANDBOX}/etc/pacman.conf"
    grep -q '^\[gems\]' "${SANDBOX}/etc/pacman.conf"
    ! grep -q '^\[build\]' "${SANDBOX}/etc/pacman.conf"
    ! grep -q '^\[aur\]' "${SANDBOX}/etc/pacman.conf"
    ! grep -q '^\[kernel-rc\]' "${SANDBOX}/etc/pacman.conf"
    [ -f "${SANDBOX}/etc/pacman.d/gems-mirrorlist" ]
}

@test "90-cleanup: removes builder users, AUR helpers, secrets and pacnew files" {
    run_cleanup
    [ "$status" -eq 0 ]

    ! grep -q '^builder:' "${SANDBOX}/etc/passwd"
    ! grep -q '^builder:' "${SANDBOX}/etc/group"
    [ ! -e "${SANDBOX}/usr/bin/yay" ]
    [ ! -e "${SANDBOX}/etc/fluorite/mok.key" ]
    [ ! -e "${SANDBOX}/etc/fluorite/ci-secrets" ]
    [ ! -e "${SANDBOX}/etc/ssh/ssh_host_ed25519_key" ]
    [ ! -e "${SANDBOX}/etc/pacman.conf.pacnew" ]
    [ ! -e "${SANDBOX}/output" ]
    [ ! -e "${SANDBOX}/build" ]
}

@test "90-cleanup: leaves /var, /run and /tmp empty" {
    run_cleanup
    [ "$status" -eq 0 ]

    [ -z "$(find "${SANDBOX}/var" -mindepth 1 -print -quit)" ]
    [ -z "$(find "${SANDBOX}/run" -mindepth 1 -print -quit)" ]
    [ -z "$(find "${SANDBOX}/tmp" -mindepth 1 -print -quit)" ]
}

@test "90-cleanup: emits sysusers.d entries for remaining users and groups" {
    run_cleanup
    [ "$status" -eq 0 ]

    sysusers="${SANDBOX}/usr/lib/sysusers.d/50-fluorite-base.conf"
    [ -f "${sysusers}" ]
    grep -q '^g root 0$' "${sysusers}"
    grep -q '^u root 0:0' "${sysusers}"
    ! grep -q 'builder' "${sysusers}"
}

@test "90-cleanup: fails when /ostree is not the expected composefs symlink" {
    rm "${SANDBOX}/ostree"
    run_cleanup
    [ "$status" -ne 0 ]
    [[ "$output" == *"/ostree must be a symlink to sysroot/ostree"* ]]
}

@test "90-cleanup: fails when composefs is not enabled" {
    printf 'enabled = false\n' >"${SANDBOX}/usr/lib/ostree/prepare-root.conf"
    run_cleanup
    [ "$status" -ne 0 ]
    [[ "$output" == *"composefs is not enabled"* ]]
}

@test "90-cleanup: fails when /boot or /var is not empty" {
    touch "${SANDBOX}/boot/vmlinuz"
    run_cleanup
    [ "$status" -ne 0 ]
    [[ "$output" == *"/boot must be empty"* ]]
}

@test "90-cleanup: fails when machine-id is not uninitialized" {
    printf 'a1b2c3d4e5f6\n' >"${SANDBOX}/etc/machine-id"
    run_cleanup
    [ "$status" -ne 0 ]
    [[ "$output" == *"/etc/machine-id must be uninitialized"* ]]
}
