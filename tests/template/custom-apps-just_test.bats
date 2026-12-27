#!/usr/bin/env bats
# Tests for the Arch server ujust recipes in custom/ujust/server.just:
#   configure-docker, configure-firewall, configure-nvidia-container-toolkit.
#
# The recipes run through the real `just` binary against a sandbox copy with
# absolute paths rewritten and external commands stubbed on PATH, so nothing
# outside the sandbox is touched. Also checks the ujust import root and the
# runtime Brewfile install contract in build/30-runtime.sh.
#
# Run with: bats tests/template/custom-apps-just_test.bats

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
APPS_JUST="${REPO_ROOT}/custom/ujust/server.just"
RUNTIME="${REPO_ROOT}/build/30-runtime.sh"
WORKDIR=""
MOCKDIR=""
CALL_LOG=""

setup() {
    if ! command -v just &>/dev/null; then
        skip "just is not installed"
    fi
    WORKDIR="$(mktemp -d)"
    MOCKDIR="${WORKDIR}/bin"
    CALL_LOG="${WORKDIR}/calls.log"
    mkdir -p "${MOCKDIR}" "${WORKDIR}/usr/share/fluorite/nftables" \
        "${WORKDIR}/etc" "${WORKDIR}/etc/docker" \
        "${WORKDIR}/usr/share/fluorite/homebrew" \
        "${WORKDIR}/usr/share/ublue-os/homebrew"
    : >"${CALL_LOG}"

    for profile in ssh-only docker closed; do
        printf 'table inet filter {}\n' >"${WORKDIR}/usr/share/fluorite/nftables/${profile}.conf"
    done

    sed \
        -e "s#/usr/share/fluorite/nftables#${WORKDIR}/usr/share/fluorite/nftables#g" \
        -e "s#/etc/nftables.conf#${WORKDIR}/etc/nftables.conf#g" \
        -e "s#/etc/docker#${WORKDIR}/etc/docker#g" \
        -e "s#/etc/cdi#${WORKDIR}/etc/cdi#g" \
        "${APPS_JUST}" >"${WORKDIR}/server.just"
    printf "import 'server.just'\n" >"${WORKDIR}/justfile"

    cat >"${MOCKDIR}/sudo" <<'EOF'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"${CALL_LOG}"
exec "$@"
EOF
    cat >"${MOCKDIR}/nft" <<'EOF'
#!/usr/bin/env bash
printf 'nft %s\n' "$*" >>"${CALL_LOG}"
exit "${MOCK_NFT_STATUS:-0}"
EOF
    cat >"${MOCKDIR}/systemctl" <<'EOF'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >>"${CALL_LOG}"
exit 0
EOF
    cat >"${MOCKDIR}/install" <<'EOF'
#!/usr/bin/env bash
printf 'install %s\n' "$*" >>"${CALL_LOG}"
if [[ "${1:-}" == "-d" ]]; then
    mkdir -p "${@: -1}"
else
    cp "${@: -2:1}" "${@: -1}"
fi
EOF
    cat >"${MOCKDIR}/cmp" <<'EOF'
#!/usr/bin/env bash
printf 'cmp %s\n' "$*" >>"${CALL_LOG}"
exit "${MOCK_CMP_STATUS:-1}"
EOF
    cat >"${MOCKDIR}/id" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-un" ]]; then printf 'tester\n'; else printf 'tester wheel\n'; fi
EOF
    cat >"${MOCKDIR}/getent" <<'EOF'
#!/usr/bin/env bash
exit "${MOCK_GETENT_STATUS:-0}"
EOF
    cat >"${MOCKDIR}/docker" <<'EOF'
#!/usr/bin/env bash
exit "${MOCK_DOCKER_STATUS:-0}"
EOF
    cat >"${MOCKDIR}/nvidia-ctk" <<'EOF'
#!/usr/bin/env bash
printf 'nvidia-ctk %s\n' "$*" >>"${CALL_LOG}"
EOF
    cat >"${MOCKDIR}/groupadd" <<'EOF'
#!/usr/bin/env bash
printf 'groupadd %s\n' "$*" >>"${CALL_LOG}"
EOF
    cat >"${MOCKDIR}/usermod" <<'EOF'
#!/usr/bin/env bash
printf 'usermod %s\n' "$*" >>"${CALL_LOG}"
EOF
    cat >"${MOCKDIR}/jq" <<'EOF'
#!/usr/bin/env bash
exit "${MOCK_JQ_STATUS:-0}"
EOF
    chmod +x "${MOCKDIR}"/*
    export PATH="${MOCKDIR}:${PATH}" CALL_LOG
}

teardown() {
    rm -rf "${WORKDIR}"
}

# Usage: _run_recipe RECIPE [VAR=val ...] [RECIPE_ARGS ...]
_run_recipe() {
    local recipe="$1" item
    shift
    local envs=() args=()
    for item in "$@"; do
        if [[ "${item}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
            envs+=("${item}")
        else
            args+=("${item}")
        fi
    done
    local cmd=(just --justfile "${WORKDIR}/justfile" --working-directory "${WORKDIR}" "${recipe}" "${args[@]}")
    if (( ${#envs[@]} > 0 )); then
        run env "${envs[@]}" "${cmd[@]}"
    else
        run "${cmd[@]}"
    fi
}

@test "configure-firewall: applies a valid profile and enables nftables.service" {
    _run_recipe configure-firewall ssh-only
    [ "$status" -eq 0 ]
    grep -Fq "nft -c -f ${WORKDIR}/usr/share/fluorite/nftables/ssh-only.conf" "${CALL_LOG}"
    grep -Fq "install -m 0644 ${WORKDIR}/usr/share/fluorite/nftables/ssh-only.conf ${WORKDIR}/etc/nftables.conf" "${CALL_LOG}"
    grep -Fq 'systemctl enable --now nftables.service' "${CALL_LOG}"
    grep -Fq "nft -f ${WORKDIR}/etc/nftables.conf" "${CALL_LOG}"
}

@test "configure-firewall: rejects an unknown profile" {
    _run_recipe configure-firewall bogus
    [ "$status" -ne 0 ]
    [[ "$output" == *"unknown firewall profile 'bogus'"* ]]
    [ ! -s "${CALL_LOG}" ]
}

@test "configure-firewall: fails when nft syntax check fails" {
    _run_recipe configure-firewall docker MOCK_NFT_STATUS=1
    [ "$status" -ne 0 ]
    ! grep -Fq 'systemctl enable' "${CALL_LOG}"
}

@test "configure-docker: fails when docker is not installed" {
    # The CI runner has a real /usr/bin/docker; force the recipe's guard to
    # take the missing-docker branch in the sandbox copy.
    sed -i 's/command -v docker/false/' "${WORKDIR}/server.just"
    _run_recipe configure-docker
    [ "$status" -ne 0 ]
    [[ "$output" == *"docker is not installed"* ]]
}

@test "configure-docker: configures daemon.json and enables docker units" {
    _run_recipe configure-docker MOCK_JQ_STATUS=1
    [ "$status" -eq 0 ]
    grep -Fq "install -d -m 0755 ${WORKDIR}/etc/docker" "${CALL_LOG}"
    grep -Fq "install -m 0644" "${CALL_LOG}"
    grep -Fq 'systemctl enable --now docker.socket docker.service' "${CALL_LOG}"
}

@test "configure-nvidia-container-toolkit: is gated on nvidia-ctk" {
    rm -f "${MOCKDIR}/nvidia-ctk"
    _run_recipe configure-nvidia-container-toolkit
    [ "$status" -ne 0 ]
    [[ "$output" == *"nvidia-ctk not found"* ]]

    cat >"${MOCKDIR}/nvidia-ctk" <<'EOF'
#!/usr/bin/env bash
printf 'nvidia-ctk %s\n' "$*" >>"${CALL_LOG}"
EOF
    chmod +x "${MOCKDIR}/nvidia-ctk"
    _run_recipe configure-nvidia-container-toolkit
    [ "$status" -eq 0 ]
    grep -Fq "nvidia-ctk cdi generate --output=${WORKDIR}/etc/cdi/nvidia.yaml" "${CALL_LOG}"
    grep -Fq 'nvidia-ctk runtime configure --runtime=docker' "${CALL_LOG}"
}

@test "server.just: every recipe declares a just group" {
    grep -q '^\[group(.Server.)\]$' "${APPS_JUST}"
    run grep -c '^\[group(' "${APPS_JUST}"
    [ "$status" -eq 0 ]
    [ "$output" -eq 3 ]
}

@test "ujust integration: imports the Arch recipe files and installs runtime Brewfiles" {
    grep -Fq "import '/usr/share/fluorite/custom/ujust/server.just'" "${REPO_ROOT}/custom/ujust/justfile"
    grep -Fq "import '/usr/share/fluorite/custom/ujust/system.just'" "${REPO_ROOT}/custom/ujust/justfile"
    grep -Fq 'custom/brew/*.Brewfile' "${RUNTIME}"
    grep -Fq '/usr/share/fluorite/homebrew/' "${RUNTIME}"
    grep -Fq '/usr/share/ublue-os/homebrew/' "${RUNTIME}"
}
