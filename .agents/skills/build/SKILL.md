---
name: build
description: >-
  The Containerfile, Justfile, build phases, RC kernel packaging, NVIDIA
  compatibility, and pinning. Use when changing how the Fluorite Arch bootc
  images are assembled.
---

# Build

## The Containerfile

Single file, `ARG VARIANT=server|server-nvidia|workstation|workstation-nvidia`.
Base: `archlinux:latest` (rolling, `x86_64`); aarch64 waits on Gems#23. Its
structure, in order:

1. **Context stage (`ctx`)** — `COPY build`, `COPY custom`, `COPY system_files`
   from the local tree. No `projectbluefin/common` and no `ublue-os/brew`: all
   bootc/Homebrew plumbing is installed as pacman packages from Gems.
2. **Builder stages** —
   - `kernel-rc`: `makepkg` on `packaging/linux-rc/PKGBUILD` (pinned
     kernel.org RC tarball + Arch config) → `linux-rc`, `linux-rc-headers`.
   - `kernel-lts`: `linux-lts` + `zfs-linux-lts` from an isolated AUR builder
     stage, matched to the exact pinned `linux-lts` build.
   - `nvidia-build`: `nvidia-open-dkms` compiled against the pinned
     `linux-lts-headers` / RC kernel headers; only the resulting `.ko` files and
     userspace from `nvidia-utils`/`nvidia-open` are shipped. No DKMS or
     compiler toolchain in the final image.
3. **System stage phases** — one `RUN` per script, in order:
   `00-setup.sh` (Gems key import, `[gems]` in `/etc/pacman.conf`, pacman DB
   relocation to `/usr/lib/sysimage`), `10-packages.sh` (exact pins),
   `20-kernel.sh`, `30-runtime.sh` (bootupd, uupd, Homebrew + brew-proxy,
   ujust, flatpak), `40-nvidia.sh` (`*-nvidia`), `50-workstation.sh`
   (`workstation*`: Ly, Umbriel, Quickshell, `xdg-desktop-portal-umbriel`,
   `mise`), `60-server.sh` (`server*`: docker, nftables, ZFS),
   `70-initramfs.sh` (dracut `--no-hostonly --reproducible --zstd`),
   `80-finalize.sh` (`/sysroot`, `/boot`, `/usr/lib/ostree`, `/ostree ->
   sysroot/ostree`, `/home -> var/home`, `/root -> var/roothome`),
   `90-cleanup.sh`.
4. **Lint** — `bootc container lint --fatal-warnings`. An optional `chunkah`
   rechunking stage sits behind `ENABLE_RECHUNKING`.

Order matters for cache: volatile metadata ARGs go after the expensive layers.

## The Justfile

```bash
just build                 # build the image for the selected VARIANT
just build-qcow2           # build a QCOW2 disk image
just build-raw             # build a RAW disk image
just build-iso             # build an installer ISO
just run-vm-qcow2          # boot the image in a VM
just test-unit             # contract + template BATS suites
just lint                  # shellcheck every tracked script
just check                 # Justfile syntax
just validate-brewfiles    # Brewfile syntax check
just validate-flatpaks     # Flatpak preinstall check
tests/qemu/run-e2e.sh --help   # QEMU E2E harness
```

`just --list` has the rest. Check [AGENTS.md](../../../AGENTS.md) for the
commit and validation gates before opening a pull request.

## Pinning on Arch

pacman has no apt-style preferences, so `build/pins.env` is the single
machine-readable pin source: exact `name=ver-rel` for the kernel, NVIDIA, Gems,
and Arch packages relevant to each image. Build scripts install exact
constraints with `pacman -S --needed --noconfirm 'pkg=ver-rel'` and add
`IgnorePkg`/`IgnoreGroup` entries to `/etc/pacman.conf` so `pacman -Syu` cannot
silently drift. Renovate proposes pin updates; CI compares `pacman -Q` against
the pin file (`just check-pins`) and the QEMU E2E harness runs the same
comparison inside each booted guest.

`.github/renovate.json` updates pin values and GitHub Actions SHAs; do not
hand-edit digest pins to get a build through.

## NVIDIA kernel compatibility

Arch's prebuilt `nvidia-open` module is compiled against `core/linux`. It will
**not** load on `server-nvidia`'s `linux-lts` or `workstation-nvidia`'s RC
kernel. Always build the kernel module with `nvidia-open-dkms` in the builder
stage against the pinned kernel headers for that variant, rebuild the initramfs
with those modules, and verify `modinfo -F vermagic nvidia` equals `uname -r`
in the QEMU E2E suite. Never add a compiler toolchain or DKMS to the final
image to "fix" a vermagic mismatch.

## Build-time and rootfs conventions

- `DBPath` is rewritten to `/usr/lib/sysimage/pacman` so `/var` stays writable
  and persistent while the package DB lives on the immutable root.
- `/etc` and `/var` are writable and persistent; `/etc/machine-id` is generated
  on first boot, and SSH host keys are never baked into the image.
- Initramfs: `DRACUT_NO_XATTR=1 dracut --force --no-hostonly --reproducible
  --zstd --kver "$kver" /usr/lib/modules/$kver/initramfs.img`.
- AUR is avoided except for pinned packages unavailable in `core`/`extra`/Gems
  (ZFS LTS), built in an isolated builder stage. The RC kernel is packaged in
  this repository, not taken from AUR.
- No build tools (`base-devel`, `makepkg`, `yay`, `dkms`, `gcc`) in the final
  image; CI checks for leaks.
