#!/usr/bin/env bats
# Regression test: the stable release SBOM and digest files must be bound to
# the exact promoted digest of EVERY variant, not selected as "the newest
# successful build".
#
# release-from-build.yml iterates the successful runs of build-image.yml
# newest-first, downloads `sbom-<variant>` for all four variants, and keeps the
# first run whose per-variant `image-digest` matches the promoted digest set.
# A later build B must never have its inventory attached to promoted image A,
# and the run must fail before publication if no run's SBOMs carry A's digests.
#
# The selection `run:` block is lifted out of the workflow and run for real
# with stub `gh` and `skopeo` binaries on PATH. Nothing touches the network.
#
# Run with: bats tests/contract/sbom-digest-binding_test.bats

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
WORKFLOW="${REPO_ROOT}/.github/workflows/release-from-build.yml"
SCRIPT="${BATS_TEST_TMPDIR}/selection.sh"
VARIANTS=(server server-nvidia workstation workstation-nvidia)

extract_run_block() {
	local workflow="${2:-${WORKFLOW}}"
	awk -v step="$1" '
		!grab && index($0, "- name: " step) { looking = 1 }
		looking && !grab && /run: *\|/ { grab = 1; match($0, /^[ ]*/); base = RLENGTH; next }
		grab {
			if ($0 ~ /^[ ]*$/) { print ""; next }
			match($0, /^[ ]*/); cur = RLENGTH
			if (cur <= base) { exit }
			if (dedent == 0) { dedent = cur }
			print substr($0, dedent + 1)
		}
	' "${workflow}"
}

# Stub `gh` that honours --limit/-L and returns three successful runs (300 and
# 200 carrying B's digests, 100 carrying A's four distinct digests). On
# download it writes <dir>/image-digest and <dir>/<variant>.sbom.json, or fails
# when STUB_BEHAVIOR=a-missing.
make_gh_stub() {
	local dir="$1"
	mkdir -p "${dir}"
	cat >"${dir}/gh" <<'EOF'
#!/bin/bash
if [[ "${1}" == "run" && "${2}" == "list" ]]; then
  limit=100
  prev=""
  for arg in "$@"; do
    case "${arg}" in
      --limit=*) limit="${arg#--limit=}" ;;
      -L[0-9]*) limit="${arg#-L}" ;;
    esac
    if [[ "${prev}" == "--limit" || "${prev}" == "-L" ]]; then limit="${arg}"; fi
    prev="${arg}"
  done
  if ! [[ "${limit}" =~ ^[0-9]+$ ]]; then
    echo "stub gh: unreadable limit '${limit}'" >&2
    exit 2
  fi
  runs=(300 200 100)
  printf '['
  for ((i = 0; i < ${#runs[@]} && i < limit; i++)); do
    ((i > 0)) && printf ','
    printf '{"databaseId":%s,"headSha":"%040d"}' "${runs[i]}" "${runs[i]}"
  done
  printf ']'
  printf 'list limit=%s ids=%s\n' "${limit}" "${runs[*]}" >>"${STUB_LOG:-/dev/null}"
  exit 0
fi
if [[ "${1}" == "run" && "${2}" == "download" ]]; then
  run_id="" dir="" artifact="" prev=""
  for arg in "$@"; do
    case "${prev}" in
      --name) artifact="${arg}" ;;
      --dir) dir="${arg}" ;;
    esac
    case "${arg}" in
      --name=*) artifact="${arg#--name=}" ;;
      --dir=*) dir="${arg#--dir=}" ;;
    esac
    prev="${arg}"
  done
  for arg in "${@:3}"; do
    [[ "${arg}" == -* ]] && continue
    run_id="${arg}"
    break
  done
  printf 'download run_id=%s artifact=%s dir=%s behavior=%s\n' \
    "${run_id}" "${artifact}" "${dir}" "${STUB_BEHAVIOR:-}" >>"${STUB_LOG:-/dev/null}"
  [[ -n "${dir}" && "${artifact}" == sbom-* ]] || { echo "unexpected artifact: ${artifact}" >&2; exit 2; }
  variant="${artifact#sbom-}"
  if [[ "${STUB_BEHAVIOR:-}" == "a-missing" ]]; then
    echo "artifact \"${artifact}\" for run ${run_id} not found" >&2
    exit 2
  fi
  letter="a"
  case "${variant}" in
    server) letter="a" ;;
    server-nvidia) letter="b" ;;
    workstation) letter="c" ;;
    workstation-nvidia) letter="d" ;;
    *) exit 2 ;;
  esac
  if [[ "${run_id}" == "100" ]]; then
    digest="sha256:$(printf "${letter}%.0s" {1..64})"
  else
    digest="sha256:$(printf 'e%.0s' {1..64})"
  fi
  printf 'wrote %s for %s in %s\n' "${digest}" "${variant}" "${dir}" >>"${STUB_LOG:-/dev/null}"
  mkdir -p "${dir}"
  printf '%s\n' "${digest}" > "${dir}/image-digest"
  printf '{"spdxVersion":"SPDX-2.3","packages":[]}\n' > "${dir}/${variant}.sbom.json"
  exit 0
fi
echo "unexpected gh call: $*" >&2
exit 2
EOF
	chmod +x "${dir}/gh"
}

make_skopeo_stub() {
	local dir="$1"
	mkdir -p "${dir}"
	cat >"${dir}/skopeo" <<'EOF'
#!/bin/bash
printf '%s\n' "${STUB_PROMOTED_DIGEST}"
EOF
	chmod +x "${dir}/skopeo"
}

A_SERVER="sha256:$(printf 'a%.0s' {1..64})"
A_SERVER_NVIDIA="sha256:$(printf 'b%.0s' {1..64})"
A_WORKSTATION="sha256:$(printf 'c%.0s' {1..64})"
A_WORKSTATION_NVIDIA="sha256:$(printf 'd%.0s' {1..64})"
B_DIGEST="sha256:$(printf 'e%.0s' {1..64})"

DIGESTS_JSON="$(jq -n \
	--arg a "${A_SERVER}" --arg b "${A_SERVER_NVIDIA}" \
	--arg c "${A_WORKSTATION}" --arg d "${A_WORKSTATION_NVIDIA}" \
	'{stream:"stable",variants:{server:$a,"server-nvidia":$b,workstation:$c,"workstation-nvidia":$d}}')"

setup() {
	[ -f "${WORKFLOW}" ]
	extract_run_block "Find build artifact for the promoted digest" >"${SCRIPT}"
	[ -s "${SCRIPT}" ]
	grep -q 'EXPECTED_DIGEST' "${SCRIPT}"
}

@test "the workflow selects the SBOM by promoted digest, not newest run" {
	grep -q 'image-digest' "${WORKFLOW}"
	grep -q 'EXPECTED_DIGEST' "${WORKFLOW}"
	run grep -Eq -- '--limit[[:space:]=]+1([^0-9]|$)' "${WORKFLOW}"
	[ "$status" -eq 1 ]
	grep -q 'skopeo inspect' "${WORKFLOW}"
	grep -Fq 'sbom-${variant}' "${WORKFLOW}"
	! grep -q 'needs.execute.outputs' "${WORKFLOW}"
}

@test "with newer builds after A, the loop selects the promoted run for all four variants" {
	local bin="${BATS_TEST_TMPDIR}/bin"
	make_gh_stub "${bin}"
	make_skopeo_stub "${bin}"

	local gh_output="${BATS_TEST_TMPDIR}/gh_output"
	local stub_log="${BATS_TEST_TMPDIR}/gh-stub.log"
	: >"${gh_output}" "${stub_log}"
	if ! env PATH="${bin}:${PATH}" GITHUB_OUTPUT="${gh_output}" \
		REPOSITORY="HuntedRaven7/Fluorite" \
		BUILD_WORKFLOW=build-image.yml BUILD_BRANCH=main \
		IMAGE="ghcr.io/huntedraven7" STREAM_NAME=stable \
		SBOM_ARTIFACT=release-digests \
		DIGESTS_JSON="${DIGESTS_JSON}" \
		STUB_PROMOTED_DIGEST="${A_SERVER}" \
		STUB_LOG="${stub_log}" \
		bash "${SCRIPT}"; then
		cat "${stub_log}" >&2
		return 1
	fi

	[ "$(sed -n 's/^run_id=//p' "${gh_output}")" = "100" ]
	[ "$(sed -n 's/^digest=//p' "${gh_output}")" = "${A_SERVER}" ]
	[ "$(sed -n 's/^head_sha=//p' "${gh_output}")" = "$(printf '%040d' 100)" ]
	local bound
	bound="$(sed -n '/^digests_json<</,/^EOF$/p' "${gh_output}" | sed '1d;$d')"
	[ "$(jq -r '.variants["server"]' <<<"${bound}")" = "${A_SERVER}" ]
	[ "$(jq -r '.variants["server-nvidia"]' <<<"${bound}")" = "${A_SERVER_NVIDIA}" ]
	[ "$(jq -r '.variants["workstation"]' <<<"${bound}")" = "${A_WORKSTATION}" ]
	[ "$(jq -r '.variants["workstation-nvidia"]' <<<"${bound}")" = "${A_WORKSTATION_NVIDIA}" ]
}

@test "the release fails before publication when no run carries the promoted digests" {
	local bin="${BATS_TEST_TMPDIR}/bin"
	make_gh_stub "${bin}"
	make_skopeo_stub "${bin}"

	local gh_output="${BATS_TEST_TMPDIR}/gh_output"
	: >"${gh_output}"
	run env PATH="${bin}:${PATH}" GITHUB_OUTPUT="${gh_output}" \
		REPOSITORY="HuntedRaven7/Fluorite" \
		BUILD_WORKFLOW=build-image.yml BUILD_BRANCH=main \
		IMAGE="ghcr.io/huntedraven7" STREAM_NAME=stable \
		SBOM_ARTIFACT=release-digests \
		DIGESTS_JSON="${DIGESTS_JSON}" \
		STUB_PROMOTED_DIGEST="${A_SERVER}" STUB_BEHAVIOR="a-missing" \
		bash "${SCRIPT}"
	[ "$status" -eq 1 ]
	[[ "${output}" == *"No retained SBOM matches promoted digest"* ]]
}

@test "release digest remains bound to the selected SBOM when the tag moves" {
	local bin="${BATS_TEST_TMPDIR}/bin"
	make_gh_stub "${bin}"
	make_skopeo_stub "${bin}"

	local selected="${BATS_TEST_TMPDIR}/selected"
	local stub_log="${BATS_TEST_TMPDIR}/gh-stub.log"
	: >"${selected}" "${stub_log}"
	if ! env PATH="${bin}:${PATH}" GITHUB_OUTPUT="${selected}" \
		REPOSITORY="HuntedRaven7/Fluorite" \
		BUILD_WORKFLOW=build-image.yml BUILD_BRANCH=main \
		IMAGE="ghcr.io/huntedraven7" STREAM_NAME=stable \
		SBOM_ARTIFACT=release-digests \
		DIGESTS_JSON="${DIGESTS_JSON}" \
		STUB_PROMOTED_DIGEST="${A_SERVER}" \
		STUB_LOG="${stub_log}" \
		bash "${SCRIPT}"; then
		cat "${stub_log}" >&2
		return 1
	fi
	local matched
	matched="$(sed -n 's/^digest=//p' "${selected}")"

	local digest_script="${BATS_TEST_TMPDIR}/digest.sh"
	extract_run_block "Get image digest" >"${digest_script}"
	grep -Fq 'MATCHED_DIGEST: ${{ steps.build_run.outputs.digest }}' "${WORKFLOW}"

	local result="${BATS_TEST_TMPDIR}/result"
	: >"${result}"
	run env MATCHED_DIGEST="${matched}" STUB_PROMOTED_DIGEST="${B_DIGEST}" \
		PATH="${bin}:${PATH}" GITHUB_OUTPUT="${result}" \
		IMAGE="ghcr.io/huntedraven7" STREAM_NAME=stable bash "${digest_script}"
	[ "$status" -eq 0 ]
	[ "$(sed -n 's/^digest=//p' "${result}")" = "${A_SERVER}" ]
}

@test "inline digest resolution rejects failed or malformed lookups" {
	local bin="${BATS_TEST_TMPDIR}/bin"
	make_skopeo_stub "${bin}"
	local digest_script="${BATS_TEST_TMPDIR}/digest.sh"
	extract_run_block "Get image digest" >"${digest_script}"
	local result="${BATS_TEST_TMPDIR}/result"
	: >"${result}"

	run env MATCHED_DIGEST="" STUB_PROMOTED_DIGEST="${A_SERVER}" \
		PATH="${bin}:${PATH}" GITHUB_OUTPUT="${result}" \
		IMAGE="ghcr.io/huntedraven7" STREAM_NAME=stable bash "${digest_script}"
	[ "$status" -eq 0 ]
	[ "$(sed -n 's/^digest=//p' "${result}")" = "${A_SERVER}" ]

	for bad in "" "sha256:unknown"; do
		: >"${result}"
		run env MATCHED_DIGEST="" STUB_PROMOTED_DIGEST="${bad}" \
			PATH="${bin}:${PATH}" GITHUB_OUTPUT="${result}" \
			IMAGE="ghcr.io/huntedraven7" STREAM_NAME=stable bash "${digest_script}"
		[ "$status" -ne 0 ]
		[ ! -s "${result}" ]
	done
}

@test "the stub reads the short limit form, so -L 1 cannot hide the promoted run" {
	local bin="${BATS_TEST_TMPDIR}/bin"
	make_gh_stub "${bin}"
	make_skopeo_stub "${bin}"

	local form workflow script gh_output out status
	local variant=0
	for form in "-L 1" "-L1"; do
		variant=$((variant + 1))
		workflow="${BATS_TEST_TMPDIR}/workflow-limit-${variant}.yml"
		script="${BATS_TEST_TMPDIR}/selection-limit-${variant}.sh"
		sed -E "s/(-L[[:space:]]*|--limit[[:space:]=]+)[0-9]+/${form}/" "${WORKFLOW}" >"${workflow}"
		run grep -qF -- "${form}" "${workflow}"
		[ "${status}" -eq 0 ]
		extract_run_block "Find build artifact for the promoted digest" "${workflow}" >"${script}"
		[ -s "${script}" ]

		gh_output="${BATS_TEST_TMPDIR}/gh_output_limit"
		: >"${gh_output}"
		status=0
		if out="$(env PATH="${bin}:${PATH}" GITHUB_OUTPUT="${gh_output}" \
			REPOSITORY="HuntedRaven7/Fluorite" \
			BUILD_WORKFLOW=build-image.yml BUILD_BRANCH=main \
			IMAGE="ghcr.io/huntedraven7" STREAM_NAME=stable \
			SBOM_ARTIFACT=release-digests \
			DIGESTS_JSON="${DIGESTS_JSON}" \
			STUB_PROMOTED_DIGEST="${A_SERVER}" \
			bash "${script}" 2>&1)"; then
			status=0
		else
			status=$?
		fi
		[ "${status}" -eq 1 ]
		[[ "${out}" == *"No retained SBOM matches promoted digest"* ]]
	done
}
