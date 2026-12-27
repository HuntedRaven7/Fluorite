# vim: set ft=make :
###################
### system.just
###################
## System commands shared by every Fluorite image.

# Update the bootc image through uupd
[group('System')]
update:
    #!/usr/bin/env bash
    set -euo pipefail

    if [[ "${EUID}" -eq 0 ]]; then
        exec uupd
    fi
    exec sudo uupd
