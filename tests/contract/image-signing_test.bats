#!/usr/bin/env bats
# Contract: CI signs every pushed variant digest with cosign keyless OIDC, and
# promotion refuses unsigned images. Nothing on an installed system checks the
# signature, so update transports stay unverified and no device-side trust
# policy is shipped. Changing one side without the other is silent in both
# directions; these assertions keep them in step.
#
# Run with: bats tests/contract/image-signing_test.bats

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
WORKFLOWS="${REPO_ROOT}/.github/workflows"

grep_code() {
    grep -nE "$1" "${REPO_ROOT}"/build/*.sh "${REPO_ROOT}"/build/*.sh.example |
        grep -vE ':[0-9]+:[[:space:]]*#'
}

@test "image-signing: the builder signs each pushed digest with cosign keyless OIDC" {
    grep -Fq 'projectbluefin/actions/bootc-build/sign-and-publish@3987b5dd25e7e22b545cc275f3176ea74fc085ad # v1' "${WORKFLOWS}/build-variant.yml"
    grep -Fq 'signing-mode: keyless' "${WORKFLOWS}/build-variant.yml"
    grep -Fq 'image-signed' "${WORKFLOWS}/build-variant.yml"
    grep -Fq 'cosign verify' "${WORKFLOWS}/build-variant.yml"
    grep -Fq 'sign_image: true' "${WORKFLOWS}/build-image.yml"
    grep -Fq 'id-token: write' "${WORKFLOWS}/build-variant.yml"
}

@test "image-signing: every cosign verify pins the GitHub OIDC issuer and workflow identity" {
    for wf in build-variant.yml build-image.yml promote-main-to-stable.yml execute-release.yml; do
        grep -Fq 'cosign verify' "${WORKFLOWS}/${wf}"
        grep -Fq 'https://token.actions.githubusercontent.com' "${WORKFLOWS}/${wf}"
        grep -Fq 'certificate-identity-regexp' "${WORKFLOWS}/${wf}"
    done
}

@test "image-signing: promotion checks signatures for all four variants" {
    for wf in promote-main-to-stable.yml execute-release.yml; do
        grep -Fq 'server-nvidia' "${WORKFLOWS}/${wf}"
        grep -Fq 'workstation-nvidia' "${WORKFLOWS}/${wf}"
        grep -Fq 'variants=(server server-nvidia workstation workstation-nvidia)' "${WORKFLOWS}/${wf}"
    done
}

@test "image-signing: the update ref uses an unverified transport" {
    run grep -cE '^IMAGE_REF="ostree-unverified-image:docker://' "${REPO_ROOT}/build/00-image-info.sh"
    [ "$status" -eq 0 ]
    [ "$output" -eq 1 ]
}

@test "image-signing: no build phase claims a verified transport" {
    run grep_code 'ostree-image-signed:|ostree-remote-image:'
    [ "$status" -ne 0 ]
}

@test "image-signing: the template ships no trust policy of its own" {
    [ ! -e "${REPO_ROOT}/custom/files/etc/containers/policy.json" ]
    [ ! -d "${REPO_ROOT}/custom/files/etc/containers/registries.d" ]
}

@test "image-signing: no build phase merges a policy scope" {
    run grep_code '/etc/containers/(policy\.json|registries\.d)'
    [ "$status" -ne 0 ]
}

@test "image-signing: the README documents keyless Cosign verification" {
    run grep -qi 'cosign' "${REPO_ROOT}/README.md"
    [ "$status" -eq 0 ]
}
