#!/usr/bin/env bats
# Contract: main -> stable promotion never rebuilds and never promotes a
# partial or unsigned four-variant digest set.
#
# The gate's inline bash is lifted out of promote-main-to-stable.yml and run
# for real with stubbed gh/skopeo/cosign binaries, so a change to the
# four-variant signature/digest check is tested as written. The remaining jobs
# are covered statically for the invariants not visible in a run's logs: one
# promotion branch name, the approver's trust boundary, the trigger cadence,
# and the failure-status reset.
#
# Run with: bats tests/contract/promote-main-to-stable_test.bats

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
WORKFLOW="${REPO_ROOT}/.github/workflows/promote-main-to-stable.yml"
BUILD_WORKFLOW="${REPO_ROOT}/.github/workflows/build-image.yml"
PROMOTION_BRANCH="auto/promote-main-to-stable"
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

make_stubs() {
	local bin="$1"
	mkdir -p "${bin}"
	cat >"${bin}/skopeo" <<'EOF'
#!/usr/bin/env bash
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
	cat >"${bin}/gh" <<'EOF'
#!/usr/bin/env bash
case "${1} ${2}" in
  "run list") printf '[{"databaseId":100,"headSha":"%040d"}]\n' 100 ;;
  "run download")
    dir="${!#}"
    mkdir -p "${dir}"
    case "${STUB_MISSING_VARIANT:-}" in
      "") ;;
      all) exit 2 ;;
      *) if [[ "${STUB_MISSING_VARIANT}" == "digests" ]]; then exit 2; fi ;;
    esac
    if [[ "${STUB_MISSING_VARIANT}" == "digests" ]]; then exit 2; fi
    {
      echo '{'
      echo '  "stream": "stable-testing",'
      echo '  "variants": {'
      i=0
      for v in server server-nvidia workstation workstation-nvidia; do
        case "${v}" in
          server) letter="a" ;;
          server-nvidia) letter="b" ;;
          workstation) letter="c" ;;
          workstation-nvidia) letter="d" ;;
        esac
        d="sha256:$(printf "${letter}%.0s" {1..64})"
        comma=","
        (( i == 3 )) && comma=""
        printf '    "%s": "%s"%s\n' "${v}" "${d}" "${comma}"
        i=$((i + 1))
      done
      echo '  }'
      echo '}'
    } > "${dir}/digests.json"
    for v in server server-nvidia workstation workstation-nvidia; do
      case "${v}" in
        server) letter="a" ;;
        server-nvidia) letter="b" ;;
        workstation) letter="c" ;;
        workstation-nvidia) letter="d" ;;
      esac
      printf 'sha256:%s\n' "$(printf "${letter}%.0s" {1..64})" > "${dir}/${v}.digest"
    done
    ;;
  *) echo "unexpected gh call: $*" >&2; exit 99 ;;
esac
EOF
	chmod +x "${bin}"/*
}

setup() {
	GATE_SCRIPT="${BATS_TEST_TMPDIR}/gate.sh"
	extract_run_block "Verify cosign signatures and exact digests for all four variants" "${WORKFLOW}" >"${GATE_SCRIPT}"
	[ -s "${GATE_SCRIPT}" ]
	grep -q 'cosign verify' "${GATE_SCRIPT}"
}

@test "promote: the gate passes when all four :stable-testing digests are signed and exact" {
	local bin="${BATS_TEST_TMPDIR}/bin"
	make_stubs "${bin}"
	local out="${BATS_TEST_TMPDIR}/out"
	: >"${out}"

	run env PATH="${bin}:${PATH}" GITHUB_OUTPUT="${out}" \
		GITHUB_REPOSITORY="HuntedRaven7/Fluorite" \
		REGISTRY="ghcr.io/HuntedRaven7" \
		bash "${GATE_SCRIPT}"
	[ "$status" -eq 0 ]
	[ "$(sed -n 's/^build_sha=//p' "${out}")" = "$(printf '%040d' 100)" ]
	[ "$(python3 -c '
import json,sys
lines=open(sys.argv[1]).read().splitlines()
start=lines.index("digests<<EOF")+1
end=lines.index("EOF",start)
d=json.loads("\n".join(lines[start:end]))
print(len(d["variants"]))
' "${out}")" -eq 4 ]
}

@test "promote: the gate refuses a variant whose registry digest drifted or signature is missing" {
	local bin="${BATS_TEST_TMPDIR}/bin"
	make_stubs "${bin}"
	local out="${BATS_TEST_TMPDIR}/out"

	for variant in "${VARIANTS[@]}"; do
		: >"${out}"
		run env PATH="${bin}:${PATH}" GITHUB_OUTPUT="${out}" \
			GITHUB_REPOSITORY="HuntedRaven7/Fluorite" \
			REGISTRY="ghcr.io/HuntedRaven7" \
			STUB_BAD_VARIANT="${variant}" bash "${GATE_SCRIPT}"
		[ "$status" -ne 0 ]
	done

	: >"${out}"
	run env PATH="${bin}:${PATH}" GITHUB_OUTPUT="${out}" \
		GITHUB_REPOSITORY="HuntedRaven7/Fluorite" \
		REGISTRY="ghcr.io/HuntedRaven7" \
		STUB_UNSIGNED=1 bash "${GATE_SCRIPT}"
	[ "$status" -ne 0 ]
}

@test "promote: the gate refuses a build artifact missing the four-variant digest set" {
	local bin="${BATS_TEST_TMPDIR}/bin"
	make_stubs "${bin}"
	local out="${BATS_TEST_TMPDIR}/out"
	: >"${out}"

	run env PATH="${bin}:${PATH}" GITHUB_OUTPUT="${out}" \
		GITHUB_REPOSITORY="HuntedRaven7/Fluorite" \
		REGISTRY="ghcr.io/HuntedRaven7" \
		STUB_MISSING_VARIANT=all bash "${GATE_SCRIPT}"
	[ "$status" -ne 0 ]
	[[ "$output" == *"No main build has cosign-verified digests"* ]]
}

@test "promote: every job names the same promotion branch and targets stable" {
	run grep -c "PROMOTION_BRANCH: ${PROMOTION_BRANCH}" "${WORKFLOW}"
	[ "$status" -eq 0 ]
	[ "$output" -ge 4 ]
	grep -Fq -- "--base stable" "${WORKFLOW}"
	grep -Fq 'source_branch: main' "${WORKFLOW}" || grep -Fq 'git fetch origin main stable' "${WORKFLOW}"
}

@test "promote: the PR lookup is scoped to an open same-repository promotion PR" {
	run grep -A8 -F 'gh pr list' "${WORKFLOW}"
	[ "$status" -eq 0 ]
	[[ "$output" == *"--state open"* ]]
	[[ "$output" == *'--head "${PROMOTION_BRANCH}"'* ]]
	[[ "$output" == *"--json number,isCrossRepository"* ]]
	[[ "$output" == *'select(.isCrossRepository | not)'* ]]
}

@test "promote: the run approver stays inside its trust boundary" {
	local filter
	filter="$(grep -F 'runs_filter=' "${WORKFLOW}")"
	[ -n "${filter}" ]
	[[ "${filter}" == *'.head_branch == \"${PROMOTION_BRANCH}\"'* ]]
	[[ "${filter}" == *'.actor.login == \"github-actions[bot]\"'* ]]
	grep -Fq 'actions/runs?status=action_required' "${WORKFLOW}"
}

@test "promote: opens weekly on Tuesdays or on dispatch, and refreshes after a green build" {
	local build_name
	build_name="$(sed -n 's/^name: *//p' "${BUILD_WORKFLOW}")"
	[ -n "${build_name}" ]

	local on_block
	on_block="$(awk '/^on:/ { grab = 1; next } grab && /^[^ #]/ { exit } grab' "${WORKFLOW}")"
	[ -n "${on_block}" ]
	[[ "${on_block}" == *'cron: "0 4 * * 2"'* ]]
	[[ "${on_block}" == *"workflow_dispatch:"* ]]
	[[ "${on_block}" == *"workflows: [\"${build_name}\"]"* ]]
	[[ "${on_block}" == *"types: [completed]"* ]]
	[[ "${on_block}" == *"branches: [main]"* ]]
	run grep -E '^  push:' <<<"${on_block}"
	[ "$status" -eq 1 ]
}

@test "promote: the open-pr decision promotes on schedule and dispatch, and refreshes only an open PR" {
	local script stub out
	script="$(awk '/^  open-pr:/ { grab = 1 } grab && /^        run: \|/ { body = 1; next } body && /^  [^ ]/ { exit } body' "${WORKFLOW}" | sed 's/^          //')"
	[ -n "${script}" ]
	stub="${BATS_TEST_TMPDIR}/bin"
	mkdir -p "${stub}"
	printf '#!/usr/bin/env bash\necho "${FAKE_OPEN_COUNT}"\n' >"${stub}/gh"
	chmod +x "${stub}/gh"

	decide() {
		out="${BATS_TEST_TMPDIR}/out"
		: >"${out}"
		env PATH="${stub}:${PATH}" GITHUB_OUTPUT="${out}" REPOSITORY=o/r \
			PROMOTION_BRANCH="${PROMOTION_BRANCH}" EVENT_NAME="$1" \
			BUILD_CONCLUSION="$2" FAKE_OPEN_COUNT="$3" bash -c "${script}" >/dev/null
		cat "${out}"
	}

	[ "$(decide schedule '' 0)" = "proceed=true" ]
	[ "$(decide workflow_dispatch '' 0)" = "proceed=true" ]
	[ "$(decide workflow_run success 1)" = "proceed=true" ]
	[ "$(decide workflow_run success 0)" = "proceed=false" ]
	[ "$(decide workflow_run failure 1)" = "proceed=false" ]
	[ "$(decide workflow_run cancelled 1)" = "proceed=false" ]
}

@test "promote: a failed main build marks the digest gate pending" {
	local job
	job="$(awk '/^  sbom-status-stale:/ { grab = 1; print; next } grab && /^  [^ #]/ { exit } grab' "${WORKFLOW}")"
	[ -n "${job}" ]
	[[ "${job}" == *"if: github.event_name == 'workflow_run' && github.event.workflow_run.conclusion != 'success'"* ]]
	[[ "${job}" == *"statuses: write"* ]]
	[[ "${job}" == *"state=pending"* ]]
	[[ "${job}" == *'context="release/digests"'* ]]
	[[ "${job}" == *"--state open"* ]]
	[[ "${job}" == *'select(.isCrossRepository | not)'* ]]
}

@test "promote: every push to main builds, so every push refreshes the promotion PR" {
	run grep -E '^[[:space:]]+paths(-ignore)?:' "${BUILD_WORKFLOW}"
	[ "$status" -eq 1 ]
}
