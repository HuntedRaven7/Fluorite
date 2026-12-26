#!/usr/bin/env bats
# Contract: the weekly cleanup never deletes an image that a channel tag points
# at for any of the four variants, and it operates on those four GHCR packages
# rather than on the repository name.
#
# Run with: bats tests/contract/image-cleanup_test.bats

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
CLEAN_WORKFLOW="${REPO_ROOT}/.github/workflows/clean.yml"

excluded_tags() {
    sed -n 's/^[[:space:]]*protected=//p' "${CLEAN_WORKFLOW}" |
        tr ',' '\n' | tr -d "[:blank:]\"'"
}

@test "image cleanup: protects every channel tag" {
    for tag in stable stable-testing testing ci; do
        if ! excluded_tags | grep -Fx -- "${tag}" >/dev/null; then
            printf 'FAIL: clean.yml protected tags do not include :%s\n' "${tag}" >&2
            return 1
        fi
    done
}

@test "image cleanup: targets all four variant packages" {
    local line
    line="$(grep -F 'for variant in ' "${CLEAN_WORKFLOW}")"
    for variant in server server-nvidia workstation workstation-nvidia; do
        [[ "${line}" == *"${variant}"* ]]
    done
    grep -Fq 'packages/container/${variant}/versions' "${CLEAN_WORKFLOW}"
}

@test "image cleanup: keeps recent tagged and untagged versions and respects the 90-day cutoff" {
    grep -Fq '90 days ago' "${CLEAN_WORKFLOW}"
    grep -Fq 'keep_tagged < 7' "${CLEAN_WORKFLOW}"
    grep -Fq 'keep_untagged < 7' "${CLEAN_WORKFLOW}"
    grep -Fq 'X DELETE' "${CLEAN_WORKFLOW}"
}
