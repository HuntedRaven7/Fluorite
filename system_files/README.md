# Static system overlays

Rootfs-shaped static overlays staged in the Containerfile `ctx` stage under
`/ctx/system_files`. `build/80-finalize.sh` installs the files listed below
into the system root; other phases read `/ctx/system_files` selectively (for
example `30-runtime.sh` reads `usr/bin/ujust` and
`usr/share/ublue-os/just`). Paths here map directly to their location inside
the image.

Kept deliberately minimal and non-conflicting with `custom/config/` (owned by
#8) and with package-provided configuration:

| Path | Purpose |
|---|---|
| `usr/lib/ostree/prepare-root.conf` | Standard ostree-backed composefs (`enabled = true`); also written idempotently by `build/80-finalize.sh`. |
| `usr/lib/tmpfiles.d/50-fluorite-base-dirs.conf` | Recreates `/var/home`, `/var/roothome`, `/var/opt`, `/var/srv`, `/var/mnt`, `/var/usrlocal`, `/var/tmp`, `/run/media` and `/var/run -> ../run` at boot, since the image ships an empty `/var`. |
| `usr/lib/NetworkManager/conf.d/10-fluorite-keyfile.conf` | Keeps NetworkManager on the keyfile plugin; `build/80-finalize.sh` only installs a systemd-networkd DHCP fallback when NetworkManager is absent. |

Per-machine state (machine ID, SSH host keys, systemd secrets), generated caches
and sysusers.d entries are intentionally not stored here; they are created or
sanitized by `build/80-finalize.sh` and `build/90-cleanup.sh`.
