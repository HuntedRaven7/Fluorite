#!/usr/bin/env bats
# Tests for the shared Arch system ujust recipe (`custom/ujust/system.just`),
# the `ujust` wrapper, and the `custom/ujust/install.sh` installer.
#
# Recipes and installer run against sandbox copies and stubbed PATH commands,
# so no host paths are modified.
#
# Run with: bats tests/template/custom-system-just_test.bats

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
SYSTEM_JUST="${REPO_ROOT}/custom/ujust/system.just"
UJUST_WRAPPER="${REPO_ROOT}/custom/ujust/ujust"
INSTALL_SH="${REPO_ROOT}/custom/ujust/install.sh"
WORKDIR=""

setup() {
    if ! command -v just &>/dev/null; then
        skip "just is not installed"
    fi
    WORKDIR="$(mktemp -d)"
    mkdir -p "${WORKDIR}/bin" "${WORKDIR}/src"
    cp "${SYSTEM_JUST}" "${WORKDIR}/system.just"
    printf "import 'system.just'\n" >"${WORKDIR}/justfile"
    CALL_LOG="${WORKDIR}/calls.log"
    : >"${CALL_LOG}"

    cat >"${WORKDIR}/bin/sudo" <<'EOF'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"${CALL_LOG}"
exec "$@"
EOF
    cat >"${WORKDIR}/bin/uupd" <<'EOF'
#!/usr/bin/env bash
printf 'uupd %s\n' "$*" >>"${CALL_LOG}"
EOF
    cat >"${WORKDIR}/bin/install" <<'EOF'
#!/usr/bin/env bash
printf 'install %s\n' "$*" >>"${CALL_LOG}"
if [[ "${1:-}" == "-d" ]]; then
    shift
    while (( $# > 0 )); do
        if [[ "$1" == "-m" ]]; then
            shift 2
        else
            mkdir -p "$1"
            shift
        fi
    done
else
    cp "${@: -2:1}" "${@: -1}"
fi
EOF
    # Named just-bin so real `just` stays on PATH for recipe tests; install.sh's
    # /usr/bin/just check is redirected to this stub in a sandbox copy.
    cat >"${WORKDIR}/bin/just-bin" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "${WORKDIR}/bin"/*
    export PATH="${WORKDIR}/bin:${PATH}" CALL_LOG
}

teardown() {
    rm -rf "${WORKDIR}"
}

@test "system.just: update invokes uupd" {
    run just --justfile "${WORKDIR}/justfile" --working-directory "${WORKDIR}" update
    [ "$status" -eq 0 ]
    run grep -Ec '^(sudo )?uupd$' "${CALL_LOG}"
    [ "$output" -ge 1 ]
}

@test "system.just: declares a just group" {
    grep -q '^\[group(.System.)\]$' "${SYSTEM_JUST}"
}

@test "ujust wrapper: points just at the Fluorite system justfile" {
    grep -Fq 'export JUST_JUSTFILE=/usr/share/fluorite/justfile' "${UJUST_WRAPPER}"
    grep -Fq 'exec /usr/bin/just "$@"' "${UJUST_WRAPPER}"
    bash -n "${UJUST_WRAPPER}"
}

@test "install.sh: installs ujust, justfile and .just recipes into a sandbox prefix" {
    cp "${REPO_ROOT}/custom/ujust/"*.just "${WORKDIR}/src/"
    cp "${UJUST_WRAPPER}" "${WORKDIR}/src/ujust"
    cp "${REPO_ROOT}/custom/ujust/justfile" "${WORKDIR}/src/justfile"
    sed "s#/usr/bin/just#${WORKDIR}/bin/just-bin#" "${INSTALL_SH}" >"${WORKDIR}/install.sh"

    run env PREFIX="${WORKDIR}/prefix" bash "${WORKDIR}/install.sh" "${WORKDIR}/src"
    [ "$status" -eq 0 ]
    grep -Fq "install -m 0755 ${WORKDIR}/src/ujust ${WORKDIR}/prefix/bin/ujust" "${CALL_LOG}"
    grep -Fq "${WORKDIR}/prefix/share/fluorite/justfile" "${CALL_LOG}"
    # Recipes are installed into the custom/ujust/ directory, not by full
    # destination filename.
    grep -Fq "install -m 0644 ${WORKDIR}/src/server.just ${WORKDIR}/prefix/share/fluorite/custom/ujust/" "${CALL_LOG}"
    grep -Fq "install -m 0644 ${WORKDIR}/src/system.just ${WORKDIR}/prefix/share/fluorite/custom/ujust/" "${CALL_LOG}"
    grep -Fq "${WORKDIR}/src/ujust" "${CALL_LOG}"
}

@test "install.sh: fails when no .just recipe files are present" {
    cp "${UJUST_WRAPPER}" "${WORKDIR}/src/ujust"
    cp "${REPO_ROOT}/custom/ujust/justfile" "${WORKDIR}/src/justfile"
    sed "s#/usr/bin/just#${WORKDIR}/bin/just-bin#" "${INSTALL_SH}" >"${WORKDIR}/install.sh"
    run env PREFIX="${WORKDIR}/prefix" bash "${WORKDIR}/install.sh" "${WORKDIR}/src"
    [ "$status" -ne 0 ]
    [[ "$output" == *"no .just recipe files found"* ]]
}
