#!/usr/bin/env bats
# Contract: the build's repository gate keeps every bootc/Homebrew plumbing
# package on [gems] and refuses any upstream Common/Brew layer.
#
# build/00-setup.sh asks pacman which repository resolves bootc, bootupd and
# uupd (rather than pattern-matching .conf files). A copy of the script is
# rewritten into a sandbox with stubbed pacman/pacman-key/gpg so the gate is
# executed for real without touching the host or the network.
#
# Run with: bats tests/contract/repository-gate_test.bats

SCRIPT_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")" && pwd)"
SETUP_SRC="${SCRIPT_DIR}/../../build/00-setup.sh"

GEMS_KEY="652ACCB51DC2BF37158B7E350ECBDB17AEE9F8E7"

setup() {
    TEST_ROOT="${BATS_TEST_TMPDIR:-${BATS_TMPDIR}}/repo-gate.${BATS_TEST_NUMBER:-0}.$$"
    SANDBOX="${TEST_ROOT}/root"
    STUB_BIN="${TEST_ROOT}/bin"
    SCRIPT="${TEST_ROOT}/00-setup.sh"
    PACMAN_CONF="${SANDBOX}/etc/pacman.conf"

    mkdir -p "${STUB_BIN}" "${SANDBOX}/etc" "${SANDBOX}/var/cache/pacman/pkg" \
        "${SANDBOX}/var/log" "${SANDBOX}/usr/lib/sysimage/pacman"
    cat >"${PACMAN_CONF}" <<'EOF'
[options]
Include = /etc/pacman.d/mirrorlist

[core]
Include = /etc/pacman.d/mirrorlist

[extra]
Include = /etc/pacman.d/mirrorlist
EOF

    sed \
        -e "s#/etc/pacman.conf#${PACMAN_CONF}#g" \
        -e "s#/usr/lib/sysimage/pacman#${SANDBOX}/usr/lib/sysimage/pacman#g" \
        -e "s#/var/lib/pacman#${SANDBOX}/var/lib/pacman#g" \
        -e "s#/var/cache/pacman/pkg#${SANDBOX}/var/cache/pacman/pkg#g" \
        -e "s#/var/log/pacman.log#${SANDBOX}/var/log/pacman.log#g" \
        -e "s#/etc/pacman.d/gnupg#${SANDBOX}/etc/pacman.d/gnupg#g" \
        "${SETUP_SRC}" >"${SCRIPT}"

    cat >"${STUB_BIN}/pacman-key" <<'EOF'
#!/usr/bin/env bash
case " $* " in
    *" --list-keys "*) exit 0 ;;
esac
exit 0
EOF
    cat >"${STUB_BIN}/gpg" <<'EOF'
#!/usr/bin/env bash
printf 'fpr:::::::::%s:\n' "${GEMS_KEY}"
EOF
    cat >"${STUB_BIN}/pacman" <<'EOF'
#!/usr/bin/env bash
case "${1}" in
    -Sy) exit 0 ;;
    -Si)
        pkg="${2}"
        if [[ "${pkg}" == "${STUB_BAD_PKG:-}" ]]; then
            printf 'Repository : %s\n' "${STUB_BAD_REPO:-core}"
        else
            printf 'Repository : gems\n'
        fi
        ;;
    *) exit 0 ;;
esac
EOF
    chmod +x "${STUB_BIN}"/*
    export PATH="${STUB_BIN}:${PATH}" GEMS_KEY
}

teardown() {
    rm -rf "${TEST_ROOT}"
}

run_gate() {
    run env -i PATH="${PATH}" GEMS_KEY="${GEMS_KEY}" \
        STUB_BAD_PKG="${STUB_BAD_PKG:-}" STUB_BAD_REPO="${STUB_BAD_REPO:-}" \
        VARIANT="${VARIANT:-server}" bash "${SCRIPT}"
}

@test "repository gate: sandbox rewrite left no absolute host paths" {
    run grep -nE '(^|[^-[:alnum:]/])(/etc/pacman\.conf|/usr/lib/sysimage/pacman|/etc/pacman\.d/gnupg)' "${SCRIPT}"
    [ "$status" -ne 0 ]
}

@test "repository gate: configures [gems] and relocates the pacman DB under /usr/lib/sysimage" {
    run_gate
    [ "$status" -eq 0 ]

    grep -q '^\[gems\]' "${PACMAN_CONF}"
    grep -q 'SigLevel = Required DatabaseOptional' "${PACMAN_CONF}"
    grep -q "Server = https://quinn.tarxz.zip/gems/arch" "${PACMAN_CONF}"
    grep -q "DBPath = ${SANDBOX}/usr/lib/sysimage/pacman" "${PACMAN_CONF}"
    grep -q 'CacheDir = ' "${PACMAN_CONF}"
    grep -q 'LogFile = ' "${PACMAN_CONF}"
}

@test "repository gate: fails the build when a Gems package resolves from another repository" {
    for pkg in bootc bootupd uupd; do
        STUB_BAD_PKG="${pkg}" STUB_BAD_REPO="core" run_gate
        [ "$status" -ne 0 ]
        [[ "$output" == *"must resolve from [gems]"* ]]
    done
}

@test "repository gate: pins the Gems signing key fingerprint" {
    grep -Fq "652ACCB51DC2BF37158B7E350ECBDB17AEE9F8E7" "${SETUP_SRC}"
    grep -Fq 'pacman-key --lsign-key' "${SETUP_SRC}"
    grep -Fq 'https://quinn.tarxz.zip/gems/repo.gpg.asc' "${SETUP_SRC}"
}

@test "repository gate: rejects any variant other than the four Arch variants" {
    VARIANT="silverblue" run_gate
    [ "$status" -ne 0 ]
    [[ "$output" == *"VARIANT must be server"* ]]
}

@test "repository gate: no Common or Brew OCI layer or Fedora tooling in active build files" {
    # Legacy Fedora examples in build/ are inactive; only the Containerfile and
    # the phase scripts it executes (plus pins) shape the shipped image.
    local root="${SCRIPT_DIR}/../.."
    local active=("${root}/Containerfile" "${root}"/build/{00-setup,10-packages,20-kernel,30-runtime,40-nvidia,50-workstation,60-server,70-initramfs,80-finalize,90-cleanup}.sh "${root}"/build/pins*.env)
    run awk '
        { line=$0; sub(/#.*$/, "", line)
          if (line ~ /ghcr\.io\/projectbluefin|ghcr\.io\/ublue-os\/brew|Lumaeris\/homebrew-arch|dnf5|rpm-ostree/) {
            print FILENAME ":" FNR ":" line; bad=1
          }
        }
        END { exit bad }
    ' "${active[@]}"
    # awk exits 0 when no forbidden lines are present.
    [ "$status" -eq 0 ]
}
