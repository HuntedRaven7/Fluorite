---
name: ci
description: >-
  GitHub Actions, Renovate, static/QEMU E2E gates, the two-branch release model,
  signing, and promotion for Fluorite. Use when changing workflows, dependency
  policy, or releasing.
---

# CI

## Workflows

| Workflow | Trigger | Does |
|---|---|---|
| `build-image.yml` | every push to `main` (no path filter), dispatch | Builds, signs, and pushes the four Arch bootc variants. |
| `execute-release.yml` | push to `stable` | Promotes the candidate digest. Does not rebuild. |
| `promote-main-to-stable.yml` | weekly schedule, dispatch; completed `build-image.yml` run on `main` refreshes an already-open PR | Opens the squash promotion PR and runs the release gate on it. |
| `pr-validation.yml` | pull request | The `validate` check: shellcheck, hadolint (`.github/hadolint.yaml`), static gates. |
| `pr-build.yml` | pull request, merge queue | The `PR image build` check: builds the variants (no push, no signing). |
| `unit-tests.yml` | push, pull request, merge queue | The BATS unit/contract/template suites. |
| `validate-brewfiles.yml` | pull request, merge queue | Brewfile syntax validation. |
| `validate-flatpaks.yml` | pull request, merge queue | Flatpak preinstall validation against Flathub. |
| `validate-justfiles.yml` | pull request, merge queue | `just check`. |
| `validate-renovate.yml` | pull request, merge queue, push | Renovate config validation. |
| `renovate.yml` | schedule, config change | Runs Renovate. |
| `clean.yml` | schedule | Deletes old images, except channel tags; add new channel tags to `exclude-tags`. |

Static gates on every PR: shellcheck on all tracked `*.sh`, hadolint on the
Containerfile, `just check`, `just test-unit`, `just test-contract`,
`just check-pins` (`pacman -Q` vs `build/pins.env`), no
`projectbluefin/common` / no `ublue-os/brew` layer, no build tool leak
(`base-devel`, `makepkg`, `yay`, `dkms`, `gcc`), and
`bootc container lint --fatal-warnings`.

## QEMU E2E gate

`tests/qemu/run-e2e.sh` builds a bootable disk from each variant
(`bootc install to-disk` in a privileged container or `image-builder
--bootc-ref`), boots it under QEMU with `/dev/kvm` when available (TCG
fallback), and verifies composefs/fs-verity, `bootc status`, `pacman -Q` vs
`build/pins*.env`, `uupd --dry-run`, `ujust --list`, `/etc` + `/var` persistence,
`machine-id`, no baked SSH host keys, and per-variant checks. With a second tag
it also runs `uupd --apply` / `bootc upgrade`, reboots, verifies persistence and
pins, then `bootc rollback` and reboots again.

- Runs on `ubuntu-26.04` x64 runners where `/dev/kvm` is generally exposed;
  aarch64 waits on [Gems#23](https://github.com/HuntedRaven7/Gems/issues/23).
- Set explicit job timeouts and resource limits; TCG fallback is much slower.
- GPU hardware checks (`nvidia-smi` returning a GPU, `docker run --gpus all`)
  are **best-effort on hosted CI** (`--require-gpu` off) and blocking on
  self-hosted GPU hardware (`--require-gpu` on).
- Promotion `main → stable` blocks on static gates + QEMU E2E for all four
  variants.

See [tests/qemu/README.md](../../../tests/qemu/README.md) for local and CI
usage, disk backends, and artifacts.

## The release model

`main` publishes `:stable-testing`. `stable` never rebuilds: promotion is a
squash PR from `main` to `stable`, and `execute-release.yml` copies the exact
digest `main` already built. The root [README.md](../../../README.md) owns the
release table and the promotion gate's current limits.

`build-image.yml` takes no `paths`/`paths-ignore` filter on purpose: while a
promotion PR is open it is refreshed only when that build finishes, so a push
that skips the build moves `main` past the PR's tree and the promotion refuses
to advance. If `main` has moved since the PR was refreshed, run
`gh workflow run promote-main-to-stable.yml --ref main` before merging.

The release SBOM is generated at build time for the exact pushed digest, not
scanned on the release run. Arch uses pacman, so the SBOM cataloger must be
chosen for the pacman database rather than RPM: `rpm-db-cataloger` from the
Bluefin template is wrong here. Keep the cataloging command in the Justfile
recipe only, so workflows and tests share one definition.

## Signing

Keyless OIDC via Cosign. There are no keys to generate or store; the workflow
needs `id-token: write` and `packages: write`. Unsigned images fail the
promotion gate. The root README owns the verification command.

The promotion gate is the only enforcement point. Nothing checks the signature
on an installed system, so update transports are unverified; do not claim
device-side signature verification while signing stays keyless.

## Renovate

Self-hosted, running every six hours. It pins GitHub Actions to SHAs and
updates `build/pins.env` and image digests. The policy lives in
`.github/renovate.json`: low-risk updates automerge once checks pass; majors
wait for a pull request and get `needs-owner-merge`. Release workflows stay on
their own branch with `automerge: false`, except pin-only bumps that pass
checks. Renovate needs `RENOVATE_TOKEN` and auto-merge enabled; with the secret
unset the workflow logs a skip and stays green.

Because pacman has no apt-style preferences, a Renovate pin bump must update
both `build/pins.env` and any `IgnorePkg` constraints together; a mismatch
fails `just check-pins` and the QEMU E2E pin check.

## Making a change

1. Open a pull request against `main` with a Conventional Commit title and the
   `Assisted-by` trailer (see [AGENTS.md](../../../AGENTS.md)).
2. Wait for static gates, the image build, and QEMU E2E (x86_64).
3. Fold new findings into one PR comment per event; report what ran, passed,
   and blocked — nothing else.
4. Merge. `main` publishes `:stable-testing`.
5. Review and merge the promotion PR to publish `:stable`. **Confirm before
   pushing.**

## Common CI pitfalls

- A check that has never run is not offered in branch protection: push or open
  a PR first, then select the exact check name.
- `validate` must be exactly `validate`; `unit-tests.yml` and QEMU E2E are
  separate required checks once enabled.
- A skipped bats case still reports `ok … # skip`; check logs for skips after
  changing runner namespace/isolation setup.
- In bash, a bare `! grep …` is exempt from `set -e` and can be an inert
  assertion; use `run grep …` followed by `[ "$status" -eq 1 ]`.
- A stub has to honour the flags it models, and assertions on workflows should
  match flags rather than whole wrapped command lines.
