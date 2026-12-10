#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
set -eu

usb_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
board_dtb=rockchip/rk3588-nanopc-t6.dtb
cross=${CROSS_COMPILE:-aarch64-linux-gnu-}

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

[ -n "${1:-}" ] && [ -n "${2:-}" ] &&
    [ -f "$1/arch/arm64/boot/dts/rockchip/rk3588-nanopc-t6.dts" ] ||
    fail 'Set KERNEL_SRC to a clean Linux source tree with the NanoPC-T6 device tree.'
kernel_src=$(realpath "$1")
kernel_out=$(realpath -m "$2")
[ "$kernel_src" != "$kernel_out" ] || fail 'KERNEL_OUT must differ from KERNEL_SRC.'
command -v fdtget >/dev/null || fail 'Install fdtget to verify the compiled NanoPC-T6 device tree.'

if grep -Eq '(ohci_usb|usb_dwc3_versal_fixture|usb_typec_fixture)\.o' \
    "$kernel_src/drivers/usb/host/Makefile" "$kernel_src/drivers/usb/dwc3/Makefile" \
    "$kernel_src/drivers/usb/typec/Makefile"; then
    fail 'Use a Linux source tree separate from the one staged by the QEMU tests.'
fi

kmake() {
    make -C "$kernel_src" O="$kernel_out" ARCH=arm64 CROSS_COMPILE="$cross" \
        HOSTCC="${HOSTCC:-cc}" "$@"
}

mkdir -p "$kernel_out"
if [ ! -f "$kernel_out/.config" ]; then
    kmake defconfig
fi
ARCH=arm64 CROSS_COMPILE="$cross" sh "$usb_dir/configure.sh" \
    "$kernel_src" "$kernel_out" "$usb_dir/boards/nanopc-t6.config"
kmake -j"${JOBS:-4}" Image "$board_dtb"

for driver in usbcore ehci-platform ohci-platform xhci-hcd xhci-plat-hcd dwc3 udc-core \
    libcomposite usb_f_mass_storage usb-storage uas typec roles tcpm fusb302 i2c-rk3x \
    phy-rockchip-inno-usb2 phy-rockchip-usbdp; do
    grep -Fq "/$driver.ko" "$kernel_out/modules.builtin" ||
        fail "Expected built-in driver $driver"
done
if grep -Eq '/(dummy_hcd|ohci_usb|usb_dwc3_versal_fixture|usb_typec_fixture)\.ko$' \
    "$kernel_out/modules.builtin"; then
    fail 'A USB test driver was linked into the board image.'
fi

dtb="$kernel_out/arch/arm64/boot/dts/$board_dtb"
controller=/usb@fc000000
tcpc=/i2c@fec80000/usb-typec@22
connector="$tcpc/connector"
usb2_phy=/syscon@fd5d0000/usb2phy@0/otg-port
usb3_phy=/phy@fed80000
vbus=/regulator-vbus5v0-typec

read_dt() {
    fdtget -t "$1" "$dtb" "$2" "$3"
}

require_dt() {
    actual=$(read_dt "$1" "$2" "$3")
    [ "$actual" = "$4" ] || fail "$2 $3 is '$actual', expected '$4'."
}

check_link() {
    first_handle=$(read_dt x "$1" phandle)
    second_handle=$(read_dt x "$2" phandle)
    require_dt x "$1" remote-endpoint "$second_handle"
    require_dt x "$2" remote-endpoint "$first_handle"
}

require_dt s / compatible 'friendlyarm,nanopc-t6 rockchip,rk3588'
require_dt s "$controller" compatible 'rockchip,rk3588-dwc3 snps,dwc3'
require_dt s "$controller" status okay
require_dt s "$controller" dr_mode otg
require_dt x "$controller" usb-role-switch ''
require_dt s "$tcpc" compatible fcs,fusb302
require_dt s "$tcpc" status okay
require_dt s "$connector" data-role dual
require_dt s "$connector" power-role dual
require_dt s "$vbus" compatible regulator-fixed
require_dt x "$tcpc" vbus-supply "$(read_dt x "$vbus" phandle)"
require_dt s "$usb2_phy" status okay
require_dt s "$usb3_phy" status okay
require_dt s "$controller" phy-names 'usb2-phy usb3-phy'
require_dt x "$controller" phys "$(read_dt x "$usb2_phy" phandle) $(read_dt x "$usb3_phy" phandle) 4"
require_dt x "$usb3_phy" orientation-switch ''
check_link "$controller/port/endpoint" "$connector/ports/port@0/endpoint"
check_link "$usb3_phy/port/endpoint@0" "$connector/ports/port@1/endpoint"

printf 'Native USB drivers and NanoPC-T6 device tree verified.\nImage %s\nDTB %s\n' \
    "$kernel_out/arch/arm64/boot/Image" "$dtb"
