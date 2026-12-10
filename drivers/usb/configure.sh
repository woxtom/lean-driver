#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
set -eu

profile=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/stack.config
if [ ! -f "${1:-}/scripts/kconfig/merge_config.sh" ] || [ ! -f "${2:-}/.config" ]; then
    printf '%s\n' 'Set KERNEL_SRC to a Linux source tree and KERNEL_OUT to a directory with a board .config.' >&2
    exit 2
fi
kernel_src=$(realpath "$1")
kernel_out=$(realpath "$2")
shift 2
set -- "$profile" "$@"
work=$(mktemp -d "$kernel_out/.lean-usb-config.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

export KCONFIG_CONFIG="$work/.config"
(
    cd "$work"
    sh "$kernel_src/scripts/kconfig/merge_config.sh" -m "$kernel_out/.config" "$@"
)
make -C "$kernel_src" O="$kernel_out" ARCH="${ARCH:-arm64}" \
    CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}" HOSTCC="${HOSTCC:-cc}" olddefconfig

for fragment do
    while IFS= read -r option; do
        case "$option" in
            CONFIG_*=y|'# CONFIG_'*' is not set')
                if ! grep -Fxq "$option" "$KCONFIG_CONFIG"; then
                    printf 'Missing required kernel setting %s\n' "$option" >&2
                    exit 1
                fi
                ;;
        esac
    done < "$fragment"
done

mv -f -- "$KCONFIG_CONFIG" "$kernel_out/.config"
