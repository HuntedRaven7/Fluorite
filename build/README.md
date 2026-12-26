# Build scripts

Fluorite is built from `archlinux:latest` with **one `RUN` per phase** in the
`Containerfile`. There is no prefix auto-discovery: the Containerfile names
each script in its own `RUN` block, and the numeric prefixes communicate intent.
The build context (`build/`, `custom/`, and optionally `system_files/` and
`packaging/`) is bind-mounted at `/ctx` in every phase.

## Variants

`ARG VARIANT=server|server-nvidia|workstation|workstation-nvidia` selects one
of four short-named images:

| Variant | Kernel | Desktop | NVIDIA | Builder stages used |
|---|---|---|---|---|
| `server` | pinned `linux-lts` + ZFS | no | no | `kernel-lts` |
| `server-nvidia` | pinned `linux-lts` + ZFS | no | yes | `kernel-lts`, `nvidia-build` |
| `workstation` | pinned RC kernel | Ly + Umbriel + Quickshell | no | `kernel-rc` |
| `workstation-nvidia` | pinned RC kernel | Ly + Umbriel + Quickshell | yes | `kernel-rc`, `nvidia-build` |

The Containerfile gates `40-nvidia.sh` on `*-nvidia`, `50-workstation.sh` on
`workstation*`, and `60-server.sh` on `server*`. Each phase `RUN` still exists
for every variant so the phase order is identical across the matrix.

## Phases

| Script | Does |
|---|---|
| `00-setup.sh` | Validates `VARIANT`; initializes/populates the pacman keyring; imports and lsigns the Gems Arch key `652ACCB51DC2BF37158B7E350ECBDB17AEE9F8E7`; relocates pacman DB/cache/log to `/usr/lib/sysimage/pacman`; adds `[gems]` with `SigLevel = Required DatabaseOptional`; verifies `bootc`/`bootupd`/`uupd` resolve from `[gems]`. |
| `10-packages.sh` | Loads `pins.env` and any `pins-*.env`; installs exact pinned common Arch + Gems packages; auto-pins resolved versions of all installed common packages into `/usr/lib/fluorite/pins.env`; writes `IgnorePkg` to `/etc/pacman.conf`; masks `bootc-fetch-apply-updates.{service,timer}` and enables `uupd.timer`. |
| `20-kernel.sh` | Installs the pinned RC kernel (`workstation*`) or pinned `linux-lts` + ZFS options (`server*`), consuming artifacts already copied into `/` by the builder stages. |
| `30-runtime.sh` | Homebrew/brew-proxy, uupd/ujust plumbing, Flatpak preinstall from `[gems]` and Arch. |
| `40-nvidia.sh` | NVIDIA userspace from Arch `extra` plus precompiled DKMS `.ko` files copied from `nvidia-build`. `*nvidia` only. |
| `50-workstation.sh` | Ly, Umbriel, Quickshell, `xdg-desktop-portal-umbriel`, `mise`. `workstation*` only. |
| `60-server.sh` | Docker, nftables default policy, ZFS tooling, `ujust configure-firewall`. `server*` only. |
| `70-initramfs.sh` | `dracut` initramfs for the single pinned kernel. |
| `80-finalize.sh` | bootc filesystem layout (`/sysroot`, `/boot`, `/usr/lib/ostree`, `/ostree -> sysroot/ostree`, `/usr/lib/ostree/prepare-root.conf` with `[composefs] enabled = true`), `/etc/machine-id`, `image-info.json`. |
| `90-cleanup.sh` | Removes builder users, caches, secrets, and `pacnew` files; prepares for `bootc container lint --fatal-warnings`. |

Helpers: `validate-brewfiles.sh` and `validate-flatpaks.sh` are called by the
Justfile and CI, not by phase `RUN`s.

## Builder artifact contract

The isolated builder stages (`kernel-rc`, `kernel-lts`, `nvidia-build`) extract
only compiled payloads into `/out`, which the `system` stage copies to `/`
*before* phase 00. There is no `/artifacts` staging directory for phase
scripts to read; modules and kernel files are already at their final
`/usr/lib/modules/...` paths:

- `kernel-rc` (workstation*): `makepkg` on `/ctx/packaging/linux-rc/PKGBUILD`;
  extracted package payload including `/usr/lib/modules/<kver>/` and headers.
- `kernel-lts` (server*): pinned AUR `zfs-linux-lts` built against pinned
  `linux-lts-headers`; only `.ko*` files extracted under
  `/usr/lib/modules/<lts-kver>/`.
- `nvidia-build` (*-nvidia): `nvidia-open-dkms` compiled against the exact
  pinned kernel headers (RC headers from `kernel-rc`, LTS headers from Arch);
  only `.ko*` files extracted under
  `/usr/lib/modules/<kver>/updates/dkms/`.

Phases should call `depmod` and regenerate the initramfs as needed; no DKMS,
`base-devel`, `git`, `yay`, or AUR helpers exist in the final image.

## Package pinning

`build/pins.env` is the single source of truth for known `name=ver-rel` pins.
`10-packages.sh` reads it and every `build/pins-*.env` file present (sorted,
later files override earlier ones), installs pinned packages with exact
`pacman -S --needed --noconfirm pkg=ver-rel` constraints, records the resolved
version of every remaining common package in `/usr/lib/fluorite/pins.env`, and
adds all pinned package names to `IgnorePkg` in `/etc/pacman.conf`. Runtime pin
validation compares `pacman -Q` against `/usr/lib/fluorite/pins.env`.

**No AUR or build tools in the final image.** AUR packages (`zfs-linux-lts`)
are compiled only in isolated builder stages; the final image receives compiled
`.ko` files only. Never install `yay`, `paru`, `base-devel`, `dkms`, or a
compiler toolchain in a phase script.

## Gems Arch repository

`[gems]` lives at `https://quinn.tarxz.zip/gems/arch` with
`SigLevel = Required DatabaseOptional` and signing key
`652ACCB51DC2BF37158B7E350ECBDB17AEE9F8E7` from
`https://quinn.tarxz.zip/gems/repo.gpg.asc`. It provides `bootc`, `bootupd`,
`uupd`, `geode`, `lima`, `voxtype`, and (pending publication) `homebrew` and
`brew-proxy`. No `ghcr.io/projectbluefin/common` or `ghcr.io/ublue-os/brew`
layers are consumed anywhere in the build.

## Writing a phase

```bash
#!/usr/bin/env bash
set -euo pipefail

pacman -S --needed --noconfirm some-package
```

- Scripts run as root with `/ctx` bind-mounted from the `ctx` stage.
- Always use noninteractive pacman (`--noconfirm --needed`) and exact pins from
  `pins.env` (or a `pins-<area>.env` file) where a version is specified.
- Keep operations idempotent, one purpose per script, and shellcheck-clean.
- Everything installed into `/usr` must tolerate a read-only composefs root at
  runtime; mutable state belongs in `/var` and `/etc`.
