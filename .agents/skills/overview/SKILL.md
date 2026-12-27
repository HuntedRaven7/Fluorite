---
name: overview
description: >-
  Architecture, repository layout, and file map for the Fluorite Arch Linux
  bootc image family. Use when orienting to the repository, tracing how the
  images are assembled, or deciding which skill covers a task.
---

# Overview

Fluorite (`HuntedRaven7/Fluorite`) builds four **Arch Linux bootc** operating
system images from `archlinux:latest` (rolling, `x86_64`). Images are published
under `ghcr.io/huntedraven7/<variant>:<stream>` with the short variant names
`server`, `server-nvidia`, `workstation`, `workstation-nvidia`. There is no
`debian-bootc` prefix, no Fedora/Bluefin base, and no upstream common layers.

The architecture plan is [docs/arch-bootc-plan.md](../../../docs/arch-bootc-plan.md);
the repository-wide rules are [AGENTS.md](../../../AGENTS.md).

| Variant | Kernel | Desktop / stack |
|---|---|---|
| `server` | `linux-lts` 6.18.71-2 + ZFS options | text console, Docker, nftables, ZFS-ready |
| `server-nvidia` | `linux-lts` 6.18.71-2 + ZFS options | server + NVIDIA CUDA/Docker passthrough (CDI) |
| `workstation` | RC kernel built from `packaging/linux-rc/PKGBUILD` | Ly → Umbriel (Wayland) → Quickshell, `mise` |
| `workstation-nvidia` | RC kernel built from `packaging/linux-rc/PKGBUILD` | workstation + NVIDIA |

`x86_64` only for now; aarch64 waits on Gems Arch packages —
[Gems#23](https://github.com/HuntedRaven7/Gems/issues/23).

## How the images are assembled

The `Containerfile` is the source of truth, with `ARG VARIANT` selecting one of
the four tags. It is a multi-stage build:

1. **Context stage** (`ctx`) — `archlinux:latest` holding local `build/`,
   `custom/`, and `system_files/`. **Do not** consume
   `ghcr.io/projectbluefin/common` or `ghcr.io/ublue-os/brew`; all bootc and
   Homebrew plumbing comes from Gems.
2. **Builder stages** — `kernel-rc` runs `makepkg` on our own
   `packaging/linux-rc/PKGBUILD` (pinned kernel.org RC tarball + Arch config);
   `kernel-lts` prepares `linux-lts` plus the isolated AUR `zfs-linux-lts`
   build; `nvidia-build` compiles `nvidia-open-dkms` against the pinned kernel
   headers so the resulting modules match the LTS/RC kernel.
3. **System stage** — `archlinux:latest` with one `RUN` per phase, mounting the
   context at `/ctx`: `00-setup.sh` (Gems signing key, `[gems]` repo, pacman DB
   relocation to `/usr/lib/sysimage`), `10-packages.sh`, `20-kernel.sh`,
   `30-runtime.sh`, `40-nvidia.sh` (`*-nvidia`), `50-workstation.sh`
   (`workstation*`), `60-server.sh` (`server*`), `70-initramfs.sh` (dracut),
   `80-finalize.sh` (ostree/composefs layout), `90-cleanup.sh`.
4. **Lint** — `bootc container lint --fatal-warnings` at the end of the build;
   optional `chunkah` rechunking behind `ENABLE_RECHUNKING`.

Storage is standard ostree-backed composefs (Tartaria `arch-nonsealed` model):
`/sysroot`, `/boot`, `/usr/lib/ostree`, `/ostree -> sysroot/ostree`, and `/home
-> var/home`, `/root -> var/roothome`. Sealed composefs-native UKI + Secure Boot
is a later phase.

Packages come from the signed Gems Arch repository
(`https://quinn.tarxz.zip/gems/arch`, key `652ACCB51DC2BF37158B7E350ECBDB17AEE9F8E7`)
for `bootc`, `bootupd`, `uupd`, `geode`, `lima`, `voxtype`, `homebrew`, and
`brew-proxy`, and from Arch `core`/`extra` for everything else. Exact
`name=ver-rel` pins live in `build/pins.env` and are enforced by `IgnorePkg` in
`/etc/pacman.conf` and a CI pin-drift check.

## Layout

| Path | Holds |
|---|---|
| `Containerfile` | Multi-stage image assembly: `ARG VARIANT`, builders, phases, lint. |
| `Justfile` | Build, VM, release, and test recipes. |
| `build/` | Phase scripts and `pins*.env` (the single machine-readable pin source). |
| `packaging/linux-rc/PKGBUILD` | Our RC kernel package (pinned kernel.org tarball + Arch config). |
| `system_files/` | System files overlaid onto `/` at build time. |
| `custom/brew/` | Brewfiles consumed by Gems Homebrew + `brew-proxy`. |
| `custom/flatpaks/` | Flatpak preinstall declarations, installed on first boot. |
| `custom/ujust/` | `ujust` recipes (`configure-firewall`, `configure-docker`, `install-default-apps`, …). |
| `custom/files/`, `custom/config/` | System files and `/etc/skel` user config seeds. |
| `tests/contract/`, `tests/template/` | BATS contract (image interfaces) and template (build wiring) suites. |
| `tests/qemu/` | QEMU E2E harness: disk builder, VM launcher, per-variant checks, update/rollback. |
| `.github/` | Workflows, Renovate config, issue templates. |
| `.agents/skills/` | These procedures. |
| `docs/arch-bootc-plan.md` | Implementation plan and settled decisions. |

## Which skill

| I need to… | Load |
|---|---|
| Understand the repository, or find the right skill | `overview` |
| Bootstrap Actions, Renovate, branch protection, labels | `onboarding` |
| Add or remove a package, app, or command | `customize` |
| Change the Containerfile, Justfile, a phase, or pins | `build` |
| Change a workflow, Renovate, or the release model | `ci` |
| Fix something broken, or check before a pull request | `troubleshooting` |

## Gates (AGENTS.md)

- **Conventional Commits** — `<type>[scope]: <description>`, ending with
  `Assisted-by: <Model> via <Tool>`.
- **Validate before committing** — `just lint`, `just check`, `just test-unit`,
  `just validate-brewfiles`, `just validate-flatpaks`, plus the PR `validate`
  check (shellcheck + hadolint) and QEMU E2E for promotion.
- **Confirm before pushing** — show the diff and wait.
- **Humans triage and approve**; agents work only on assigned or
  `3-clanker-queue` issues. Keep changes here: `ublue-os/*` is read-only.
- **One PR comment per PR event**, folded into the existing comment; report what
  ran, whether it passed, and what blocked — nothing else.
- **Self-improvement** — ship durable learning by updating the owning skill in
  the same PR, not a follow-up.

## Upstream

- **Gems Arch** (`HuntedRaven7/Gems`, `https://quinn.tarxz.zip/gems/arch`) —
  signed pacman repo providing bootc, bootupd, uupd, Homebrew, and brew-proxy.
- **Arch Linux** `core`/`extra` — base packages.
- **Tartaria** — high-level layout/bootc inspiration only; none of its
  greetd/Niri/Noctalia, firewalld, OCI common layers, or channel matrix.
- `ublue-os/*` is read-only. Do not add `projectbluefin/common` or
  `ublue-os/brew` layers.
