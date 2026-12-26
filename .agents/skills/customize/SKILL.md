---
name: customize
description: >-
  Decide where a package, app, or command belongs — pacman at build time with
  pins, Homebrew, Flatpak, or ujust — and how each is validated in the Fluorite
  Arch bootc images. Use when adding or removing something from an image.
---

# Customize

## Where does it go?

| The thing is… | Put it in | Installed |
|---|---|---|
| A system package the image needs to boot or run | `build/10-packages.sh` + `build/pins.env` | at build time |
| A kernel or kernel-module package | `build/20-kernel.sh` / `packaging/linux-rc/PKGBUILD` | at build time |
| A CLI tool a user chooses to have | `custom/brew/*.Brewfile` | on demand, by the user via Gems Homebrew |
| A GUI application | `custom/flatpaks/*.preinstall` | on first boot |
| A command that configures the system | `custom/ujust/*.just` | available from first login |
| A system file: unit, preset, tmpfiles.d | `system_files/` or `custom/files/` | at build time |
| Per-user config for new accounts | `custom/config/` | at build time, into `/etc/skel` |

The dividing line is who decides and when: build time for what the image must
have, runtime for what the user chooses. The root filesystem is immutable
(composefs); ad hoc `pacman -Syu` on a booted system is not the update path —
`bootc`/`uupd` is.

## By destination

### Build-time packages and pins

`build/10-packages.sh` uses `pacman -S --needed --noconfirm` with exact
`pkg=ver-rel` constraints. Add every pinned package to `build/pins.env` and
`IgnorePkg` in `/etc/pacman.conf`. Gems Arch
(`https://quinn.tarxz.zip/gems/arch`) supplies `bootc`, `bootupd`, `uupd`,
`geode`, `lima`, `voxtype`, `homebrew`, and `brew-proxy`; Arch `core`/`extra`
supplies the rest. Avoid AUR; only pinned ZFS LTS packages get an isolated
builder stage, and the RC kernel is built from our own PKGBUILD in
`packaging/linux-rc/`.

Variant gating matters: `mise` is workstation-only; Docker/nftables/ZFS are
server-only; NVIDIA packages are `*-nvidia` only and must be compiled against
the pinned kernel headers (`modinfo -F vermagic nvidia` must match `uname -r`).

### Homebrew

`homebrew` and `brew-proxy` come from `[gems]`, not from `ublue-os/brew` OCI
layers. Brewfiles in `custom/brew/` are unpacked/installed on first boot;
`just validate-brewfiles` checks their syntax without evaluating Ruby.

### Flatpak

Preinstall declarations in `custom/flatpaks/` are installed on first boot via
`ujust install-default-apps`; `just validate-flatpaks` checks Flathub.

### ujust

Recipes in `custom/ujust/`: `configure-firewall` (nftables),
`configure-docker`, `install-default-apps`, and system helpers. No `dnf5`,
`rpm`, or unpinned `pacman` writes — the image is immutable. `ujust --list` is
checked in the QEMU E2E suite.

### System files and user config

`system_files/` and `custom/files/` mirror `/`; `custom/config/` seeds
`/etc/skel/.config/`. Never put `/etc/machine-id` or SSH host keys in the image.

## Removing something

The reverse of adding: delete the line, pin, and file, then check nothing still
references it. A package removed from the package phase may still arrive as a
dependency or from Gems/Arch; `bootc container lint --fatal-warnings`,
`just check-pins`, and the contract/QEMU suites catch the obvious cases.

## Validate

```bash
just lint
just check
just test-unit
just validate-brewfiles
just validate-flatpaks
just build
tests/qemu/run-e2e.sh -i "<built-image>" -v <variant>
```

CI runs static gates plus QEMU E2E on x86_64; see
[AGENTS.md](../../../AGENTS.md) for the commit/push gates and
[tests/qemu/README.md](../../../tests/qemu/README.md) for E2E usage.
