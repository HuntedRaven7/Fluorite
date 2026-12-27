# Homebrew

Fluorite consumes `homebrew` and `brew-proxy` directly from the Gems Arch
`[gems]` repository (`https://quinn.tarxz.zip/gems/arch`); there are no
`ghcr.io/ublue-os/brew` OCI layers and no `projectbluefin/common` shared layer.
Nothing is installed at build time: the `[gems]` package ships
`/usr/share/homebrew.tar.zst`, which `brew-setup.service` unpacks on first boot
to `/home/linuxbrew/.linuxbrew`. Because the rootfs layout symlinks
`/home -> var/home`, that prefix lives on persistent `/var/home` and survives
upgrades.

`brew-proxy-setup.service` then replaces `/home/linuxbrew/.linuxbrew/bin/brew`
with a D-Bus dispatch shim and gives `/home/linuxbrew` to the `linuxbrew`
sysusers account. `brew-proxy-fix-ownership.service` repairs ownership if an
update shifts UIDs. Authorized active local users reach the D-Bus-activated
`brew-proxy-daemon.service` through polkit; the image's
`/usr/share/polkit-1/rules.d/55-fluorite-brew-proxy.rules` lets users in
`wheel` run `ujust install-default-apps` without an interactive polkit agent.
Set `NO_BREW_PROXY=1` to bypass the proxy. `uupd` drives automatic brew
updates as the `linuxbrew` user; the homebrew preset's own update/upgrade
timers stay disabled so there is only one updater.

## Files

- `default.Brewfile` — everyday CLI tools
- `development.Brewfile` — opt-in development formulae

Brewfiles are installed into `/usr/share/fluorite/homebrew/` and mirrored to
`/usr/share/ublue-os/homebrew/` for `ujust` recipes.

## Adding one

Write a `.Brewfile` here, then add a `ujust` recipe for it in
`custom/ujust/custom-apps.just` so users install it by name instead of
remembering the path. That directory's README has the recipe shape.

## Format

A Brewfile is a Ruby DSL with three kinds of entry:

```ruby
tap "homebrew/cask"           # add a third-party repository
brew "bat"                    # a formula: a CLI tool
brew "eza"
cask "font-jetbrains-mono"    # a cask: mostly macOS-only; few Linux casks
```

- `tap` comes before anything that needs it.
- `brew` installs formulae.
- `cask` installs macOS-style packages. On Linux only some are available —
  mostly fonts and those that ship a Linux binary.

A repository Brewfile is never evaluated — that would be code execution from a
pull request. `just validate-brewfiles` checks one literally instead, and the
pre-commit hook calls the same script.

## Using them

```bash
brew bundle --file /usr/share/fluorite/homebrew/default.Brewfile
```

or:

```bash
ujust install-default-apps
ujust install-dev-tools
```

`mise` is workstation-only and comes from Arch `extra` (#8), not Homebrew.
