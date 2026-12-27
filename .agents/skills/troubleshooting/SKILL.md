---
name: troubleshooting
description: >-
  Symptom to cause to fix for Fluorite Arch bootc build, CI, QEMU E2E, and
  runtime failures, plus the pre-commit checklist. Use when something is broken
  or before opening a pull request.
---

# Troubleshooting

## Before a pull request

From [AGENTS.md](../../../AGENTS.md):

- [ ] **Conventional Commit** — `<type>[scope]: <description>`, ending with
      `Assisted-by: <Model> via <Tool>`.
- [ ] `just lint` — shellcheck on every tracked `*.sh` script.
- [ ] `just check` — Justfile syntax.
- [ ] `just test-unit` — contract + template BATS suites.
- [ ] `just test-contract` / `just validate-brewfiles` / `just validate-flatpaks`
      if those areas changed.
- [ ] `just check-pins` and `bootc container lint --fatal-warnings` when the
      image or `build/pins.env` changed.
- [ ] `tests/qemu/run-e2e.sh` for affected variants when a built image is
      available.
- [ ] **Confirm before pushing** — show the diff and wait.

CI runs the same static gates plus QEMU E2E; running them locally only makes
the pull request quiet. One PR comment per event, folded into the existing one:
report what ran, whether it passed, and what blocked.

## Build

| Symptom | Cause | Fix |
|---|---|---|
| `bootc container lint --fatal-warnings` fails on a nonempty `/run` | a phase wrote into `/run` in an image layer | remove it in `90-cleanup.sh`; that phase deliberately does not mount `/run` as tmpfs |
| `just check-pins` or E2E `pacman -Q` mismatch | installed package drifted from `build/pins.env`, or a pin changed without `IgnorePkg` | install exact `pkg=ver-rel` constraints and update both `build/pins.env` and `/etc/pacman.conf` |
| NVIDIA module fails to load or `modinfo -F vermagic nvidia` differs from `uname -r` | prebuilt `nvidia-open` from Arch `extra` is built against `core/linux`, not `linux-lts` or our RC kernel | build `nvidia-open-dkms` in the builder stage against the pinned kernel headers, ship only the `.ko` files + userspace, and rebuild initramfs; never put DKMS or a compiler in the final image |
| `modprobe zfs` fails on `server` | `zfs-linux-lts` built against a different `linux-lts` release | rebuild against the exact pinned `linux-lts` 6.18.71-2 and `linux-lts-headers` |
| RC kernel package fails to build | kernel.org RC tarball or Arch config pin drifted in `packaging/linux-rc/PKGBUILD` | restore the pinned source and config; do not fall back to an AUR kernel |
| aarch64 build fails or has no `bootc`/`uupd` | Gems Arch does not publish aarch64 packages yet | expected — aarch64 waits on [Gems#23](https://github.com/HuntedRaven7/Gems/issues/23); target `x86_64` |
| composefs or fs-verity E2E check fails | `80-finalize.sh` layout or ostree/composefs objects are wrong | check `/sysroot`, `/ostree -> sysroot/ostree`, `/usr/lib/ostree`, and `lsattr` verity flags on ostree content files |
| hadolint flags the Containerfile | a rule in `.github/hadolint.yaml` | fix it, or add a suppression with a reason |
| forbidden common/brew layer or build tool appears in image | an OCI layer or `base-devel`/`makepkg`/`yay`/`dkms`/`gcc` leaked in | remove it; bootc/Homebrew come from Gems pacman packages, not `projectbluefin/common` or `ublue-os/brew` |

## CI

| Symptom | Cause | Fix |
|---|---|---|
| `validate` never runs | branch protection names a check no workflow produces | the context must be exactly `validate` |
| QEMU E2E is very slow | `/dev/kvm` is unavailable and QEMU fell back to TCG | check `/dev/kvm` on the runner; run on an x86_64 runner with KVM and keep `--ram`/`--cpus` bounded |
| guest never answers SSH | disk build produced an unbootable image, or `--root-ssh-authorized-keys` was not applied | inspect `serial.log` and `qemu.log` in `tests/qemu/results/<variant>/`; try `--disk-backend image-builder` |
| promotion PR will not merge | QEMU E2E failed for a variant, `stable` requires an approval, or the candidate is unsigned | fix the failing E2E variant, set required approvals to 0, ensure signing succeeded |
| Renovate logs a skip and opens nothing | `RENOVATE_TOKEN` is not set | expected; set the secret to turn Renovate on |
| Renovate fails on `Validate RENOVATE_TOKEN` | the token is expired or lacks the `workflow` scope | recreate the token |
| a bats case appears to pass though its `! grep` assertion is false | bash exempts `!`-negated commands from `set -e` | use `run grep …` then `[ "$status" -eq 1 ]` |

## Runtime / QEMU E2E

| Symptom | Cause | Fix |
|---|---|---|
| `ujust` shows no custom commands | recipes were not copied into the image | check `custom/ujust/` and the runtime phase that installs them |
| `brew --version` missing on first boot | Gems Homebrew / `brew-proxy` first-boot unpack has not finished | E2E waits up to 240s; check `journalctl -u` for the first-boot unit and `[gems]` availability |
| Ly is inactive or not on tty2 | `50-workstation.sh` did not enable the unit or tty2 config | check `systemctl cat ly.service ly@tty2.service` and `pgrep -x ly` |
| Umbriel/Quickshell smoke fails in E2E | headless Wayland backend or session user setup failed | inspect `/tmp/fluorite-e2e-umbriel.log` and `/tmp/fluorite-e2e-quickshell.log` via the E2E check output |
| `nvidia-smi` or `--gpus all` failed on hosted CI | no GPU hardware on the runner | expected best-effort warning; use `--require-gpu` only on GPU hardware |
| update/rollback persistence check fails | `/etc` or `/var` was baked into the image or `machine-id` was regenerated | never bake `/etc/machine-id` or SSH host keys; keep `/etc` and `/var` writable and persistent |
| E2E `--second-tag` fails with a digest-pinned ref | tag substitution is ambiguous for `@sha256:...` refs | pass `--update-image` with an explicit registry-reachable reference |

## Capturing what you learned

When a fix here was non-obvious, put it in the skill that owns the area, in the
same pull request. That is the only home for durable learning.
