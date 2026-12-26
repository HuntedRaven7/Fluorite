#!/usr/bin/env bash
# Checks for the Fluorite workstation variant (also invoked by workstation-nvidia).
# Umbriel/Quickshell are smoke-tested in a headless Wayland session as a test user:
# hosted CI has no physical console to type into Ly's tty2 login prompt.
set -euo pipefail
export SHELLOPTS
# shellcheck source=tests/qemu/guest/common.sh
source /tmp/fluorite-e2e/common.sh

# SC2016: single-quoted awk program is evaluated by the guest's bash -c, not here.
# shellcheck disable=SC2016
e2e_check "Ly display manager service is active" bash -c '
    systemctl --no-legend --all list-units --type=service | awk '\''$1 ~ /^ly(@tty2)?\.service$/ && $3 == "active" { found=1 } END { exit !found }'\''
    pgrep -x ly >/dev/null
'
# shellcheck disable=SC2016
e2e_check "Ly is configured for tty2" bash -c '
    systemctl cat ly.service ly@tty2.service 2>/dev/null | grep -q "tty2"
'

cat >/tmp/fluorite-e2e/session-smoke.sh <<'SESSION'
#!/usr/bin/env bash
set -euo pipefail
username="$1"
launcher=$(command -v start-umbriel || command -v umbriel)
nohup "${launcher}" >/tmp/fluorite-e2e-umbriel.log 2>&1 &
nohup quickshell >/tmp/fluorite-e2e-quickshell.log 2>&1 &
sleep 5
pgrep -u "${username}" -f 'umbriel' >/dev/null
pgrep -u "${username}" -x quickshell >/dev/null
SESSION
chmod 755 /tmp/fluorite-e2e/session-smoke.sh

# SC2016: single-quoted remote script is executed on the guest via bash -c;
# ${username}, ${uid}, and ${home} expand inside the VM, not on the host.
# shellcheck disable=SC2016
e2e_check "test user can start an Umbriel + Quickshell session" bash -c '
    set -euo pipefail
    username=fluorite-e2e
    if ! id -u "${username}" >/dev/null 2>&1; then
        useradd -m -s /bin/bash -G wheel,video,input,audio,seat "${username}"
    fi
    uid=$(id -u "${username}")
    home=$(getent passwd "${username}" | cut -d: -f6)
    install -d -m 700 -o "${username}" -g "${username}" "${home}/.ssh" "/run/user/${uid}"
    cp /root/.ssh/authorized_keys "${home}/.ssh/authorized_keys"
    chown "${username}:${username}" "${home}/.ssh/authorized_keys"
    echo "${username}:fluorite-e2e" | chpasswd
    # Headless Wayland backend avoids requiring a physical display on CI.
    sudo -u "${username}" env \
        XDG_RUNTIME_DIR="/run/user/${uid}" \
        HOME="${home}" \
        WLR_BACKENDS=headless \
        LIBGL_ALWAYS_SOFTWARE=1 \
        bash /tmp/fluorite-e2e/session-smoke.sh "${username}"
'
# shellcheck disable=SC2016
e2e_check "xdg-desktop-portal-umbriel is installed" bash -c '
    pacman -Q xdg-desktop-portal-umbriel >/dev/null
    command -v xdg-desktop-portal-umbriel >/dev/null || [[ -x /usr/libexec/xdg-desktop-portal-umbriel ]]
'
e2e_check "mise --version succeeds" bash -c '
    timeout 60 mise --version
'
# SC2016: single-quoted remote script is executed on the guest via bash -c;
# ${SECONDS} expands inside the VM's bash, not this local script.
# shellcheck disable=SC2016
e2e_check "brew --version works after first-boot unpack" bash -c '
    e2e_wait_for() {
        local start=${SECONDS}
        while ((SECONDS - start < 240)); do
            if command -v brew >/dev/null 2>&1 && brew --version >/dev/null 2>&1; then
                return 0
            fi
            if [[ -x /home/linuxbrew/.linuxbrew/bin/brew ]] && /home/linuxbrew/.linuxbrew/bin/brew --version >/dev/null 2>&1; then
                return 0
            fi
            sleep 3
        done
        return 1
    }
    e2e_wait_for || { echo "brew did not appear after first-boot unpack" >&2; exit 1; }
    brew --version || /home/linuxbrew/.linuxbrew/bin/brew --version
'
# shellcheck disable=SC2016
e2e_check "ujust install-default-apps succeeds" bash -c '
    timeout 600 ujust install-default-apps
'

e2e_finish
