#!/usr/bin/env bash
# Runtime plumbing common to all four Fluorite variants.
#
# Consumes homebrew, brew-proxy and uupd from the Gems Arch [gems] repository,
# with no ghcr.io/ublue-os/brew or ghcr.io/projectbluefin/common OCI layers.
# Configures uupd as the single updater, wires Homebrew first-boot unpack and
# brew-proxy D-Bus/polkit activation for non-root users, installs Brewfiles,
# ujust integration, and the optional Tartaria-style Flatpak first-boot
# preinstall.
#
# Interface:
#   /ctx/build/30-runtime.sh [VARIANT]   (or VARIANT=<variant> in the environment)
#   Variant: server | server-nvidia | workstation | workstation-nvidia
#   Pins:    /ctx/build/pins-runtime.env (falls back to the script's directory)
#   Custom:  /ctx/custom/brew/, /ctx/custom/flatpaks/, /ctx/custom/ujust/
#   System:  /ctx/system_files/usr/bin/ujust, .../usr/share/ublue-os/just/

set -euo pipefail

CTX_DIR="${CTX_DIR:-/ctx}"
PINS_FILE="${CTX_DIR}/build/pins-runtime.env"
if [[ ! -f "${PINS_FILE}" ]]; then
    PINS_FILE="$(dirname "${BASH_SOURCE[0]}")/pins-runtime.env"
fi
if [[ ! -f "${PINS_FILE}" ]]; then
    printf 'ERROR: pins-runtime.env not found\n' >&2
    exit 1
fi

VARIANT="${1:-${VARIANT:-}}"
if [[ -z "${VARIANT}" && -r /usr/lib/fluorite/variant ]]; then
    read -r VARIANT < /usr/lib/fluorite/variant
fi
case "${VARIANT}" in
    server|server-nvidia)
        is_workstation=0
        ;;
    workstation|workstation-nvidia)
        is_workstation=1
        ;;
    *)
        printf 'ERROR: VARIANT must be server, server-nvidia, workstation, or workstation-nvidia (got %q)\n' "${VARIANT}" >&2
        exit 2
        ;;
esac

# pins-runtime.env is machine-readable `pkg=ver-rel`, not shell syntax.
pin_for() {
    awk -F= -v key="$1" '
        /^[[:space:]]*(#|$)/ { next }
        $1 == key { print $2; exit }
    ' "${PINS_FILE}"
}

install_pinned() {
    local pkg pin constraints=()
    for pkg in "$@"; do
        pin="$(pin_for "${pkg}")"
        if [[ -z "${pin}" ]]; then
            printf 'ERROR: no pin for %s in %s\n' "${pkg}" "${PINS_FILE}" >&2
            return 1
        fi
        constraints+=("${pkg}=${pin}")
    done
    pacman -S --needed --noconfirm "${constraints[@]}"
}

echo "::group:: Install pinned runtime packages"

# homebrew, brew-proxy and uupd all resolve from [gems]; the rest come from
# Arch core/extra. --needed keeps this idempotent with 10-packages.sh.
install_pinned \
    homebrew brew-proxy uupd \
    flatpak distrobox fwupd polkit dbus libnotify zstd git curl \
    just jq gum fzf

echo "::endgroup::"

echo "::group:: Configure uupd as the single updater"

# uupd reads /etc/uupd/config.json first and falls back to
# /usr/lib/uupd/config.json. Never bake an /etc override into the image: it
# would block future image-level defaults on upgrades.
mkdir -p /usr/lib/uupd
rm -f /etc/uupd/config.json

if ((is_workstation)); then
    distrobox_disable=false
    flatpak_disable=false
    fwupd_disable=false
else
    # Headless server images have no desktop session for Flatpak or fwupd
    # notifications, and no container workstation for distrobox.
    distrobox_disable=true
    flatpak_disable=true
    fwupd_disable=true
fi

cat > /usr/lib/uupd/config.json <<EOF
{
    "checks": {
        "hardware": {
            "enable": true,
            "bat-min-percent": 20,
            "cpu-max-percent": 50,
            "mem-max-percent": 90,
            "net-max-bytes": 700000
        }
    },
    "modules": {
        "brew": {
            "disable": false
        },
        "distrobox": {
            "disable": ${distrobox_disable}
        },
        "flatpak": {
            "disable": ${flatpak_disable}
        },
        "fwupd": {
            "disable": ${fwupd_disable},
            "binary-path": "/usr/bin/fwupdmgr"
        },
        "system": {
            "disable": false,
            "bootc-binary": "/usr/bin/bootc",
            "notify-staged": false,
            "notify-staged-interval-hours": 6
        }
    }
}
EOF
jq -e . /usr/lib/uupd/config.json >/dev/null

systemctl enable uupd.timer
# No competing updater: bootc's fetch/apply units are masked and the timers
# from the homebrew preset stay off; uupd drives bootc, brew and the rest.
systemctl mask bootc-fetch-apply-updates.service bootc-fetch-apply-updates.timer
systemctl disable brew-update.timer brew-upgrade.timer 2>/dev/null || true

echo "::endgroup::"

echo "::group:: Configure Homebrew first-boot unpack and brew-proxy"

# The rootfs layout phase provides /home -> var/home, so /home/linuxbrew lives
# on persistent /var/home once booted. brew-setup.service unpacks the archive
# shipped by the [gems] homebrew package into that path on first boot, and
# brew-proxy-setup.service then replaces the brew symlink with a D-Bus dispatch
# shim and chowns /home/linuxbrew to the linuxbrew sysusers account. Make the
# mount and unit ordering explicit for both.
mkdir -p /usr/lib/systemd/system/brew-setup.service.d
cat > /usr/lib/systemd/system/brew-setup.service.d/10-var-home.conf <<'EOF'
[Unit]
After=local-fs.target
RequiresMountsFor=/home/linuxbrew
EOF

mkdir -p /usr/lib/systemd/system/brew-proxy-setup.service.d
cat > /usr/lib/systemd/system/brew-proxy-setup.service.d/10-var-home.conf <<'EOF'
[Unit]
After=brew-setup.service
RequiresMountsFor=/home/linuxbrew
EOF

mkdir -p /usr/lib/systemd/system/brew-proxy-fix-ownership.service.d
cat > /usr/lib/systemd/system/brew-proxy-fix-ownership.service.d/10-var-home.conf <<'EOF'
[Unit]
After=brew-setup.service brew-proxy-setup.service
RequiresMountsFor=/home/linuxbrew
EOF

# The homebrew package's update/upgrade units hardcode User=1000 and expect the
# unwrapped brew symlink. brew-proxy replaces that symlink and changes ownership
# to linuxbrew, so point manual invocations at the linuxbrew account.
for unit in brew-update.service brew-upgrade.service; do
    mkdir -p "/usr/lib/systemd/system/${unit}.d"
    cat > "/usr/lib/systemd/system/${unit}.d/10-brew-proxy.conf" <<'EOF'
[Unit]
ConditionPathIsSymbolicLink=
ConditionPathExists=/home/linuxbrew/.linuxbrew/bin/brew
After=brew-setup.service brew-proxy-setup.service
RequiresMountsFor=/home/linuxbrew

[Service]
User=linuxbrew
Group=linuxbrew
EOF
done

# brew-proxy's shipped rules file lacks a .rules suffix and is ignored by
# polkit. Grant active local users in wheel (Arch's admin group) passwordless
# access to the brew-proxy D-Bus actions so `ujust install-default-apps` works
# for a normal user on first boot without an interactive polkit agent.
mkdir -p /usr/share/polkit-1/rules.d
cat > /usr/share/polkit-1/rules.d/55-fluorite-brew-proxy.rules <<'EOF'
polkit.addRule(function(action, subject) {
    if (action.id.indexOf("sh.brew.BrewProxy.") === 0
        && subject.active
        && subject.local
        && (subject.isInGroup("wheel") || subject.isInGroup("brewadmin") || subject.isInGroup("linuxbrew"))) {
        return polkit.Result.YES;
    }
});
EOF

# D-Bus system activation of brew-proxy-daemon.service needs both the bus and
# polkitd running; brew-proxy's own preset enables the setup/ownership units.
systemctl enable dbus.service polkit.service
systemctl enable brew-setup.service brew-proxy-setup.service brew-proxy-fix-ownership.service

echo "::endgroup::"

echo "::group:: Install Brewfiles and ujust integration"

mkdir -p /usr/share/fluorite/homebrew /usr/share/ublue-os/homebrew
for brewfile in "${CTX_DIR}"/custom/brew/*.Brewfile; do
    [[ -f "${brewfile}" ]] || continue
    install -m0644 "${brewfile}" /usr/share/fluorite/homebrew/
    install -m0644 "${brewfile}" /usr/share/ublue-os/homebrew/
done

# ujust wrapper and image justfile are owned by the server/workstation phase;
# copy them only when present so this phase stays independent of that ordering.
if [[ -f "${CTX_DIR}/system_files/usr/bin/ujust" ]]; then
    install -Dm0755 "${CTX_DIR}/system_files/usr/bin/ujust" /usr/bin/ujust
fi
if [[ -d "${CTX_DIR}/system_files/usr/share/ublue-os/just" ]]; then
    mkdir -p /usr/share/ublue-os/just
    cp -a "${CTX_DIR}/system_files/usr/share/ublue-os/just/." /usr/share/ublue-os/just/
fi

# Merge custom ujust recipes deterministically, as the overlay phase does.
mkdir -p /usr/share/ublue-os/just
: >/usr/share/ublue-os/just/60-custom.just
if [[ -d "${CTX_DIR}/custom/ujust" ]]; then
    mapfile -t recipes < <(find "${CTX_DIR}/custom/ujust" -type f -iname '*.just' | LC_ALL=C sort)
    for recipe in "${recipes[@]}"; do
        cat "${recipe}" >>/usr/share/ublue-os/just/60-custom.just
        printf '\n' >>/usr/share/ublue-os/just/60-custom.just
    done
fi

echo "::endgroup::"

echo "::group:: Configure optional Flatpak first-boot preinstall"

# Tartaria-style optional /usr/share/flatpak/preinstall.d pattern: the unit
# reads the declarations once, then disables and masks itself. Arch's flatpak
# package ships /usr/share/flatpak/remotes.d/flathub.flatpakrepo as the pinned
# trust root, so no remote descriptor needs to be fetched at build time.
# Workstation images opt in; server images keep the data and unit available but
# do not enable them (matching uupd's flatpak module being disabled above).
mkdir -p /usr/share/flatpak/preinstall.d
for preinstall in "${CTX_DIR}"/custom/flatpaks/*.preinstall; do
    [[ -f "${preinstall}" ]] || continue
    install -m0644 "${preinstall}" /usr/share/flatpak/preinstall.d/
done

cat > /usr/lib/systemd/system/enable-flathub-repo.service <<'EOF'
[Unit]
Description=Setup Flathub system repository
Before=flatpak-system-helper.service
ConditionPathExists=/usr/bin/flatpak

[Service]
Type=oneshot
ExecStart=/usr/bin/flatpak remote-add --if-not-exists flathub /usr/share/flatpak/remotes.d/flathub.flatpakrepo
ExecStart=/usr/bin/systemctl disable %n
ExecStart=/usr/bin/systemctl mask %n
RemainAfterExit=false

[Install]
WantedBy=multi-user.target
EOF

cat > /usr/lib/systemd/system/preinstall-flatpaks.service <<'EOF'
[Unit]
Description=Preinstall system Flatpaks on first boot
After=network-online.target enable-flathub-repo.service
Wants=network-online.target enable-flathub-repo.service
ConditionPathExists=/usr/bin/flatpak
ConditionKernelCommandLine=!rd.live.image
Documentation=man:flatpak-preinstall(1)
StartLimitIntervalSec=300
StartLimitBurst=5

[Service]
Type=oneshot
ExecStart=/usr/bin/dbus-run-session -- /usr/bin/flatpak preinstall -y
ExecStart=/usr/bin/systemctl disable %n
ExecStart=/usr/bin/systemctl mask %n
RemainAfterExit=true
Restart=on-failure
RestartSec=30

[Install]
WantedBy=multi-user.target
EOF

if ((is_workstation)); then
    systemctl enable enable-flathub-repo.service preinstall-flatpaks.service
else
    systemctl disable enable-flathub-repo.service preinstall-flatpaks.service 2>/dev/null || true
fi

echo "::endgroup::"

echo "Runtime plumbing complete (${VARIANT})!"
