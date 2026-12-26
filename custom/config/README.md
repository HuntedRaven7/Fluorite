# custom/config

Per-user configuration, seeded into the `~/.config/` of every new user.

Files here are copied to `/etc/skel/.config/` at build time, so accounts created
after the build start with them. Existing users are left alone: rewriting a home
directory on every boot would discard their edits, so updating a user who
already exists is the `ujust install-config` command, never an automatic login
hook.

This is the last step in `build/10-overlay.sh`'s overlay order
(`common/shared`, `ublue-os/brew`, `custom/files`, then this one), so a file here
also wins over an inherited one — including the `/etc/skel/.config/` files that
Common ships. Overriding that way is intended.

`custom/files/` is the seam for system payloads outside `~/.config/`. The
`customize` skill decides which seam a given file belongs in.

## Workstation seeds

The `umbriel/`, `quickshell/`, and `mise/` subtrees hold the Fluorite
workstation defaults (Umbriel compositor config with Quickshell autostart, a
minimal Quickshell panel, and user-level mise config). `build/50-workstation.sh`
installs canonical copies under `/usr/share/fluorite/` and into
`/etc/skel/.config/` only for `workstation*` variants; system-level
configuration (`/etc/ly/config.ini`, `/etc/mise/config.toml`,
`/etc/profile.d/mise.sh`) is written by that script as well.

`environment.d/10-example.conf` is the shipped example: inert as written, and
safe to replace.
