#!/usr/bin/env bats
# Unit tests for the `sbom` recipe in the Arch Justfile, and for the wiring
# that makes main's build call that same recipe.
#
# The recipe runs through the real `just` binary inside a sandbox that contains
# only a copy of the Justfile. `podman` and `syft` are PATH stubs recording
# argv. Arch uses pacman, so the cataloger is selected by syft's auto-detection
# over the mounted rootfs — never the RPM cataloger from the Fedora template.
#
# Run with: bats tests/template/justfile-sbom_test.bats

setup() {
	REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
	SANDBOX="$(mktemp -d)"
	STUB_BIN="${SANDBOX}/stub-bin"
	mkdir -p "${STUB_BIN}"

	cp "${REPO_ROOT}/Justfile" "${SANDBOX}/Justfile"

	CALL_LOG="${SANDBOX}/calls.log"
	: >"${CALL_LOG}"

	cat >"${STUB_BIN}/podman" <<'STUB'
#!/usr/bin/env bash
printf 'podman %s\n' "$*" >>"${CALL_LOG}"
if [[ "${1:-}" == "image" && "${2:-}" == "mount" ]]; then
	printf '/var/lib/containers/storage/overlay/abc/merged\n'
fi
exit 0
STUB
	chmod +x "${STUB_BIN}/podman"

	cat >"${STUB_BIN}/syft" <<'STUB'
#!/usr/bin/env bash
printf 'syft %s\n' "$*" >>"${CALL_LOG}"
[[ -n "${SYFT_STUB_FAIL:-}" ]] && exit 3
prev=""
for arg in "$@"; do
	if [[ "${prev}" == "-o" ]]; then
		printf '{"packages":[]}\n' >"${arg#spdx-json=}"
	fi
	prev="${arg}"
done
exit 0
STUB
	chmod +x "${STUB_BIN}/syft"

	export CALL_LOG
	export PATH="${STUB_BIN}:${PATH}"
	unset SYFT SYFT_STUB_FAIL
}

teardown() {
	rm -rf "${SANDBOX}"
}

run_sbom() {
	run just --justfile "${SANDBOX}/Justfile" --working-directory "${SANDBOX}" \
		sbom "$@"
}

@test "sbom: mounts the localhost variant image, scans the mount as a directory, unmounts" {
	run_sbom server stable-testing out
	[ "$status" -eq 0 ]
	grep -Fxq 'podman image mount localhost/server:stable-testing' "${CALL_LOG}"
	grep -Fxq 'syft dir:/var/lib/containers/storage/overlay/abc/merged --source-name server --source-version stable-testing --parallelism 1 -o spdx-json=out/server.sbom.json' "${CALL_LOG}"
	grep -Fxq 'podman image unmount localhost/server:stable-testing' "${CALL_LOG}"
	[ -s "${SANDBOX}/out/server.sbom.json" ]
}

@test "sbom: scans in order mount, syft, unmount" {
	run_sbom workstation stable out
	[ "$status" -eq 0 ]
	[ "$(sed -n 1p "${CALL_LOG}")" = 'podman image mount localhost/workstation:stable' ]
	[[ "$(sed -n 2p "${CALL_LOG}")" == syft\ dir:* ]]
	[ "$(sed -n 3p "${CALL_LOG}")" = 'podman image unmount localhost/workstation:stable' ]
}

@test "sbom: unmounts and fails when the scan fails" {
	SYFT_STUB_FAIL=1 run_sbom server stable out
	[ "$status" -ne 0 ]
	grep -Fxq 'podman image unmount localhost/server:stable' "${CALL_LOG}"
}

@test "sbom: does not use syft's podman: source (it needs a Podman socket)" {
	run_sbom server stable out
	[ "$status" -eq 0 ]
	run grep -F 'podman:' "${CALL_LOG}"
	[ "$status" -ne 0 ]
}

@test "sbom: does not force the Fedora rpm-db-cataloger" {
	run_sbom server stable out
	[ "$status" -eq 0 ]
	run grep -F 'rpm-db-cataloger' "${CALL_LOG}"
	[ "$status" -ne 0 ]
}

@test "sbom: runs the binary named by SYFT" {
	cp "${STUB_BIN}/syft" "${SANDBOX}/my-syft"
	sed -i 's/^printf .syft /printf '"'"'my-syft /' "${SANDBOX}/my-syft"
	SYFT="${SANDBOX}/my-syft" run_sbom server stable out
	[ "$status" -eq 0 ]
	grep -q '^my-syft dir:' "${CALL_LOG}"
	run grep -q '^syft ' "${CALL_LOG}"
	[ "$status" -ne 0 ]
}

@test "sbom: defaults to DEFAULT_VARIANT, DEFAULT_TAG and sbom-current" {
	run_sbom
	[ "$status" -eq 0 ]
	grep -Fxq 'podman image mount localhost/server:stable' "${CALL_LOG}"
	[ -s "${SANDBOX}/sbom-current/server.sbom.json" ]
}

@test "wiring: build-variant.yml scans through the sbom recipe and never calls syft directly" {
	grep -Eq 'just\)" sbom' "${REPO_ROOT}/.github/workflows/build-variant.yml"
	run grep -En '"dir:|override-default-catalogers' "${REPO_ROOT}/.github/workflows/"
	[ "$status" -ne 0 ]
}
