# Fluorite QEMU E2E harness

End-to-end validation for the four Fluorite Arch bootc variants
(`server`, `server-nvidia`, `workstation`, `workstation-nvidia`). The harness
turns a built OCI image into a bootable raw disk, boots it under QEMU with
`/dev/kvm` when available (TCG fallback), and runs a check suite over SSH while
capturing the serial console.

**x86_64 only.** aarch64 images are deferred until Gems Arch publishes aarch64
packages — [Gems#23](https://github.com/HuntedRaven7/Gems/issues/23).

## Requirements

Host tools: `podman`, `qemu-system-x86_64`, `qemu-img`, OVMF (`ovmf` on Arch,
`edk2-ovmf` on Fedora, `ovmf` on Ubuntu), `ssh`, `ssh-keygen`, `jq`, GNU
`awk`/`sed`/`sort`. Root or a working rootless Podman with access to
`/dev/kvm` (optional) is required to create the disk image.

`build/pins*.env` must exist at the repository root: the harness compares the
guest's `pacman -Q` output against the merged pin list.

## Usage

```bash
# Single image reference, no update test
tests/qemu/run-e2e.sh -i localhost/server:stable-testing -v server

# Positional form with a second tag for update/rollback testing
tests/qemu/run-e2e.sh ghcr.io/huntedraven7/workstation:stable-testing workstation stable

# Directory of images for all four variants (see below)
tests/qemu/run-e2e.sh --image-dir output/images --variant all --second-tag stable

# Explicit update image and required GPU hardware (self-hosted GPU runner)
tests/qemu/run-e2e.sh -i ghcr.io/huntedraven7/server-nvidia:stable-testing \
    -v server-nvidia --update-image ghcr.io/huntedraven7/server-nvidia:stable \
    --require-gpu

# Use an already-built bootable raw disk
tests/qemu/run-e2e.sh --disk-image output/disk.raw -v workstation

# Print the resolved plan without building or booting
tests/qemu/run-e2e.sh -i localhost/server:stable-testing -v server --dry-run
tests/qemu/run-e2e.sh --help
```

`--image`/`-i` accepts an OCI reference, a `.ref` file containing one
reference, a `.tar` archive (loaded into Podman), or a directory. When given a
directory, the harness looks for, in order:

1. `<dir>/<variant>-<second-tag>.ref` / `<dir>/<variant>.<second-tag>.ref` /
   `.tar` variants (for update testing),
2. `<dir>/<variant>.ref` or `<dir>/<variant>-<suffix>.ref`,
3. `<dir>/<variant>.tar` or `<dir>/<variant>-<suffix>.tar`,
4. `<dir>/<variant>.oci` (OCI layout via `oci-layout:`),
5. `<dir>/<variant>/` (OCI layout via `dir:`).

`--update-image` or the optional `SECOND-TAG` positional argument enables the
update/rollback test. `--second-tag` replaces the tag of the base reference
(e.g. `:stable-testing` → `:stable`); digest-pinned refs require
`--update-image`. The update image must be reachable from inside the guest
(a registry reference, not `localhost/` on the host).

## Disk image creation

Two backends, selected with `--disk-backend`:

- `bootc-install` (default): runs `podman run --privileged --net=host --pid=host
  ... --entrypoint /usr/bin/bootc <image> install to-disk --generic-image
  --via-loopback --wipe --karg=console=ttyS0,115200n8
  --root-ssh-authorized-keys /target/id_ed25519.pub /target/disk.raw` inside a
  container of the image under test. Disk size defaults to `32G` (`--disk-size`).
- `image-builder`: runs the `bootc-image-builder` container with `--type raw
  --bootc-ref <image> --config /config.toml`, using a generated
  `config/image-builder.toml` with the ephemeral root SSH key and serial karg.
  `--rootfs` and `--bib-image` are available for this backend.

The harness generates a fresh ed25519 keypair per run and injects only the
public key into the disk; SSH host keys are checked for absence in the OCI image
before boot.

## VM lifecycle and artifacts

QEMU boots with UEFI (OVMF), `q35`, `virtio-net-pci`, SSH forwarded to
`127.0.0.1:<port>` (default 2222, auto-incremented if busy), and
`-serial file:<workdir>/serial.log`. `-accel kvm` is used when `/dev/kvm` is
writable, otherwise `-accel tcg` with `-cpu max`. Extra QEMU flags can be added
with `--qemu-arg`.

Each variant writes to `tests/qemu/results/<variant>/` (override with
`--output`):

| File | Contents |
|---|---|
| `serial.log` | Guest serial console output |
| `qemu.log`, `qemu.stdout` | QEMU stderr/stdout |
| `checks.log` | Structured `[pass]`/`[FAIL]`/`[warn]` log and diagnostics |
| `bootc-status.json`, `status-*.json` | Captured `bootc status --json` output |
| `disk.raw` | Bootable disk used for this run |
| `id_ed25519`, `id_ed25519.pub` | Ephemeral SSH keypair |

## Check matrix

All variants:

- composefs root mount and fs-verity state (`findmnt`, `lsattr` on ostree content
  files, mount options)
- `bootc status --json` reports a booted deployment
- `pacman -Q` matches the merged `build/pins*.env`
- `uupd --dry-run`, `ujust --list`
- `/etc` and `/var` writable, with marker files persisting across reboot,
  upgrade, and rollback
- `/etc/machine-id` is a generated 32-character hex ID that stays stable
- no baked SSH host keys in the OCI image

`server`: SSH login, `ujust configure-firewall` + `nft list ruleset`,
`ujust configure-docker` + `docker run --rm hello-world`, `zpool version`,
`modprobe zfs`.

`server-nvidia`: all server checks + `nvidia-smi`,
`modinfo -F vermagic nvidia` matches `uname -r`,
`nvidia-ctk cdi generate`, `docker run --rm --gpus all nvidia-smi` (best-effort
without GPU hardware; fatal with `--require-gpu`).

`workstation`: Ly service active and configured for tty2, a test-user session
starts Umbriel (headless Wayland backend) + Quickshell,
`xdg-desktop-portal-umbriel`, `mise --version`, `brew --version` after first-boot
unpack, `ujust install-default-apps`.

`workstation-nvidia`: all workstation checks + `nvidia-smi`, vermagic check,
GPU DRM/modeset in kernel logs (hardware checks best-effort without
`--require-gpu`).

Update/rollback (when a second image/tag is supplied): seed `/etc` and `/var`
markers and record `machine-id` → `uupd --apply` (or `bootc upgrade`, selectable
with `--updater`) after an optional `bootc switch` to the second reference →
reboot and verify persistence + pins → `bootc rollback` → reboot and verify
persistence + pins again. Every reboot is confirmed by a changed
`/proc/sys/kernel/random/boot_id`.

## CI notes

On GitHub-hosted `ubuntu-26.04` x64 runners `/dev/kvm` is generally available;
TCG is a slow fallback, so keep VM RAM/CPU moderate (`--ram`, `--cpus`) and set
explicit job timeouts. GPU hardware checks (`nvidia-smi` returning a GPU and
`docker run --gpus all`) are best-effort on hosted runners and should use
`--require-gpu` on self-hosted GPU hardware. Promotion `main → stable` blocks on
static gates plus QEMU E2E for all four variants.
