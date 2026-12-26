#!/usr/bin/env bats
# Unit tests for build/10-packages.sh (Arch + Gems pinned package phase).
#
# A throwaway copy is rewritten to point at a sandbox context, root and
# pacman.conf; pacman, systemctl and bootupctl are stubbed on PATH so no
# packages are installed on the host. The assertions verify exact
# `pkg=ver-rel` constraints, IgnorePkg, single-updater wiring and pin drift.
#
# Run with: bats tests/template/00-setup-and-packages_test.bats

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
PKGS_SRC="${REPO_ROOT}/build/10-packages.sh"

setup() {
    TEST_ROOT="${BATS_TEST_TMPDIR:-${BATS_TMPDIR}}/10-packages.${BATS_TEST_NUMBER:-0}.$$"
    SANDBOX="${TEST_ROOT}/root"
    CTX="${SANDBOX}/ctx"
    STUB_BIN="${TEST_ROOT}/bin"
    SCRIPT="${TEST_ROOT}/10-packages.sh"
    PACMAN_LOG="${TEST_ROOT}/pacman.log"
    SYSTEMCTL_LOG="${TEST_ROOT}/systemctl.log"

    mkdir -p "${STUB_BIN}" "${CTX}/build" "${SANDBOX}/etc" "${SANDBOX}/usr/lib/fluorite"
    cp "${REPO_ROOT}"/build/pins.env "${REPO_ROOT}"/build/pins-*.env "${CTX}/build/"
    cat >"${SANDBOX}/etc/pacman.conf" <<'EOF'
[options]
Include = /etc/pacman.d/mirrorlist

[core]
Include = /etc/pacman.d/mirrorlist

[gems]
SigLevel = Required DatabaseOptional
Server = https://quinn.tarxz.zip/gems/arch
EOF

    sed \
        -e "s#/ctx/build/#${CTX}/build/#g" \
        -e "s#/usr/lib/fluorite#${SANDBOX}/usr/lib/fluorite#g" \
        -e "s#/etc/pacman.conf#${SANDBOX}/etc/pacman.conf#g" \
        "${PKGS_SRC}" >"${SCRIPT}"

    cat >"${STUB_BIN}/pacman" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${PACMAN_LOG}"
ver_for() {
    local pkg="$1" ver
    ver="$(grep -hE "^${pkg}=" "${CTX}/build"/pins*.env | tail -n1 | cut -d= -f2)"
    printf '%s\n' "${ver:-1.0-1}"
}
case "${1}" in
    -Si)
        case " ${STUB_UNAVAILABLE:-} " in
            *" ${2} "*) exit 1 ;;
        esac
        exit 0
        ;;
    -Q)
        pkg="${2}"
        if [[ "${pkg}" == "${STUB_DRIFT_PKG:-}" ]]; then
            printf '%s 0.0-0\n' "${pkg}"
        else
            printf '%s %s\n' "${pkg}" "$(ver_for "${pkg}")"
        fi
        ;;
esac
exit 0
EOF
    cat >"${STUB_BIN}/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${SYSTEMCTL_LOG}"
exit 0
EOF
    cat >"${STUB_BIN}/bootupctl" <<'EOF'
#!/usr/bin/env bash
printf 'bootupctl 0.4.1\n'
EOF
    chmod +x "${STUB_BIN}"/*

    export PATH="${STUB_BIN}:${PATH}"
    export CTX PACMAN_LOG SYSTEMCTL_LOG
}

teardown() {
    rm -rf "${TEST_ROOT}"
}

run_packages() {
    run bash "${SCRIPT}"
}

@test "10-packages: sandbox rewrite left no host writes" {
    run grep -nE '(^|[^-[:alnum:]])/ctx/build/|(^|[^-[:alnum:]])/usr/lib/fluorite|(^|[^-[:alnum:]])/etc/pacman\.conf' "${SCRIPT}"
    [ "$status" -ne 0 ]
}

@test "10-packages: installs exact pinned versions with pacman constraints" {
    run_packages
    [ "$status" -eq 0 ]

    mapfile -t calls <"${PACMAN_LOG}"
    install_line="$(grep -m1 '^-S --needed --noconfirm ' "${PACMAN_LOG}")"
    [[ "${install_line}" == *" bootc=1.17.6-1"* ]]
    [[ "${install_line}" == *" bootupd=0.4.1-1"* ]]
    [[ "${install_line}" == *" uupd=1.5.10-1"* ]]
    [[ "${install_line}" == *" just=1.60.0-1"* ]]
    [[ "${install_line}" == *" base"* ]]
    [[ "${install_line}" == *" nftables"* ]]
}

@test "10-packages: resolves homebrew and brew-proxy pins from [gems]" {
    run_packages
    [ "$status" -eq 0 ]

    grep -q 'homebrew=7.0.22-1' "${SANDBOX}/usr/lib/fluorite/pins.env"
    grep -q 'brew-proxy=0.4.0-1' "${SANDBOX}/usr/lib/fluorite/pins.env"
    grep -q '^-S --needed --noconfirm homebrew=7.0.22-1$' "${PACMAN_LOG}"
    grep -q '^-S --needed --noconfirm brew-proxy=0.4.0-1$' "${PACMAN_LOG}"
}

@test "10-packages: tolerates homebrew and brew-proxy not yet published in [gems]" {
    STUB_UNAVAILABLE="homebrew brew-proxy" run_packages
    [ "$status" -eq 0 ]
    ! grep -q '^-S --needed --noconfirm homebrew' "${PACMAN_LOG}"
    ! grep -q '^-S --needed --noconfirm brew-proxy' "${PACMAN_LOG}"
}

@test "10-packages: writes sorted consolidated pins and IgnorePkg" {
    run_packages
    [ "$status" -eq 0 ]

    [ -s "${SANDBOX}/usr/lib/fluorite/pins.env" ]
    # Keys are sorted before `pkg=ver` is appended; `=` collides with prefix
    # keys in full-line sort order, so validate the key column only.
    cut -d= -f1 "${SANDBOX}/usr/lib/fluorite/pins.env" | sort -c
    grep -q '^bootc=1.17.6-1$' "${SANDBOX}/usr/lib/fluorite/pins.env"
    grep -q '^IgnorePkg = ' "${SANDBOX}/etc/pacman.conf"
    grep -q '\bbootc\b' "${SANDBOX}/etc/pacman.conf"
    grep -q '\buupd\b' "${SANDBOX}/etc/pacman.conf"
}

@test "10-packages: masks bootc's timer and enables uupd as the single updater" {
    run_packages
    [ "$status" -eq 0 ]

    mapfile -t calls <"${SYSTEMCTL_LOG}"
    [[ "${calls[*]}" == *"mask bootc-fetch-apply-updates.service bootc-fetch-apply-updates.timer"* ]]
    grep -Fxq 'enable uupd.timer' "${SYSTEMCTL_LOG}"
}

@test "10-packages: fails on pin drift reported by pacman -Q" {
    STUB_DRIFT_PKG="bootc" run_packages
    [ "$status" -ne 0 ]
    [[ "$output" == *"pin drift for bootc"* ]]
}
