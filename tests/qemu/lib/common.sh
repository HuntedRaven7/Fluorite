#!/usr/bin/env bash
# Shared logging, assertion, and dependency helpers for the Fluorite QEMU E2E harness.
# Sourced by run-e2e.sh; not executed directly.

E2E_CHECKS=0
E2E_FAILURES=0
E2E_WARNINGS=0
E2E_CHECK_LOG=""

e2e_log_init() {
    E2E_CHECK_LOG="$1"
    : >"${E2E_CHECK_LOG}"
}

log_info() {
    printf '[info]  %s\n' "$*" | tee -a "${E2E_CHECK_LOG:-/dev/null}"
}

log_warn() {
    E2E_WARNINGS=$((E2E_WARNINGS + 1))
    printf '[warn]  %s\n' "$*" | tee -a "${E2E_CHECK_LOG:-/dev/null}" >&2
}

log_pass() {
    printf '[pass]  %s\n' "$*" | tee -a "${E2E_CHECK_LOG:-/dev/null}"
}

log_fail() {
    E2E_FAILURES=$((E2E_FAILURES + 1))
    printf '[FAIL]  %s\n' "$*" | tee -a "${E2E_CHECK_LOG:-/dev/null}" >&2
}

# Run a strict check: record pass/fail, print diagnostics on failure, do not abort.
# Usage: run_check "description" command [args...]
run_check() {
    local desc="$1"
    shift
    local out
    E2E_CHECKS=$((E2E_CHECKS + 1))
    if out=$("$@" 2>&1); then
        log_pass "${desc}"
        if [[ -n "${out}" ]]; then
            printf '%s\n' "${out}" >>"${E2E_CHECK_LOG:-/dev/null}"
        fi
        return 0
    fi
    log_fail "${desc}"
    if [[ -n "${out}" ]]; then
        printf '%s\n' "${out}" | tee -a "${E2E_CHECK_LOG:-/dev/null}" >&2
    fi
    return 1
}

# Run a check that may fail on hosted CI (no GPU hardware, etc.).
# With E2E_REQUIRE_GPU=1 a failure is fatal instead of a warning.
# Usage: run_best_effort "description" command [args...]
run_best_effort() {
    local desc="$1"
    shift
    local out
    E2E_CHECKS=$((E2E_CHECKS + 1))
    if out=$("$@" 2>&1); then
        log_pass "${desc}"
        if [[ -n "${out}" ]]; then
            printf '%s\n' "${out}" >>"${E2E_CHECK_LOG:-/dev/null}"
        fi
        return 0
    fi
    if [[ "${E2E_REQUIRE_GPU:-0}" == "1" ]]; then
        log_fail "${desc} (required GPU hardware check)"
    else
        log_warn "${desc} (best-effort on CI without GPU hardware): ${out}"
    fi
    if [[ -n "${out}" ]]; then
        printf '%s\n' "${out}" >>"${E2E_CHECK_LOG:-/dev/null}"
    fi
    return 0
}

# Fatal error with a clear message.
die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

require_command() {
    local cmd="$1"
    local hint="${2:-}"
    command -v "${cmd}" >/dev/null 2>&1 || die "missing command '${cmd}'${hint:+ — ${hint}}"
}

require_root_or_podman() {
    if [[ "${UID}" -ne 0 ]] && ! command -v podman >/dev/null 2>&1; then
        die "podman is required to build a bootable disk image (or run as root)"
    fi
}

e2e_summary() {
    printf 'Summary: %d checks, %d failure(s), %d warning(s)\n' \
        "${E2E_CHECKS}" "${E2E_FAILURES}" "${E2E_WARNINGS}" | tee -a "${E2E_CHECK_LOG:-/dev/null}"
    if ((E2E_FAILURES > 0)); then
        log_fail "E2E run failed; see ${E2E_CHECK_LOG:-the log above}"
        return 1
    fi
    log_pass "E2E run passed"
    return 0
}
