# vim: set ft=make :
####################
### server.just
####################
## Headless server recipes. Every recipe is idempotent and safe to re-run after
## an image update; all of them run as the invoking user and escalate with sudo.

# Enable Docker, add the invoking user to the docker group, and write daemon.json
[group('Server')]
configure-docker:
    #!/usr/bin/env bash
    set -euo pipefail

    if ! command -v docker >/dev/null 2>&1; then
        echo "ERROR: docker is not installed in this image" >&2
        exit 1
    fi

    current_user="$(id -un)"
    if ! getent group docker >/dev/null; then
        echo "Creating the docker group"
        sudo groupadd --system docker
    fi

    # Compare whole group names so docker-users does not count as docker.
    read -r -a user_groups <<<"$(id -nG "${current_user}")"
    in_group=0
    for group in "${user_groups[@]}"; do
        if [[ "${group}" == "docker" ]]; then
            in_group=1
            break
        fi
    done
    if ((in_group == 0)); then
        sudo usermod --append --groups docker "${current_user}"
        echo "Added ${current_user} to the docker group (log out and back in)."
    else
        echo "${current_user} is already in the docker group"
    fi

    sudo install -d -m 0755 /etc/docker

    daemon_tmp="$(mktemp)"
    trap 'rm -f "${daemon_tmp}"' EXIT
    cat >"${daemon_tmp}" <<'JSON'
    {
      "log-driver": "json-file",
      "log-opts": {
        "max-size": "10m",
        "max-file": "3"
      }
    }
    JSON

    restart_docker=0
    if ! sudo cmp -s "${daemon_tmp}" /etc/docker/daemon.json; then
        sudo install -m 0644 "${daemon_tmp}" /etc/docker/daemon.json
        restart_docker=1
    fi

    # server-nvidia only: nvidia-ctk adds the NVIDIA CDI runtime to daemon.json.
    if command -v nvidia-ctk >/dev/null 2>&1; then
        if ! sudo jq -e '.runtimes.nvidia // empty' /etc/docker/daemon.json >/dev/null 2>&1; then
            sudo nvidia-ctk runtime configure --runtime=docker
            restart_docker=1
        fi
    fi

    sudo systemctl enable --now docker.socket docker.service
    if ((restart_docker == 1)); then
        sudo systemctl restart docker.service
    fi

    echo "Docker is configured and enabled."

# Apply an nftables firewall profile (ssh-only, docker, closed)
[group('Server')]
configure-firewall profile="ssh-only":
    #!/usr/bin/env bash
    set -euo pipefail

    case "{{ profile }}" in
        ssh-only|docker|closed) ;;
        *)
            echo "ERROR: unknown firewall profile '{{ profile }}' (expected: ssh-only, docker, closed)" >&2
            exit 1
            ;;
    esac

    profile_file="/usr/share/fluorite/nftables/{{ profile }}.conf"
    if [[ ! -r "${profile_file}" ]]; then
        echo "ERROR: firewall profile '${profile_file}' is missing" >&2
        exit 1
    fi

    sudo nft -c -f "${profile_file}"

    reload=0
    if ! sudo cmp -s "${profile_file}" /etc/nftables.conf; then
        sudo install -m 0644 "${profile_file}" /etc/nftables.conf
        reload=1
    fi

    sudo systemctl enable --now nftables.service
    if ((reload == 1)); then
        sudo nft -f /etc/nftables.conf
    fi

    echo "Firewall profile '{{ profile }}' is active."

# Generate the NVIDIA CDI spec and configure Docker (server-nvidia only)
[group('Server')]
configure-nvidia-container-toolkit:
    #!/usr/bin/env bash
    set -euo pipefail

    if ! command -v nvidia-ctk >/dev/null 2>&1; then
        echo "ERROR: nvidia-ctk not found — this recipe is for server-nvidia images only" >&2
        exit 1
    fi

    sudo install -d -m 0755 /etc/cdi
    sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml
    sudo nvidia-ctk runtime configure --runtime=docker

    if sudo systemctl is-active --quiet docker.service; then
        sudo systemctl restart docker.service
    fi

    echo "NVIDIA Container Toolkit configured (/etc/cdi/nvidia.yaml)."
