#!/usr/bin/env bash
# Phase 00: base pacman setup for an immutable Arch bootc root.
#
# - validates VARIANT
# - initializes/populates the pacman keyring and trusts the Gems Arch signing key
# - relocates the pacman DB, package cache, and log under /usr/lib/sysimage
# - adds the signed [gems] repository and verifies bootc/bootupd/uupd resolve there
set -euo pipefail

GEMS_KEY="652ACCB51DC2BF37158B7E350ECBDB17AEE9F8E7"
GEMS_KEY_URL="https://quinn.tarxz.zip/gems/repo.gpg.asc"
GEMS_SERVER="https://quinn.tarxz.zip/gems/arch"
SYSIMAGE="/usr/lib/sysimage/pacman"
PACMAN_CONF="/etc/pacman.conf"

case "${VARIANT:-server}" in
    server|server-nvidia|workstation|workstation-nvidia) ;;
    *)
        echo "ERROR: VARIANT must be server, server-nvidia, workstation, or workstation-nvidia (got '${VARIANT:-}')" >&2
        exit 1
        ;;
esac

pacman-key --init
pacman-key --populate archlinux

# Trust the Gems Arch signing key (idempotent: lsign once).
if ! pacman-key --list-keys "${GEMS_KEY}" >/dev/null 2>&1; then
    tmp_key="$(mktemp)"
    trap 'rm -f "${tmp_key}"' EXIT
    curl --fail --location --retry 3 --silent --show-error "${GEMS_KEY_URL}" -o "${tmp_key}"
    pacman-key --add "${tmp_key}"
    pacman-key --lsign-key "${GEMS_KEY}"
    rm -f "${tmp_key}"
    trap - EXIT
fi
fingerprint="$(gpg --homedir /etc/pacman.d/gnupg --list-keys --with-colons "${GEMS_KEY}" \
    | awk -F: '$1 == "fpr" { print $10; exit }')"
if [[ "${fingerprint}" != "${GEMS_KEY}" ]]; then
    echo "ERROR: Gems Arch key fingerprint mismatch: expected ${GEMS_KEY}, got ${fingerprint}" >&2
    exit 1
fi

# Move pacman state into /usr (read-only composefs root) and leave compatibility
# symlinks behind for tools that reference the traditional /var paths.
mkdir -p "${SYSIMAGE}/cache/pkg" "${SYSIMAGE}/log"
if [[ -L /var/lib/pacman ]]; then
    :
elif [[ -d /var/lib/pacman ]]; then
    cp -a /var/lib/pacman/. "${SYSIMAGE}/"
    rm -rf /var/lib/pacman
    ln -s "${SYSIMAGE}" /var/lib/pacman
fi
if [[ -L /var/cache/pacman/pkg ]]; then
    :
elif [[ -d /var/cache/pacman/pkg ]]; then
    cp -a /var/cache/pacman/pkg/. "${SYSIMAGE}/cache/pkg/"
    rm -rf /var/cache/pacman/pkg
    ln -s "${SYSIMAGE}/cache/pkg" /var/cache/pacman/pkg
fi
if [[ -L /var/log/pacman.log ]]; then
    :
elif [[ -f /var/log/pacman.log ]]; then
    mv /var/log/pacman.log "${SYSIMAGE}/log/pacman.log"
    ln -s "${SYSIMAGE}/log/pacman.log" /var/log/pacman.log
fi

# Rewrite the [options] paths in place; also drop DownloadUser so root builds
# can write the relocated cache. Idempotent on repeated runs.
awk -v sysimage="${SYSIMAGE}" '
    /^[[:space:]]*\[/ { in_options = ($0 ~ /^[[:space:]]*\[options\]/) }
    in_options && /^[[:space:]]*#?[[:space:]]*(DBPath|CacheDir|LogFile|DownloadUser)[[:space:]]*=/ { next }
    { print }
    /^[[:space:]]*\[options\]/ {
        print "DBPath = " sysimage
        print "CacheDir = " sysimage "/cache/pkg"
        print "LogFile = " sysimage "/log/pacman.log"
    }
' "${PACMAN_CONF}" > "${PACMAN_CONF}.tmp"
mv "${PACMAN_CONF}.tmp" "${PACMAN_CONF}"

if ! grep -qE '^[[:space:]]*\[gems\]' "${PACMAN_CONF}"; then
    cat >> "${PACMAN_CONF}" <<EOF

[gems]
SigLevel = Required DatabaseOptional
Server = ${GEMS_SERVER}
EOF
fi

pacman -Sy --noconfirm

for pkg in bootc bootupd uupd; do
    repo="$(pacman -Si "${pkg}" | awk -F': *' '/^Repository/ { print $2; exit }')"
    if [[ "${repo}" != "gems" ]]; then
        echo "ERROR: ${pkg} must resolve from [gems], got '${repo}'" >&2
        exit 1
    fi
done

echo "==> Phase 00 complete: pacman sysimage at ${SYSIMAGE}, [gems] trusted"
