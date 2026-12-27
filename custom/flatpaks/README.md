# Flatpak preinstall

Declarations here are copied into the image at `/usr/share/flatpak/preinstall.d/`
by `build/30-runtime.sh` and consumed **optionally on first boot** by
`preinstall-flatpaks.service`, following Tartaria's pattern. Nothing is
embedded in the image or the ISO: `flatpak preinstall -y` runs once in a
`dbus-run-session`, installs each app from Flathub, then disables and masks
both itself and `enable-flathub-repo.service` so subsequent boots do no work.

**Choice:** enabled on `workstation` and `workstation-nvidia` (there is a
desktop session and `uupd`'s flatpak module is enabled), disabled on `server`
and `server-nvidia` (no desktop, `uupd`'s flatpak module disabled). Server
images still ship the declarations and unit so a local admin can opt in with
`systemctl enable enable-flathub-repo.service preinstall-flatpaks.service`.

## Files

- `default.preinstall` — workstation apps installed on first boot

## Format

An INI file, one section per app:

```ini
[Flatpak Preinstall org.mozilla.Thunderbird]
Branch=stable
```

Keys: `Branch` (default `master`; use `stable`), `Install` (default true),
`IsRuntime` (default false), and `CollectionID` (only for a remote that needs
one).

Two gotchas:

- The parser is GKeyFile. Comments must start with `#`; a `;` line is a syntax
  error, and flatpak discards the entire file when one line is malformed.
- `just validate-flatpaks` checks every section for a non-empty `Branch=` key
  and confirms the app exists on Flathub at that branch. CI runs it too.

## Adding one

Append a section to `default.preinstall`, or add another `.preinstall` file.
Find the ID with `flatpak search`, or on [Flathub](https://flathub.org/).

## First boot

Arch's `flatpak` package ships the trusted Flathub descriptor at
`/usr/share/flatpak/remotes.d/flathub.flatpakrepo` (`Url=` and `GPGKey=`), which
`enable-flathub-repo.service` adds to the system installation before
`preinstall-flatpaks.service` runs. `tests/fixtures/flathub.flatpakrepo` is
the pinned copy used by `build/validate-flatpaks.sh`.

`preinstall-flatpaks.service` needs the network. When it cannot reach Flathub
it retries a few times and eventually installs nothing, so if the first boot
happened before Wi-Fi was configured, reboot once you are online.
