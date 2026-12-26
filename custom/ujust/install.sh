#!/usr/bin/env bash
set -euo pipefail

###############################################################################
# Install the Arch ujust wrapper and Fluorite's system justfile.
###############################################################################
# Usage: install.sh [SOURCE_DIR]
#
# SOURCE_DIR defaults to this script's directory, so the same script works from
# the Containerfile ctx mount and from a repository checkout. Call it from the
# shared runtime phase for all four variants (ujust --list must work everywhere).
###############################################################################

SOURCE_DIR="${1:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)}"
PREFIX="${PREFIX:-/usr}"
SHARE_DIR="${SHARE_DIR:-${PREFIX}/share/fluorite}"

if [[ ! -x /usr/bin/just ]]; then
    echo "ERROR: /usr/bin/just is required by ujust" >&2
    exit 1
fi

install -d -m 0755 "${PREFIX}/bin" "${SHARE_DIR}/custom/ujust"
install -m 0755 "${SOURCE_DIR}/ujust" "${PREFIX}/bin/ujust"
install -m 0644 "${SOURCE_DIR}/justfile" "${SHARE_DIR}/justfile"

shopt -s nullglob
recipes=("${SOURCE_DIR}"/*.just)
if ((${#recipes[@]} == 0)); then
    echo "ERROR: no .just recipe files found in ${SOURCE_DIR}" >&2
    exit 1
fi
for recipe in "${recipes[@]}"; do
    install -m 0644 "${recipe}" "${SHARE_DIR}/custom/ujust/"
done
shopt -u nullglob

printf 'Installed ujust, %s/justfile, and %d recipe file(s)\n' "${SHARE_DIR}" "${#recipes[@]}"
