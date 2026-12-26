#!/usr/bin/env bats
# Contract: the Fluorite identity is restated in files that cannot read each
# other, so nothing but this test keeps them in agreement. The Containerfile
# ARG is the authoritative local value; the Justfile default, Artifact Hub
# record and os-release branding must match it. Image tags are the four short
# variant names under ghcr.io/huntedraven7/<variant>:<stream>.
#
# Run with: bats tests/contract/identity_test.bats

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
CONTAINERFILE="${REPO_ROOT}/Containerfile"

image_name() {
    sed -n 's/^ARG IMAGE_NAME="\(.*\)"$/\1/p' "${CONTAINERFILE}"
}

assert_same_name() {
    local site=$1 actual=$2 expected
    expected="$(image_name)"
    if [[ "${actual}" != "${expected}" ]]; then
        printf 'FAIL: %s says %q; Containerfile ARG IMAGE_NAME says %q\n' \
            "${site}" "${actual}" "${expected}" >&2
        return 1
    fi
}

@test "identity: the Containerfile declares Fluorite as the single image name" {
    run image_name
    [ "$status" -eq 0 ]
    [ "${output}" = "fluorite" ]
    [ "$(printf '%s\n' "${output}" | wc -l)" -eq 1 ]
}

@test "identity: the Containerfile name comment matches ARG IMAGE_NAME" {
    actual="$(sed -n 's/^# Name: //p' "${CONTAINERFILE}")"
    assert_same_name "Containerfile '# Name:'" "${actual}"
}

@test "identity: the Justfile IMAGE_NAME default matches ARG IMAGE_NAME" {
    actual="$(sed -n 's/^export IMAGE_NAME := env("IMAGE_NAME", "\(.*\)")$/\1/p' "${REPO_ROOT}/Justfile")"
    assert_same_name "Justfile export IMAGE_NAME" "${actual}"
}

@test "identity: the Justfile declares the four short variant names" {
    grep -Fq 'export VARIANTS := "server server-nvidia workstation workstation-nvidia"' "${REPO_ROOT}/Justfile"
}

@test "identity: artifacthub-repo.yml repositoryID matches ARG IMAGE_NAME" {
    [ -f "${REPO_ROOT}/artifacthub-repo.yml" ] || skip "this fork does not publish to Artifact Hub"
    actual="$(sed -n 's/^repositoryID: \([^ ]*\).*$/\1/p' "${REPO_ROOT}/artifacthub-repo.yml")"
    assert_same_name "artifacthub-repo.yml repositoryID" "${actual}"
}

@test "identity: os-release branding uses Fluorite and Arch" {
    grep -q '^ID=fluorite$' "${REPO_ROOT}/build/80-finalize.sh"
    grep -q '^ID_LIKE=arch$' "${REPO_ROOT}/build/80-finalize.sh"
    grep -Fq 'NAME="Fluorite"' "${REPO_ROOT}/build/80-finalize.sh"
}

@test "identity: clean.yml derives its package names from the four variants" {
    for variant in server server-nvidia workstation workstation-nvidia; do
        grep -Fq "${variant}" "${REPO_ROOT}/.github/workflows/clean.yml"
    done
}

@test "identity: no finpilot or Bluefin OCI layer identity remains in active workflow lines" {
    # projectbluefin/actions is distribution-agnostic tooling and stays; only
    # Bluefin image layers and the old finpilot name are forbidden.
    run bash -c "grep -rnE 'finpilot|projectbluefin/(common|base|finpilot)|ublue-os/(brew|packages)' '${REPO_ROOT}/.github/workflows' | grep -vE ':[0-9]+:[[:space:]]*#'"
    [ "$status" -ne 0 ]
}
