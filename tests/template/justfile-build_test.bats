#!/usr/bin/env bats
# Unit tests for the root Justfile image recipes: `build` and `build-all`.
#
# The recipes run against a sandbox copy of the Justfile with podman, skopeo,
# git and date stubbed on PATH, so assertions check the exact `podman build`
# argument vector without running a container build. All four Arch variants
# are validated, along with variant rejection, cache forwarding and metadata.
#
# Run with: bats tests/template/justfile-build_test.bats

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
VARIANTS=(server server-nvidia workstation workstation-nvidia)

setup() {
    if ! command -v just &>/dev/null; then
        skip "just is not installed"
    fi
    unset GITHUB_REPOSITORY_OWNER

    TEST_ROOT="${BATS_TEST_TMPDIR:-${BATS_TMPDIR}}/justfile-build.${BATS_TEST_NUMBER:-0}.$$"
    STUB_BIN="${TEST_ROOT}/stub-bin"
    SANDBOX="${TEST_ROOT}/repo"
    PODMAN_LOG="${TEST_ROOT}/logs/podman.log"
    SKOPEO_LOG="${TEST_ROOT}/logs/skopeo.log"

    mkdir -p "${STUB_BIN}" "${TEST_ROOT}/logs" "${SANDBOX}"
    cp "${REPO_ROOT}/Justfile" "${SANDBOX}/Justfile"

    export PATH="${STUB_BIN}:${PATH}"
    export PODMAN_LOG SKOPEO_LOG
    export STUB_SKOPEO_TAGS='{"Tags":[]}'
    export STUB_SKOPEO_STATUS=0
    export STUB_GIT_STATUS=""

    cat >"${STUB_BIN}/podman" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${PODMAN_LOG}"
exit "${STUB_PODMAN_STATUS:-0}"
EOF
    cat >"${STUB_BIN}/skopeo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${SKOPEO_LOG}"
exit "${STUB_SKOPEO_STATUS:-0}"
EOF
    cat >"${STUB_BIN}/git" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    status) printf '%s' "${STUB_GIT_STATUS:-}" ;;
    rev-parse) printf '%s\n' "abc1234" ;;
esac
exit 0
EOF
    cat >"${STUB_BIN}/date" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "-u" ]]; then
    printf '%s\n' "2026-12-26T00:00:00Z"
else
    printf '%s\n' "${STUB_DATE_YMD:-20261226}"
fi
EOF
    chmod +x "${STUB_BIN}"/*
}

teardown() {
    rm -rf "${TEST_ROOT}"
}

run_just() {
    run bash -c "cd '${SANDBOX}' && just \"\$@\"" _ "$@"
}

podman_build_args() {
    grep -m1 '^build ' "${PODMAN_LOG}"
}

@test "build: passes VARIANT and exact Arch identity build args for every variant" {
    for variant in "${VARIANTS[@]}"; do
        : >"${PODMAN_LOG}"
        run_just build "${variant}" stable-testing
        [ "$status" -eq 0 ] || { echo "${variant}: ${output}" >&2; return 1; }

        local args
        args="$(podman_build_args)"
        [[ "${args}" == *"--build-arg VARIANT=${variant}"* ]]
        [[ "${args}" == *"--build-arg IMAGE_NAME=${variant}"* ]]
        [[ "${args}" == *"--build-arg IMAGE_VENDOR=huntedraven7"* ]]
        [[ "${args}" == *"--build-arg BASE_IMAGE_NAME=archlinux"* ]]
        [[ "${args}" == *"--build-arg VERSION=stable-testing.20261226"* ]]
        [[ "${args}" == *"--tag localhost/${variant}:stable-testing"* ]]
    done
}

@test "build: rejects an unknown variant before invoking podman" {
    run_just build silverblue stable-testing
    [ "$status" -ne 0 ]
    [[ "$output" == *"ERROR: unknown variant"* ]]
    [ ! -s "${PODMAN_LOG}" ]
}

@test "build: stamps SHA_HEAD_SHORT only for a clean worktree" {
    STUB_GIT_STATUS=" M Justfile" run_just build server stable-testing
    [ "$status" -eq 0 ]
    ! grep -q 'SHA_HEAD_SHORT' "${PODMAN_LOG}"

    : >"${PODMAN_LOG}"
    run_just build server stable-testing
    [ "$status" -eq 0 ]
    grep -q -- '--build-arg SHA_HEAD_SHORT=abc1234' "${PODMAN_LOG}"
}

@test "build: reads the registry cache from the repository owner" {
    GITHUB_REPOSITORY_OWNER="acme" run_just build server stable-testing
    [ "$status" -eq 0 ]
    grep -q -- '--cache-from ghcr.io/acme/server' "${PODMAN_LOG}"

    : >"${PODMAN_LOG}"
    REGISTRY_CACHE_WRITE=1 run_just build workstation stable-testing
    [ "$status" -eq 0 ]
    grep -q -- '--cache-to ghcr.io/huntedraven7/workstation' "${PODMAN_LOG}"
}

@test "build: skips the registry cache when skopeo list-tags fails" {
    STUB_SKOPEO_STATUS=1 run_just build server stable-testing
    [ "$status" -eq 0 ]
    ! grep -q -- '--cache-from' "${PODMAN_LOG}"
    ! grep -q -- '--cache-to' "${PODMAN_LOG}"
}

@test "build: forwards explicit metadata overrides" {
    IMAGE_DESC="Fluorite custom" IMAGE_LOGO_URL="https://example.com/logo.svg" \
        IMAGE_KEYWORDS="bootc,archlinux" IMAGE_REF="feature" \
        run_just build server stable-testing
    [ "$status" -eq 0 ]
    grep -q -- '--build-arg IMAGE_DESC=Fluorite custom' "${PODMAN_LOG}"
    grep -q -- '--build-arg IMAGE_LOGO_URL=https://example.com/logo.svg' "${PODMAN_LOG}"
    grep -q -- '--build-arg IMAGE_KEYWORDS=bootc,archlinux' "${PODMAN_LOG}"
    grep -q -- '--build-arg IMAGE_REF=feature' "${PODMAN_LOG}"
}

@test "build-all: builds all four variants in order" {
    run_just build-all stable-testing
    [ "$status" -eq 0 ]
    mapfile -t built < <(grep -oE -- '--build-arg VARIANT=[a-z-]+' "${PODMAN_LOG}")
    [ "${#built[@]}" -eq 4 ]
    [ "${built[0]}" = "--build-arg VARIANT=server" ]
    [ "${built[1]}" = "--build-arg VARIANT=server-nvidia" ]
    [ "${built[2]}" = "--build-arg VARIANT=workstation" ]
    [ "${built[3]}" = "--build-arg VARIANT=workstation-nvidia" ]
}
