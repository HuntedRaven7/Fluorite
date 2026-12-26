#!/usr/bin/env bats
# Contract: the weekly cleanup never deletes an image that a channel tag points
# at for any of the four variants, and it delegates to the distribution-
# agnostic projectbluefin/actions ghcr-cleanup action.
#
# Run with: bats tests/contract/image-cleanup_test.bats

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
CLEAN_WORKFLOW="${REPO_ROOT}/.github/workflows/clean.yml"

excluded_tags() {
    sed -n 's/^[[:space:]]*exclude-tags:[[:space:]]*//p' "${CLEAN_WORKFLOW}" |
        tr ',' '\n' | tr -d "[:blank:]\"'"
}

@test "image cleanup: protects every channel tag" {
    for tag in stable stable-testing testing ci; do
        if ! excluded_tags | grep -Fx -- "${tag}" >/dev/null; then
            printf 'FAIL: clean.yml exclude-tags does not protect :%s\n' "${tag}" >&2
            return 1
        fi
    done
}

@test "image cleanup: delegates to the pinned ghcr-cleanup action for all four variants" {
    grep -Eq 'projectbluefin/actions/bootc-build/ghcr-cleanup@[0-9a-f]{40} # v1' "${CLEAN_WORKFLOW}"
    local line
    line="$(grep -F 'packages:' "${CLEAN_WORKFLOW}")"
    for variant in server server-nvidia workstation workstation-nvidia; do
        [[ "${line}" == *"${variant}"* ]]
    done
    grep -Fq 'older-than: 90 days' "${CLEAN_WORKFLOW}"
    grep -Fq 'keep-n-tagged: 7' "${CLEAN_WORKFLOW}"
    grep -Fq 'keep-n-untagged: 7' "${CLEAN_WORKFLOW}"
}

@test "image cleanup: all projectbluefin/actions references share one pinned digest" {
    run bash -c "grep -rhoE 'projectbluefin/actions[^[:space:]]*@[0-9a-f]{40}' '${REPO_ROOT}/.github/workflows' | sed -E 's/.*@//' | sort -u"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "${output}" | grep -Ec '^[0-9a-f]{40}$')" -eq 1 ]
}
