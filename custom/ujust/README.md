# ujust (Arch port)

Arch has no `ujust` package. Fluorite ships the upstream
`ublue-os/packages` two-line wrapper adapted for this image:

- `/usr/bin/ujust` (0755) exports `JUST_JUSTFILE=/usr/share/fluorite/justfile`
  and execs `/usr/bin/just "$@"`.
- `/usr/share/fluorite/justfile` imports the recipe files installed from
  `custom/ujust/*.just` into `/usr/share/fluorite/custom/ujust/`.

`install.sh` performs the installation; the Containerfile's shared runtime phase
calls it for all four variants so `ujust --list` works everywhere.
`build/60-server.sh` also calls it for `server` and `server-nvidia`.

## Files

- `ujust` — `/usr/bin/ujust` wrapper
- `justfile` — system justfile that imports the recipe files below
- `install.sh` — installs the wrapper, justfile, and recipes
- `server.just` — `configure-docker`, `configure-firewall`,
  `configure-nvidia-container-toolkit`
- `system.just` — `update`
- `nftables/{ssh-only,docker,closed}.conf` — firewall profiles installed by
  `build/60-server.sh` into `/usr/share/fluorite/nftables/`; `ssh-only` is also
  shipped as `/etc/nftables.conf`

## Recipes

- `ujust configure-docker` — creates the `docker` group if missing, adds the
  invoking user, writes `/etc/docker/daemon.json` with log rotation (and the
  NVIDIA runtime on `server-nvidia`), and enables `docker.socket` and
  `docker.service`. Docker is **not** enabled at build time.
- `ujust configure-firewall <profile>` — validates and installs one of
  `ssh-only` (default), `docker`, or `closed` to `/etc/nftables.conf` and
  enables `nftables.service`. Safe to re-run; existing connections survive.
- `ujust configure-nvidia-container-toolkit` — generates `/etc/cdi/nvidia.yaml`
  and configures the Docker runtime (`server-nvidia` only).
- `ujust update` — calls `uupd` (single update path).

## Writing a recipe

```just
# Update the bootc image through uupd
[group('System')]
update:
    #!/usr/bin/env bash
    set -euo pipefail
    exec sudo uupd
```

- `[group('…')]` puts the recipe in a section of `ujust --list`.
- Use a `#!/usr/bin/env bash` shebang with `set -euo pipefail` for anything past
  one line; keep the body shellcheck-clean.
- Name with a verb prefix: `configure-`, `install-`, `update`.
- Recipes run as the invoking user and escalate with `sudo` only for the steps
  that need root. Ensure `sudo` is installed in the base image.
- No package installation or automatic execution: the image is immutable, and
  an image update never rewrites user configuration or group membership.

## Testing

```bash
shellcheck custom/ujust/*.sh custom/ujust/ujust
just --unstable --fmt --check -f custom/ujust/justfile
for f in custom/ujust/*.just; do just --unstable --fmt --check -f "${f}"; done
```
