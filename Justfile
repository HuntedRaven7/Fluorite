export IMAGE_NAME := env("IMAGE_NAME", "fluorite")
export DEFAULT_TAG := env("DEFAULT_TAG", "stable")
export DEFAULT_VARIANT := env("DEFAULT_VARIANT", "server")
export VARIANTS := "server server-nvidia workstation workstation-nvidia"
export LOCAL_REGISTRY := env("LOCAL_REGISTRY", "localhost/")
export PODMAN := env("PODMAN", "podman")
export REPO_ORG := env("GITHUB_REPOSITORY_OWNER", "huntedraven7")
export bib_image := env("BIB_IMAGE", "ghcr.io/osbuild/bootc-image-builder:latest@sha256:734549504a6dc493518a4f7441fcd61b86ac8289be6eba75e791431027d467b7")
export qemu_image := env("QEMU_IMAGE", "ghcr.io/qemus/qemu:7.50@sha256:e7f6fda52503a546fd649670ba46e4bc23dc6dcef275bc3fac48877fbbc430df")
export vm_ram := env("VM_RAM", "8192")
export vm_cpus := env("VM_CPUS", "4")

alias build-vm := build-qcow2
alias rebuild-vm := rebuild-qcow2
alias run-vm := run-vm-qcow2

[private]
default:
    @just --list

# Rewrite every justfile in place, or report drift instead when passed --check.
# `check` and `fix` both call this so the file set has one definition.
[private]
_format-justfiles $mode="":
    #!/usr/bin/bash
    set -euo pipefail
    echo "Checking syntax: Justfile"
    just --unstable --fmt {{ mode }} -f Justfile
    while IFS= read -r -d '' file; do
        echo "Checking syntax: ${file}"
        just --unstable --fmt {{ mode }} -f "${file}"
    done < <(find . -type f -name '*.just' -print0)

# Check Just Syntax
[group('Just')]
check:
    just _format-justfiles "--check"

# Run the contract suite: interfaces the image must satisfy. A fork keeps these.
[group('Just')]
test-contract:
    #!/usr/bin/bash
    set -euo pipefail
    just _bats tests/contract

# Run the template suite: this repository's build wiring. A fork may delete this.
[group('Just')]
test-template:
    #!/usr/bin/bash
    set -euo pipefail
    just _bats tests/template

# Run every unit test (contract + template). CI calls this.
[group('Just')]
test-unit:
    #!/usr/bin/bash
    set -euo pipefail
    just _bats tests

# Single definition of how the suite runs: discover every *_test.bats under the
# given directory, so a fork can add or remove files without editing this file.
[private]
_bats $dir:
    #!/usr/bin/bash
    set -euo pipefail
    if ! command -v bats &>/dev/null; then
        echo "bats not found — install with: sudo pacman -S bats  OR  npm install -g bats"
        exit 1
    fi
    mapfile -t files < <(find "{{ dir }}" -type f -name '*_test.bats' | sort)
    if [[ ${#files[@]} -eq 0 ]]; then
        echo "No *_test.bats files found under {{ dir }}" >&2
        exit 1
    fi
    echo "Running ${#files[@]} test files..."
    bats --print-output-on-failure "${files[@]}"

# Validate Brewfiles without evaluating them as Ruby.
[group('Just')]
validate-brewfiles:
    #!/usr/bin/bash
    set -euo pipefail
    bash build/validate-brewfiles.sh

# Validate flatpak preinstall files against flathub (Branch= key + app existence)
[group('Just')]
validate-flatpaks:
    #!/usr/bin/bash
    set -euo pipefail
    bash build/validate-flatpaks.sh

# Fix Just Syntax
[group('Just')]
fix:
    just _format-justfiles

# Clean Repo
[group('Utility')]
clean:
    #!/usr/bin/bash
    set -euo pipefail
    find . -maxdepth 1 -name '*_build*' -prune -exec rm -rf {} +
    rm -rf output/ sbom-current/

# Sudo Clean Repo
[group('Utility')]
[private]
sudo-clean:
    just sudoif just clean

# sudoif bash function
[group('Utility')]
[positional-arguments]
[private]
sudoif command *args:
    #!/usr/bin/bash
    function sudoif(){
        local sudo_bin
        sudo_bin="$(command -v sudo || true)"
        if [[ "${UID}" -eq 0 ]]; then
            "$@"
        elif [[ -n "${sudo_bin}" && -n "${SSH_ASKPASS:-}" ]] && [[ -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" ]]; then
            "${sudo_bin}" --askpass "$@" || exit 1
        elif [[ -n "${sudo_bin}" ]]; then
            "${sudo_bin}" "$@" || exit 1
        else
            exit 1
        fi
    }
    sudoif "$@"

# Build one Arch bootc variant with Podman.
#
# Arguments:
#   $variant - server | server-nvidia | workstation | workstation-nvidia
#   $tag     - image stream/tag (default: $DEFAULT_TAG)
#
# Publishes locally as localhost/<variant>:<tag>; CI pushes the short variant
# name under ghcr.io/huntedraven7/<variant>:<stream>.
#
# Example: just build workstation-nvidia stable-testing

# Build the container image for a variant
[group('Image')]
build $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG:
    #!/usr/bin/env bash
    set -euo pipefail

    case "${variant}" in
        server|server-nvidia|workstation|workstation-nvidia) ;;
        *)
            echo "ERROR: unknown variant '${variant}' (expected: ${VARIANTS})" >&2
            exit 1
            ;;
    esac

    # Repository owner from Actions, overridden by IMAGE_VENDOR for local builds.
    image_vendor="${IMAGE_VENDOR:-${GITHUB_REPOSITORY_OWNER:-huntedraven7}}"
    image_name="${variant}"
    target_image="${LOCAL_REGISTRY}${image_name}"
    ver="${tag}.$(date +%Y%m%d)"

    # Avoid tag collisions when rebuilding on the same day.
    if command -v skopeo &>/dev/null; then
        repotags=$(mktemp -t repotags.XXXXXXXX.json) || { echo "ERROR: mktemp failed to create tag-list temp file"; exit 1; }
        trap 'rm -f "${repotags}"' EXIT
        skopeo list-tags "docker://ghcr.io/${image_vendor}/${image_name}" >"${repotags}" 2>/dev/null \
            || echo '{"Tags":[]}' >"${repotags}"
        if [[ $(jq "any(.Tags[]; contains(\"${ver}\"))" "${repotags}") == "true" ]]; then
            POINT=1
            while [[ $(jq "any(.Tags[]; contains(\"${ver}.${POINT}\"))" "${repotags}") == "true" ]]; do
                ((POINT++))
            done
            ver="${ver}.${POINT}"
            echo "Tag collision detected; using version ${ver}"
        fi
    fi

    BUILD_ARGS=(
        --build-arg "VARIANT=${variant}"
        --build-arg "IMAGE_NAME=${image_name}"
        --build-arg "IMAGE_VENDOR=${image_vendor}"
        --build-arg "BASE_IMAGE_NAME=archlinux"
        --build-arg "VERSION=${ver}"
        --build-arg "IMAGE_CREATED=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    )
    if [[ -z "$(git status -s)" ]]; then
        BUILD_ARGS+=(--build-arg "SHA_HEAD_SHORT=$(git rev-parse --short HEAD)")
    fi

    # Forward explicit metadata overrides to the Containerfile.
    for metadata_arg in IMAGE_DESC IMAGE_LOGO_URL IMAGE_KEYWORDS IMAGE_REF; do
        if [[ -n "${!metadata_arg:-}" ]]; then
            BUILD_ARGS+=(--build-arg "${metadata_arg}=${!metadata_arg}")
        fi
    done

    # Registry layer cache: local builds stay read-only, CI sets
    # REGISTRY_CACHE_WRITE=1 for candidate builds.
    CACHE_ARGS=()
    cache_ref="ghcr.io/${image_vendor}/${image_name}"
    if command -v skopeo &>/dev/null && skopeo list-tags "docker://${cache_ref}" >/dev/null 2>&1; then
        CACHE_ARGS+=(--cache-from "${cache_ref}")
        if [[ "${REGISTRY_CACHE_WRITE:-0}" == "1" ]]; then
            CACHE_ARGS+=(--cache-to "${cache_ref}")
        fi
    fi

    ${PODMAN} build \
        "${BUILD_ARGS[@]}" \
        "${CACHE_ARGS[@]}" \
        --pull=newer \
        --tag "${target_image}:${tag}" \
        .

# Build all four variants for a stream
[group('Image')]
build-all $tag=DEFAULT_TAG:
    #!/usr/bin/env bash
    set -euo pipefail
    for variant in ${VARIANTS}; do
        echo "==> Building ${variant}:${tag}"
        just build "${variant}" "${tag}"
    done

# Tag images with the generated alias tags
# Separate tagging from pushing so release workflows can tag many streams at once.
[group('Image')]
tag-images $variant="" $default_tag="" $tags="":
    #!/usr/bin/bash
    set -eou pipefail

    if [[ -z "${variant}" || -z "${default_tag}" || -z "${tags}" ]]; then
        echo "Usage: just tag-images <variant> <default_tag> <tags>"
        exit 1
    fi

    IMAGE=$(${PODMAN} inspect "localhost/${variant}:${default_tag}" | jq -r '.[].Id')
    ${PODMAN} untag "localhost/${variant}:${default_tag}"

    for tag in ${tags}; do
        ${PODMAN} tag "${IMAGE}" "localhost/${variant}:${tag}"
    done

    # Re-apply default tag so local operations can still find it
    ${PODMAN} tag "${IMAGE}" "localhost/${variant}:${default_tag}"

    echo "Tagged ${variant} with: ${tags}"

# Write a locally built image's SBOM as SPDX-JSON to <out>/<variant>.sbom.json.
[group('Image')]
sbom $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG $out="sbom-current":
    #!/usr/bin/bash
    set -euo pipefail

    syft="${SYFT:-syft}"
    ref="localhost/${variant}:${tag}"
    file="${out}/${variant}.sbom.json"
    mkdir -p "${out}"

    mnt="$(${PODMAN} image mount "${ref}")"
    trap '${PODMAN} image unmount "${ref}" >/dev/null' EXIT

    "${syft}" "dir:${mnt}" \
        --source-name "${variant}" \
        --source-version "${tag}" \
        --parallelism 1 \
        -o "spdx-json=${file}"

    echo "SBOM: ${file}, $(wc -c <"${file}") bytes"

# Make the locally built image visible to rootful podman so Bootc Image Builder
# can read it, copying it across with `podman image scp`. Falls back to pulling
# it from the registry when it only exists there, and no-ops when already root.
_rootful_load_image $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG:
    #!/usr/bin/bash
    set -eoux pipefail
    target_image="${LOCAL_REGISTRY}${variant}"

    if [[ -n "${SUDO_USER:-}" || "${UID}" -eq "0" ]]; then
        echo "Already root or running under sudo, no need to load image from user podman."
        exit 0
    fi

    set +e
    podman inspect -t image "${target_image}:${tag}" >/dev/null 2>&1
    return_code=$?
    set -e

    USER_IMG_ID=$(podman images -q --filter reference="${target_image}:${tag}")

    if [[ $return_code -eq 0 ]]; then
        ID=$(just sudoif podman images -q --filter reference="${target_image}:${tag}")
        if [[ "$ID" != "$USER_IMG_ID" ]]; then
            COPYTMP=$(mktemp -p "${PWD}" -d _build_podman_scp.XXXXXXXXXX)
            just sudoif TMPDIR=${COPYTMP} podman image scp ${UID}@localhost::"${target_image}:${tag}" root@localhost::"${target_image}:${tag}"
            rm -rf "${COPYTMP}"
        fi
    else
        just sudoif podman pull "${LOCAL_REGISTRY}${variant}:${tag}"
    fi

# Convert a container image into a bootable disk with Bootc Image Builder.
# type is qcow2, raw or iso; config is the BIB config file to use
# (iso/disk.toml for qcow2 and raw, iso/iso.toml for iso).
_build-bib $variant $tag $type $config: (_rootful_load_image variant tag)
    #!/usr/bin/env bash
    set -euo pipefail

    image_vendor="${IMAGE_VENDOR:-${GITHUB_REPOSITORY_OWNER:-huntedraven7}}"
    local_image="${LOCAL_REGISTRY}${variant}:${tag}"
    build_image="${local_image}"
    if [[ "${type}" == "iso" ]]; then
        # An ISO records the post-install `bootc switch` origin, so it must be
        # built against the published reference rather than a local tag.
        build_image="ghcr.io/${image_vendor}/${variant}:${tag}"
        just sudoif podman pull "${build_image}"
        just sudoif podman tag "${build_image}" "${local_image}"
    fi

    BUILDTMP=$(mktemp -p "${PWD}" -d _build-bib.XXXXXXXXXX)
    trap 'sudo rm -rf "${BUILDTMP}"' EXIT

    sudo podman run \
      --rm \
      --privileged \
      --net=host \
      --security-opt label=type:unconfined_t \
      -v "${PWD}/${config}:/config.toml:ro" \
      -v "${BUILDTMP}:/output" \
      -v /var/lib/containers/storage:/var/lib/containers/storage \
      "${bib_image}" \
      --type "${type}" \
      --rootfs=btrfs \
      "${build_image}"

    mkdir -p output
    for artifact in "${BUILDTMP}"/*; do
        sudo rm -rf "output/$(basename "${artifact}")"
    done
    sudo mv -f "${BUILDTMP}"/* output/
    sudo rmdir "${BUILDTMP}"
    sudo chown -R "$(id -u):$(id -g)" output/

# Rebuild the container image first, then convert it (see _build-bib).
_rebuild-bib $variant $tag $type $config: (build variant tag) && (_build-bib variant tag type config)

# Build a QCOW2 virtual machine image
[group('Build Virtual Machine Image')]
build-qcow2 $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG: && (_build-bib variant tag "qcow2" "iso/disk.toml")

# Build a RAW virtual machine image
[group('Build Virtual Machine Image')]
build-raw $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG: && (_build-bib variant tag "raw" "iso/disk.toml")

# Build an ISO virtual machine image
[group('Build Virtual Machine Image')]
build-iso $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG: && (_build-bib variant tag "iso" "iso/iso.toml")

# Rebuild a QCOW2 virtual machine image
[group('Build Virtual Machine Image')]
rebuild-qcow2 $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG: && (_rebuild-bib variant tag "qcow2" "iso/disk.toml")

# Rebuild a RAW virtual machine image
[group('Build Virtual Machine Image')]
rebuild-raw $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG: && (_rebuild-bib variant tag "raw" "iso/disk.toml")

# Rebuild an ISO virtual machine image
[group('Build Virtual Machine Image')]
rebuild-iso $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG: && (_rebuild-bib variant tag "iso" "iso/iso.toml")

# The artifact Bootc Image Builder writes for a given --type, as a path from
# the repository root.
[private]
vm-artifact $type:
    #!/usr/bin/env bash
    set -euo pipefail
    case "${type}" in
        qcow2) echo "output/qcow2/disk.qcow2" ;;
        raw) echo "output/image/disk.raw" ;;
        iso) echo "output/bootiso/install.iso" ;;
        *)
            echo "ERROR: unknown image type '${type}' (expected qcow2, raw or iso)" >&2
            exit 1
            ;;
    esac

# Run a built artifact in a virtual machine (native QEMU, or a browser console
# via qemus/qemu when qemu-system-x86_64 is not installed).
_run-vm $variant $tag $type:
    #!/usr/bin/env bash
    set -euo pipefail

    artifact=$(just vm-artifact "${type}")

    if [[ ! -f "${artifact}" ]]; then
        just "build-${type}" "${variant}" "${tag}"
    fi

    if ! command -v qemu-system-x86_64 >/dev/null 2>&1; then
        just _run-vm-container "${type}" "${artifact}"
        exit 0
    fi

    ovmf_code=""
    for f in \
        /usr/share/edk2/ovmf/OVMF_CODE.fd \
        /usr/share/OVMF/OVMF_CODE.fd \
        /usr/share/OVMF/OVMF_CODE_4M.fd \
        /usr/share/edk2/x64/OVMF_CODE.4m.fd \
        /usr/share/qemu/OVMF_CODE.fd; do
        [[ -f "${f}" ]] && { ovmf_code="${f}"; break; }
    done
    if [[ -z "${ovmf_code}" ]]; then
        echo "ERROR: OVMF firmware not found — install edk2-ovmf or ovmf" >&2
        exit 1
    fi

    ovmf_vars_src=""
    for f in \
        /usr/share/edk2/ovmf/OVMF_VARS.fd \
        /usr/share/OVMF/OVMF_VARS.fd \
        /usr/share/OVMF/OVMF_VARS_4M.fd \
        /usr/share/edk2/x64/OVMF_VARS.4m.fd \
        /usr/share/qemu/OVMF_VARS.fd; do
        [[ -f "${f}" ]] && { ovmf_vars_src="${f}"; break; }
    done
    ovmf_vars=$(mktemp /tmp/OVMF_VARS.XXXXXX.fd)
    [[ -n "${ovmf_vars_src}" ]] && cp "${ovmf_vars_src}" "${ovmf_vars}"
    trap 'rm -f "${ovmf_vars}"' EXIT

    ssh_port=2222
    while ss -tunalp 2>/dev/null | grep ":${ssh_port} " >/dev/null; do
        ssh_port=$(( ssh_port + 1 ))
    done

    args=(
        -machine q35
        -accel kvm
        -cpu host
        -smp "${vm_cpus}"
        -m "${vm_ram}"
        -device virtio-vga
        -device virtio-keyboard
        -device virtio-mouse
        -device virtio-net-pci,netdev=net0
        -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${ssh_port}-:22"
        -drive "if=pflash,format=raw,readonly=on,file=${ovmf_code}"
        -drive "if=pflash,format=raw,file=${ovmf_vars}"
    )

    if [[ "${type}" == iso ]]; then
        target="output/iso/target.qcow2"
        if [[ ! -f "${target}" ]]; then
            echo "==> Creating the ISO's scratch target disk: ${target} (64G sparse)"
            mkdir -p output/iso
            qemu-img create -f qcow2 "${target}" 64G >/dev/null
        fi
        args+=(-drive "file=${artifact},media=cdrom,readonly=on,format=raw")
        args+=(-drive "file=$(realpath "${target}"),if=virtio,format=qcow2")
        args+=(-boot order=d)
    else
        args+=(-drive "file=${artifact},if=virtio,format=${type}")
        args+=(-boot order=c)
    fi

    if [[ -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" ]]; then
        args+=(-display gtk)
    else
        echo "==> No display detected: serial console on stdio (Ctrl-A X to quit)"
        args+=(-display none -serial mon:stdio)
    fi

    echo "==> Booting ${artifact}"
    echo "    RAM: ${vm_ram}M, CPUs: ${vm_cpus}, ssh: ssh -p ${ssh_port} <user>@127.0.0.1"
    qemu-system-x86_64 "${args[@]}"

# Containerised fallback for _run-vm, for hosts with no qemu-system-x86_64.
[private]
_run-vm-container $type $artifact:
    #!/usr/bin/env bash
    set -euo pipefail

    if [[ ! -f "${artifact}" ]]; then
        echo "ERROR: ${artifact} not found — run: just build-${type}" >&2
        exit 1
    fi

    case "${type}" in
        qcow2)
            boot_mount="/boot.qcow2"
            arguments="-snapshot"
            ;;
        raw)
            boot_mount="/boot.img"
            arguments="-snapshot"
            ;;
        iso)
            boot_mount="/boot.iso"
            arguments=""
            ;;
    esac

    port=8006
    while ss -tunalp 2>/dev/null | grep ":${port} " >/dev/null; do
        port=$(( port + 1 ))
    done
    echo "==> Web console: http://localhost:${port}"

    run_args=(
        --rm --privileged
        --device=/dev/kvm
        --publish "127.0.0.1:${port}:8006"
        --env "CPU_CORES=${vm_cpus}"
        --env "RAM_SIZE=${vm_ram}M"
        --env "DISK_SIZE=64G"
        --env "BOOT_MODE=uefi"
        --env "TPM=Y"
        --env "GPU=Y"
    )
    [[ -n "${arguments}" ]] && run_args+=(--env "ARGUMENTS=${arguments}")
    run_args+=(--volume "$(realpath "${artifact}"):${boot_mount}" "${qemu_image}")

    (sleep 15 && xdg-open "http://localhost:${port}") >/dev/null 2>&1 &
    podman run "${run_args[@]}"

# Run a virtual machine from a QCOW2 image
[group('Run Virtual Machine')]
run-vm-qcow2 $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG: && (_run-vm variant tag "qcow2")

# Run a virtual machine from a RAW image
[group('Run Virtual Machine')]
run-vm-raw $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG: && (_run-vm variant tag "raw")

# Run a virtual machine from an ISO
[group('Run Virtual Machine')]
run-vm-iso $variant=DEFAULT_VARIANT $tag=DEFAULT_TAG: && (_run-vm variant tag "iso")

# Run a virtual machine using systemd-vmspawn. Disk images only; for an ISO use run-vm-iso.
[group('Run Virtual Machine')]
spawn-vm rebuild="0" type="qcow2" ram="6G":
    #!/usr/bin/env bash
    set -euo pipefail

    for dep in systemd-vmspawn qemu-system-x86_64; do
        if ! command -v "${dep}" >/dev/null 2>&1; then
            echo "ERROR: ${dep} not found — use 'just run-vm-{{ type }}' instead" >&2
            exit 1
        fi
    done
    if [[ ! -w /dev/kvm ]]; then
        echo "ERROR: /dev/kvm is missing or not writable — add your user to the kvm group, or use 'just run-vm-{{ type }}'" >&2
        exit 1
    fi

    if [[ "{{ type }}" == "iso" ]]; then
        echo "ERROR: systemd-vmspawn boots disk images; use 'just run-vm-iso' for an ISO" >&2
        exit 1
    fi

    if [[ "{{ rebuild }}" -eq 1 ]]; then
        echo "Rebuilding the {{ type }} image"
        just "build-{{ type }}"
    fi

    artifact=$(just vm-artifact "{{ type }}")
    if [[ ! -f "${artifact}" ]]; then
        echo "ERROR: ${artifact} not found — run: just build-{{ type }}" >&2
        exit 1
    fi

    systemd-vmspawn \
      -M "bootc-image" \
      --console=gui \
      --cpus=2 \
      --ram=$(echo {{ ram }}| /usr/bin/numfmt --from=iec) \
      --network-user-mode \
      --vsock=false --pass-ssh-key=false \
      -i "$(realpath "${artifact}")"

# The repository's shell scripts: the *.sh files git tracks. Single definition
# of the lint and format scope, and of the glob CI hands to validate-pr.
[private]
shell-sources:
    #!/usr/bin/env bash
    set -euo pipefail
    git ls-files '*.sh'

# Runs shellcheck on tracked shell scripts and hadolint on the Containerfile.
[group('Just')]
lint:
    #!/usr/bin/env bash
    set -euo pipefail
    if ! command -v shellcheck &> /dev/null; then
        echo "shellcheck could not be found. Please install it."
        exit 1
    fi
    mapfile -t sources < <(just shell-sources)
    if [[ ${#sources[@]} -eq 0 ]]; then
        echo "No shell scripts found: git tracks no *.sh files" >&2
        exit 1
    fi
    printf 'Shellchecking %s scripts:\n' "${#sources[@]}"
    printf '  %s\n' "${sources[@]}"
    shellcheck "${sources[@]}"
    if command -v hadolint &> /dev/null; then
        echo "Linting Containerfile with hadolint"
        hadolint Containerfile
    else
        echo "hadolint not found — skipping Containerfile lint"
    fi

# Runs shfmt on the shell scripts git tracks
[group('Just')]
format:
    #!/usr/bin/env bash
    set -euo pipefail
    if ! command -v shfmt &> /dev/null; then
        echo "shfmt could not be found. Please install it."
        exit 1
    fi
    mapfile -t sources < <(just shell-sources)
    if [[ ${#sources[@]} -eq 0 ]]; then
        echo "No shell scripts found: git tracks no *.sh files" >&2
        exit 1
    fi
    printf 'Formatting %s scripts:\n' "${#sources[@]}"
    printf '  %s\n' "${sources[@]}"
    shfmt --write "${sources[@]}"
