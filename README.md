# Fluorite

Fluorite is a family of four **Arch Linux `bootc`** operating system images
(x86_64), built from `archlinux:latest` with standard ostree-backed composefs
and a read-only `/usr`. `uupd` is the single updater; `bootc`'s own fetch/apply
timer is masked.

> Be the one who moves, not the one who is moved.

## Image matrix

All images are published under the short names
`ghcr.io/huntedraven7/<variant>:<stream>`:

| Variant | Kernel | Desktop | NVIDIA |
|---|---|---|---|
| `server` | pinned `linux-lts` + ZFS options | text console | no |
| `server-nvidia` | pinned `linux-lts` + ZFS options | text console | yes (DKMS modules + CDI) |
| `workstation` | pinned RC kernel built in this repo | Ly → Umbriel → Quickshell, `mise` | no |
| `workstation-nvidia` | pinned RC kernel built in this repo | Ly → Umbriel → Quickshell, `mise` | yes (DKMS modules + CDI) |

## What's included

- **bootc / composefs** — `/usr/lib/ostree/prepare-root.conf` enables standard
  ostree-backed composefs (sealed composefs-native UKI and Secure Boot are a
  later phase).
- **Gems Arch packages** — signed `[gems]` repository at
  `https://quinn.tarxz.zip/gems/arch` supplies `bootc`, `bootupd`, `uupd`,
  `homebrew`, and `brew-proxy`. No upstream common or Brew OCI layers are used.
- **Everything pinned** — `build/pins.env` (plus `build/pins-*.env`) drives exact
  `pkg=ver-rel` installs, `IgnorePkg` in `/etc/pacman.conf`, and the resolved
  pin list shipped in `/usr/lib/fluorite/pins.env`.
- **No AUR or build tools in the final image** — the RC kernel, ZFS LTS module,
  and NVIDIA DKMS modules are compiled in isolated builder stages; only compiled
  artifacts reach the final root.
- **Updates** — `uupd.timer` (single updater); `bootc-fetch-apply-updates.timer`
  is masked.

## Quick start

```bash
just build server                     # build one variant (tag: stable)
just build workstation-nvidia stable-testing
just build-all stable-testing         # build all four variants
just check                            # Justfile syntax
just lint                             # shellcheck + hadolint
just test-unit                        # contract + template tests
just test-contract                    # contract tests only
just validate-brewfiles               # check Brewfiles
```

The three identity literals checked by `tests/contract/identity_test.bats` are
`ARG IMAGE_NAME="fluorite"` (and `# Name: fluorite`) in `Containerfile`,
`IMAGE_NAME` in `Justfile`, and `repositoryID` in `artifacthub-repo.yml`.

## Customize

- **System packages and pins** — `build/10-packages.sh`, `build/pins.env`, and
  [`build/README.md`](build/README.md) (phase order, pinning policy, Gems setup).
- **Kernel, NVIDIA, desktop, server** — the numbered phase scripts in `build/`
  and the isolated builder stages in `Containerfile`.
- **CLI tools** — `custom/brew/` (Homebrew from `[gems]`).
- **GUI apps** — `custom/flatpaks/`.
- **Commands** — `custom/ujust/`.

## Releases

| Branch   | Image tag         | Audience                       |
| -------- | ----------------- | ------------------------------ |
| `main`   | `:stable-testing` | Testers and release candidates |
| `stable` | `:stable`         | Production                     |

`main` publishes `:stable-testing`. `stable` never rebuilds: promotion
(`main` → `stable`) goes through an auto-opened squash PR that promotes the exact
digest `main` already built, and verifies its cosign signature first. `stable`
takes no direct commits; a hotfix lands on `main` and is promoted.

## Image signing

Images are signed with keyless OIDC via Cosign and GitHub Actions.

```bash
cosign verify \
  --certificate-identity-regexp="https://github.com/HuntedRaven7/Fluorite/.github/workflows/" \
  --certificate-oidc-issuer="https://token.actions.githubusercontent.com" \
  ghcr.io/huntedraven7/server:stable
```

## Using an image

```bash
sudo bootc switch --transport registry ghcr.io/huntedraven7/server:stable-testing
sudo systemctl reboot
```

## Local testing

```bash
just build-qcow2 server      # convert to a QCOW2 disk image
just run-vm-qcow2 server     # boot it in a VM
just build-iso server        # build an installer ISO
```

## Community and references

- [Arch Linux](https://archlinux.org/)
- [bootc](https://bootc.dev/)
- [Gems Arch repository](https://github.com/HuntedRaven7/Gems)
- [bootc discussions](https://github.com/bootc-dev/bootc/discussions)

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).
