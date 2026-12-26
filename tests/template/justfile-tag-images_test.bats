#!/usr/bin/env bats
# Unit tests for the `tag-images` recipe in the Arch Justfile.
#
# The recipe is exercised through the real `just` binary inside a sandbox copy
# of the Justfile; `podman` is a PATH stub recording argv and answering
# `inspect` with a known image Id. Tags stay localhost-qualified so CI can
# push them explicitly to ghcr.io/<owner>/<variant>:<stream>.
#
# Run with: bats tests/template/justfile-tag-images_test.bats

setup() {
	REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
	SANDBOX="$(mktemp -d)"
	STUB_BIN="${SANDBOX}/stub-bin"
	mkdir -p "${STUB_BIN}"

	cp "${REPO_ROOT}/Justfile" "${SANDBOX}/Justfile"

	PODMAN_LOG="${SANDBOX}/podman.log"
	: >"${PODMAN_LOG}"

	cat >"${STUB_BIN}/podman" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${PODMAN_LOG}"
if [[ "${1:-}" == "inspect" ]]; then
	printf '[{"Id":"sha256:deadbeef"}]\n'
fi
exit 0
STUB
	chmod +x "${STUB_BIN}/podman"

	export PODMAN_LOG
	export PATH="${STUB_BIN}:${PATH}"
}

teardown() {
	rm -rf "${SANDBOX}"
}

run_tag_images() {
	run just --justfile "${SANDBOX}/Justfile" --working-directory "${SANDBOX}" \
		tag-images "$@"
}

podman_calls() {
	cat "${PODMAN_LOG}"
}

@test "tag-images: rejects a missing variant, default tag or tag list" {
	run_tag_images "" stable "t1 t2"
	[ "$status" -eq 1 ]
	[[ "$output" == *"Usage: just tag-images <variant> <default_tag> <tags>"* ]]
	[ ! -s "${PODMAN_LOG}" ]

	run_tag_images server "" "t1 t2"
	[ "$status" -eq 1 ]
	[ ! -s "${PODMAN_LOG}" ]

	run_tag_images server stable ""
	[ "$status" -eq 1 ]
	[ ! -s "${PODMAN_LOG}" ]
}

@test "tag-images: resolves the image id from the localhost-qualified default tag" {
	run_tag_images server stable "stable-testing stable-testing.20261226"
	[ "$status" -eq 0 ]
	podman_calls | grep -Fxq 'inspect localhost/server:stable-testing'
	podman_calls | grep -Fxq 'untag localhost/server:stable-testing'
}

@test "tag-images: applies every tag with the localhost/ prefix" {
	run_tag_images workstation-nvidia stable "stable-testing stable-testing.20261226"
	[ "$status" -eq 0 ]
	podman_calls | grep -Fxq 'tag sha256:deadbeef localhost/workstation-nvidia:stable-testing'
	podman_calls | grep -Fxq 'tag sha256:deadbeef localhost/workstation-nvidia:stable-testing.20261226'
}

@test "tag-images: re-applies the default tag last so local lookups keep working" {
	run_tag_images server stable "stable-testing"
	[ "$status" -eq 0 ]
	[ "$(grep '^tag ' "${PODMAN_LOG}" | tail -n1)" = 'tag sha256:deadbeef localhost/server:stable' ]
}

@test "tag-images: collapses repeated whitespace in the tag list" {
	run_tag_images server stable "  stable-testing   stable-testing.20261226  "
	[ "$status" -eq 0 ]
	[ "$(grep -c '^tag ' "${PODMAN_LOG}")" -eq 3 ]
}

@test "tag-images: reports the variant and tags it applied" {
	run_tag_images server stable "stable-testing stable-testing.20261226"
	[ "$status" -eq 0 ]
	[[ "$output" == *"Tagged server with: stable-testing stable-testing.20261226"* ]]
}

@test "tag-images: honours a PODMAN override from the environment" {
	cat >"${STUB_BIN}/docker-shim" <<'STUB'
#!/usr/bin/env bash
printf 'shim %s\n' "$*" >>"${PODMAN_LOG}"
if [[ "${1:-}" == "inspect" ]]; then
	printf '[{"Id":"sha256:cafe"}]\n'
fi
exit 0
STUB
	chmod +x "${STUB_BIN}/docker-shim"

	PODMAN=docker-shim run_tag_images server stable "stable-testing"
	[ "$status" -eq 0 ]
	podman_calls | grep -Fxq 'shim inspect localhost/server:stable'
	podman_calls | grep -Fxq 'shim tag sha256:cafe localhost/server:stable-testing'
	run grep -c '^inspect ' "${PODMAN_LOG}"
	[ "$status" -ne 0 ]
}

@test "tag-images: fails when the image cannot be inspected" {
	cat >"${STUB_BIN}/podman" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${PODMAN_LOG}"
if [[ "${1:-}" == "inspect" ]]; then
	echo "Error: no such object" >&2
	exit 125
fi
exit 0
STUB
	chmod +x "${STUB_BIN}/podman"

	run_tag_images server stable "stable-testing"
	[ "$status" -ne 0 ]
	run grep -c '^tag ' "${PODMAN_LOG}"
	[ "$status" -ne 0 ]
}
