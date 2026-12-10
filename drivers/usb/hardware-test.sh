#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
set -eu

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

usage() {
    cat >&2 <<'EOF'
Usage: hardware-test.sh status TYPEC_PORT DWC3_DEVICE
       hardware-test.sh host TYPEC_PORT DWC3_DEVICE USB_DISK
       hardware-test.sh gadget TYPEC_PORT DWC3_DEVICE UDC BACKING_FILE
       hardware-test.sh peer USB_DISK SERIAL BYTES SHA256
EOF
    exit 2
}

valid_name() {
    case "$1" in
        ''|.|..|*[!a-zA-Z0-9_.:-]*) return 1 ;;
    esac
}

linked_connector() {
    for local_ep in "$controller/of_node"/port/endpoint* "$controller/of_node"/ports/port*/endpoint*; do
        [ -f "$local_ep/remote-endpoint" ] && [ -f "$local_ep/phandle" ] || continue
        for connector_ep in "$1"/port/endpoint* "$1"/ports/port*/endpoint*; do
            if cmp -s "$local_ep/remote-endpoint" "$connector_ep/phandle" &&
               cmp -s "$connector_ep/remote-endpoint" "$local_ep/phandle"; then
                return 0
            fi
        done
    done
    return 1
}

select_port() {
    valid_name "$1" && valid_name "$2" || die 'Use sysfs device names.'
    port="/sys/class/typec/$1"
    partner="$port/$1-partner"
    controller=$(realpath -e "/sys/bus/platform/devices/$2") || die 'DWC3 device not found.'
    driver=$(realpath -e "$controller/driver") || die 'DWC3 device is unbound.'
    case "${driver##*/}" in
        dwc3|dwc3-generic-plat) ;;
        *) die "Expected a native DWC3 driver, found ${driver##*/}." ;;
    esac
    switch=$(realpath -e "/sys/class/usb_role/$2-role-switch") || die 'DWC3 role switch not found.'
    case "$switch" in
        "$controller"/*) ;;
        *) die 'Role switch belongs to a different controller.' ;;
    esac
    [ -r "$port/data_role" ] && [ -r "$switch/role" ] || die 'Required USB role attributes are unavailable.'
    if ! linked_connector "$port/of_node" && ! linked_connector "$port/device/of_node/connector"; then
        die 'Selected Type-C port and DWC3 lack reciprocal firmware endpoints.'
    fi
}

role_ready() {
    [ -d "$partner" ] || return 1
    [ "$(cat "$switch/role")" = "$1" ] || return 1
    case "$(cat "$port/data_role")" in
        "$1"|*"[$1]"*) return 0 ;;
        *) return 1 ;;
    esac
}

select_disk() {
    disk=$(realpath -e -- "$1") || die 'Block device not found.'
    [ -b "$disk" ] || die 'Expected a whole USB block device.'
    devno=$(stat -Lc '%t:%T' -- "$disk")
    block=$(realpath -e "/sys/dev/block/$((0x${devno%:*})):$((0x${devno#*:}))")
    [ ! -f "$block/partition" ] || die 'Select the whole USB disk rather than a partition.'

    device=$block
    while [ -n "$device" ] && [ "$device" != /sys ] && [ ! -f "$device/idVendor" ]; do
        device=${device%/*}
    done
    [ -n "$device" ] && [ -f "$device/idVendor" ] || die 'The block device is outside USB.'

    interface=${block#"$device"/}
    interface=${interface%%/*}
    transport=$(realpath -e "$device/$interface/driver") || die 'USB storage driver is unbound.'
    transport=${transport##*/}
    case "$transport" in
        usb-storage|uas) ;;
        *) die "Expected USB BOT or UAS, found $transport." ;;
    esac
}

cleanup_gadget() {
    result=$?
    trap - EXIT HUP INT TERM
    set +e
    if [ -n "$(cat "$gadget/UDC" 2>/dev/null)" ]; then
        printf '\n' > "$gadget/UDC" || result=1
    fi
    [ ! -L "$gadget/configs/c.1/mass_storage.usb" ] ||
        unlink "$gadget/configs/c.1/mass_storage.usb" || result=1
    for directory in configs/c.1 functions/mass_storage.usb strings/0x409; do
        [ ! -d "$gadget/$directory" ] || rmdir "$gadget/$directory" || result=1
    done
    rmdir "$gadget" || result=1
    exit "$result"
}

run_gadget() {
    valid_name "$1" || die 'Use a UDC sysfs device name.'
    udc=$(realpath -e "/sys/class/udc/$1") || die 'Selected UDC is unavailable in the current role.'
    case "$udc" in
        "$controller"/*) ;;
        *) die 'Selected UDC belongs to a different controller.' ;;
    esac
    role_ready device || die 'Connect a Type-C partner with the board in device data role.'
    active_gadget=$(cat "$udc/function") || die 'Could not check whether the selected UDC is in use.'
    [ -z "$active_gadget" ] || die 'Selected UDC already has a gadget.'

    newline='
'
    case "$2" in
        *"$newline"*) die 'Backing path contains a newline.' ;;
    esac
    image=$(realpath -e -- "$2") || die 'Backing file not found.'
    [ -f "$image" ] && [ -r "$image" ] || die 'Use a readable regular file as the backing image.'
    case "$image" in
        *"$newline"*|*[[:space:]]) die 'Backing path contains a newline or ends in whitespace.' ;;
    esac
    bytes=$(stat -Lc '%s' -- "$image")
    [ "$bytes" -gt 0 ] && [ "$((bytes % 512))" = 0 ] ||
        die 'The backing image size must be a positive multiple of 512 bytes.'
    digest=$(sha256sum < "$image")
    digest=${digest%% *}
    serial="lean-native-$$"
    root=/sys/kernel/config/usb_gadget
    [ -d "$root" ] || die 'Configfs USB Gadget is unavailable under /sys/kernel/config.'
    gadget="$root/$serial"
    mkdir "$gadget"
    trap cleanup_gadget EXIT
    trap 'exit 1' HUP INT TERM
    # Match the in-tree Linux file-backed storage gadget IDs for this test session.
    printf '0x0525\n' > "$gadget/idVendor"
    printf '0xa4a5\n' > "$gadget/idProduct"
    mkdir "$gadget/strings/0x409" "$gadget/configs/c.1" "$gadget/functions/mass_storage.usb"
    printf '%s\n' "$serial" > "$gadget/strings/0x409/serialnumber"
    printf 'Lean USB hardware test\n' > "$gadget/strings/0x409/product"
    lun="$gadget/functions/mass_storage.usb/lun.0"
    printf '1\n' > "$lun/ro"
    printf '%s\n' "$image" > "$lun/file"
    ln -s "$gadget/functions/mass_storage.usb" "$gadget/configs/c.1/mass_storage.usb"
    printf '%s\n' "$1" > "$gadget/UDC"

    for attempt in $(seq 1 30); do
        role_ready device || die 'Device role or Type-C partner disappeared during enumeration.'
        if [ "$(cat "$udc/state")" = configured ]; then
            printf 'DWC3 UDC configured at %s. Verify from the Linux peer now.\n' "$(cat "$udc/current_speed")"
            printf 'SERIAL=%s BYTES=%s SHA256=%s\n' "$serial" "$bytes" "$digest"
            while role_ready device; do
                sleep 1
            done
            printf 'Type-C disconnect or data-role change observed.\n'
            return
        fi
        sleep 1
    done
    die 'Timed out waiting for the peer to configure the native DWC3 UDC.'
}

case "${1:-}" in
    status)
        [ "$#" -eq 3 ] || usage
        select_port "$2" "$3"
        printf '%s data_role=%s power_role=%s DWC3=%s role=%s\n' \
            "$2" "$(cat "$port/data_role")" "$(cat "$port/power_role")" "$3" "$(cat "$switch/role")"
        if [ -d "$partner" ]; then
            printf 'Type-C partner attached.\n'
        fi
        ;;
    host)
        [ "$#" -eq 4 ] || usage
        select_port "$2" "$3"
        role_ready host || die 'Connect a Type-C USB storage partner with the board in host data role.'
        select_disk "$4"
        case "$block" in
            "$controller"/*) ;;
            *) die 'USB disk belongs to a different host controller.' ;;
        esac
        sector=$(blockdev --getss "$disk") || die 'Could not query the logical sector size.'
        case "$sector" in
            ''|*[!0-9]*) die 'Invalid logical sector size.' ;;
        esac
        [ "$sector" -gt 0 ] || die 'Invalid logical sector size.'
        bytes=$(dd if="$disk" bs="$sector" count=1 iflag=direct,fullblock status=none | wc -c)
        [ "$bytes" -eq "$sector" ] || die 'Direct read did not return a complete logical sector.'
        role_ready host || die 'Native host role or Type-C partner disappeared during the read.'
        printf 'DWC3 host read %s bytes using %s on USB route %s.\n' "$bytes" "$transport" "${device##*/}"
        ;;
    gadget)
        [ "$#" -eq 5 ] || usage
        select_port "$2" "$3"
        run_gadget "$4" "$5"
        ;;
    peer)
        [ "$#" -eq 5 ] || usage
        select_disk "$2"
        [ "$(cat "$device/idVendor")" = 0525 ] && [ "$(cat "$device/idProduct")" = a4a5 ] &&
            [ "$(cat "$device/serial")" = "$3" ] || die 'Disk identity differs from the test gadget.'
        [ "$(blockdev --getsize64 "$disk")" = "$4" ] && [ "$(blockdev --getro "$disk")" = 1 ] ||
            die 'Disk size or read-only status differs from the test gadget.'
        digest=$(sha256sum < "$disk")
        [ "${digest%% *}" = "$5" ] || die 'Image digest mismatch.'
        printf 'Peer read and verified the full read-only USB gadget image.\n'
        ;;
    *) usage ;;
esac
