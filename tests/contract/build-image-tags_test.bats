#!/usr/bin/env bats
# Contract: build-image.yml publishes one signed, exact digest set for all four
# Arch variants on :stable-testing, and never publishes from stable.
#
# The release path (promote-main-to-stable.yml, execute-release.yml) resolves
# the four digests from the `release-digests` artifact that build-image.yml's
# manifest job assembles. The manifest step is lifted out of the workflow and
# executed for real with stub skopeo/cosign binaries, so a change to the
# four-variant verification is tested as written.
#
# Run with: bats tests/contract/build-image-tags_test.bats

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
WORKFLOW="${REPO_ROOT}/.github/workflows/build-image.yml"
VARIANT_WORKFLOW="${REPO_ROOT}/.github/workflows/build-variant.yml"
PR_BUILD="${REPO_ROOT}/.github/workflows/pr-build.yml"
EXECUTE_RELEASE="${REPO_ROOT}/.github/workflows/execute-release.yml"
PROMOTE="${REPO_ROOT}/.github/workflows/promote-main-to-stable.yml"

VARIANTS=(server server-nvidia workstation workstation-nvidia)

extract_run_block() {
	awk -v marker="$1" '
		index($0, marker) { found = 1 }
		found && !grab && $0 ~ /run: \|/ { match($0, /^ */); indent = RLENGTH; grab = 1; next }
		grab {
			if ($0 ~ /^[[:space:]]*$/) { print ""; next }
			match($0, /^ */)
			if (RLENGTH <= indent) exit
			print substr($0, indent + 3)
		}
	' "$2"
}

setup() {
	VERIFY_SCRIPT="${BATS_TEST_TMPDIR}/verify.sh"
	extract_run_block "Verify signatures and exact digests for all four variants" "${WORKFLOW}" >"${VERIFY_SCRIPT}"
	[ -s "${VERIFY_SCRIPT}" ]
	grep -q 'EXPECTED' "${WORKFLOW}" || grep -q 'cosign verify' "${VERIFY_SCRIPT}"
}

hex_for() {
	case "$1" in
		server) printf 'a' ;;
		server-nvidia) printf 'b' ;;
		workstation) printf 'c' ;;
		workstation-nvidia) printf 'd' ;;
		*) return 1 ;;
	esac
}

make_stubs() {
	local bin="$1"
	mkdir -p "${bin}"
	cat >"${bin}/skopeo" <<'EOF'
#!/usr/bin/env bash
# Reports a hex digest determined by the variant in the image reference.
repeat64() {
	local ch="$1" out="" i
	for ((i = 0; i < 64; i++)); do out+="${ch}"; done
	printf '%s' "${out}"
}
ref="${@: -1}"
name="${ref##*/}"
name="${name%%:*}"
letter="0"
case "${name}" in
	server) letter="a" ;;
	server-nvidia) letter="b" ;;
	workstation) letter="c" ;;
	workstation-nvidia) letter="d" ;;
esac
if [[ "${STUB_BAD_VARIANT:-}" == "${name}" ]]; then
	printf 'sha256:%s\n' "$(repeat64 0)"
else
	printf 'sha256:%s\n' "$(repeat64 "${letter}")"
fi
EOF
	cat >"${bin}/cosign" <<'EOF'
#!/usr/bin/env bash
[[ "${1}" == "verify" ]] || exit 99
[[ "${STUB_UNSIGNED:-}" != "1" ]]
EOF
	chmod +x "${bin}/skopeo" "${bin}/cosign"
}

@test "build-image-tags: main builds all four variants on :stable-testing" {
	grep -Eq '^    branches:[[:space:]]*$' "${WORKFLOW}"
	grep -Eq '^      - main$' "${WORKFLOW}"
	! grep -Eq '^[[:space:]]+paths(-ignore)?:' "${WORKFLOW}"

	for variant in "${VARIANTS[@]}"; do
		grep -Fq "          - ${variant}" "${WORKFLOW}"
	done
	grep -Fq 'stream: stable-testing' "${WORKFLOW}"
	grep -Fq 'push_image: true' "${WORKFLOW}"
	grep -Fq 'sign_image: true' "${WORKFLOW}"
	grep -Fq 'run_e2e: true' "${WORKFLOW}"
	grep -Fq 'uses: ./.github/workflows/build-variant.yml' "${WORKFLOW}"
}

@test "build-image-tags: stable never builds and dispatch cannot bypass the candidate path" {
	run awk '/^on:/{on=1; next} on && /^[a-z]/{exit} on' "${WORKFLOW}"
	[ "$status" -eq 0 ]
	[[ "$output" != *"- stable"* ]]
	grep -Fq "if: github.event_name != 'workflow_dispatch' || github.ref_name == github.event.repository.default_branch" "${WORKFLOW}"
}

@test "build-image-tags: pr-build calls the same builder read-only" {
	grep -Fq 'uses: ./.github/workflows/build-variant.yml' "${PR_BUILD}"
	grep -Fq 'push_image: false' "${PR_BUILD}"
	grep -Fq 'sign_image: false' "${PR_BUILD}"
	grep -Fq 'stream: ci' "${PR_BUILD}"
	for variant in "${VARIANTS[@]}"; do
		grep -Fq "          - ${variant}" "${PR_BUILD}"
	done
}

@test "build-image-tags: the builder uses just build and gates on lint, pins and E2E" {
	grep -Fq 'just)" build "${VARIANT}" "${STREAM}"' "${VARIANT_WORKFLOW}"
	grep -Fq 'bootc container lint --fatal-warnings' "${VARIANT_WORKFLOW}"
	grep -Fq 'build/pins.env build/pins-*.env' "${VARIANT_WORKFLOW}"
	grep -Fq 'tests/qemu/run-e2e.sh' "${VARIANT_WORKFLOW}"
	grep -Fq '[[ -x tests/qemu/run-e2e.sh ]]' "${VARIANT_WORKFLOW}"
	for action in generate-tags push-image sign-and-publish chunka; do
		grep -Eq "projectbluefin/actions/bootc-build/${action}@[0-9a-f]{40} # v1" "${VARIANT_WORKFLOW}"
	done
	grep -Fq 'ENABLE_RECHUNKING' "${VARIANT_WORKFLOW}"
}

@test "build-image-tags: manifest step verifies all four signed digests against the registry" {
	local bin="${BATS_TEST_TMPDIR}/bin"
	make_stubs "${bin}"
	local out="${BATS_TEST_TMPDIR}/gh_output"
	local gh_output="${BATS_TEST_TMPDIR}/manifest_stdout"
	: >"${out}"

	local work="${BATS_TEST_TMPDIR}/work"
	mkdir -p "${work}/release-digests" "${work}/sbom-current"
	for variant in "${VARIANTS[@]}"; do
		fill=""
		for ((i = 0; i < 64; i++)); do fill+="$(hex_for "${variant}")"; done
		printf 'sha256:%s\n' "${fill}" >"${work}/release-digests/${variant}.digest"
		printf '%s\n' "${fill}" >"${work}/release-digests/${variant}.sha256"
		printf 'ghcr.io/huntedraven7/%s:stable-testing@sha256:%s\n' \
			"${variant}" "${fill}" >"${work}/release-digests/${variant}.ref"
	done

	(cd "${work}" && env PATH="${bin}:${PATH}" GITHUB_OUTPUT="${out}" \
		GITHUB_REPOSITORY="HuntedRaven7/Fluorite" \
		REGISTRY="ghcr.io/HuntedRaven7" \
		bash "${VERIFY_SCRIPT}") >"${gh_output}"
	for variant in "${VARIANTS[@]}"; do
		fill=""
		for ((i = 0; i < 64; i++)); do fill+="$(hex_for "${variant}")"; done
		grep -Fq "Verified ${variant}@sha256:${fill}" "${gh_output}" || return 1
	done
	[ "$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["variants"]))' "${work}/release-digests/digests.json")" -eq 4 ]
}

@test "build-image-tags: manifest step fails when a variant digest drifts or is unsigned" {
	local bin="${BATS_TEST_TMPDIR}/bin"
	make_stubs "${bin}"
	local out="${BATS_TEST_TMPDIR}/gh_output"
	local work="${BATS_TEST_TMPDIR}/work-drift"
	mkdir -p "${work}/release-digests" "${work}/sbom-current"
	for variant in "${VARIANTS[@]}"; do
		fill=""
		for ((i = 0; i < 64; i++)); do fill+="$(hex_for "${variant}")"; done
		printf 'sha256:%s\n' "${fill}" >"${work}/release-digests/${variant}.digest"
		printf '%s\n' "${fill}" >"${work}/release-digests/${variant}.sha256"
		printf 'ghcr.io/huntedraven7/%s:stable-testing@sha256:%s\n' \
			"${variant}" "${fill}" >"${work}/release-digests/${variant}.ref"
	done

	: >"${out}"
	run env PATH="${bin}:${PATH}" GITHUB_OUTPUT="${out}" \
		GITHUB_REPOSITORY="HuntedRaven7/Fluorite" \
		REGISTRY="ghcr.io/HuntedRaven7" \
		STUB_BAD_VARIANT="workstation" \
		bash -c "cd '${work}' && bash '${VERIFY_SCRIPT}'"
	[ "$status" -ne 0 ]

	: >"${out}"
	run env PATH="${bin}:${PATH}" GITHUB_OUTPUT="${out}" \
		GITHUB_REPOSITORY="HuntedRaven7/Fluorite" \
		REGISTRY="ghcr.io/HuntedRaven7" \
		STUB_UNSIGNED=1 \
		bash -c "cd '${work}' && bash '${VERIFY_SCRIPT}'"
	[ "$status" -ne 0 ]
}

@test "build-image-tags: promotion resolves :stable-testing and execute promotes to :stable without rebuilding" {
	grep -Fq 'docker://${registry}/${variant}:stable-testing' "${PROMOTE}"
	grep -Fq 'docker://${registry}/${variant}:stable-testing' "${EXECUTE_RELEASE}"
	grep -Fq 'docker://${registry}/${variant}:stable' "${EXECUTE_RELEASE}"
	grep -Fq 'skopeo copy' "${EXECUTE_RELEASE}"
	! grep -Fq 'just build' "${EXECUTE_RELEASE}"
	grep -Fq 'release-digests' "${EXECUTE_RELEASE}"
}
