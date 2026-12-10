#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
if [ -z "${1:-}" ] || [ ! -f "$1/drivers/gpio/Makefile" ]; then
    printf '%s\n' 'Set KERNEL_SRC to a writable, disposable Linux 7.1.8 source tree.' >&2
    exit 2
fi
kernel_src=$(realpath "$1")
kernel_out=$(realpath -m "${2:-$root/build/qemu}")
cross=${CROSS_COMPILE:-aarch64-linux-gnu-}
qemu=${QEMU:-qemu-system-aarch64}
jobs=${JOBS:-4}
qemu_timeout=${QEMU_TIMEOUT:-60}
hostcc=${HOSTCC:-cc}

work="$kernel_out/lean-driver-test"
mkdir -p "$work"

stage_driver() {
    driver_dir="$kernel_src/drivers/$1"
    driver="$driver_dir/$2.c"
    source_file="$root/${4:-generated/$2.c}"
    if [ ! -f "$driver" ] || ! cmp -s "$source_file" "$driver"; then
        install -m 644 "$source_file" "$driver"
    fi
    kbuild="obj-\$(CONFIG_$3) += $2.o"
    if ! grep -Fxq "$kbuild" "$driver_dir/Makefile"; then
        printf '\n%s\n' "$kbuild" >> "$driver_dir/Makefile"
    fi
}
stage_driver gpio pl061_gpio GPIOLIB
stage_driver watchdog sbsa_wdt WATCHDOG_CORE
stage_driver rtc pl031_rtc RTC_CLASS
stage_driver tty/serial pl011_uart SERIAL_CORE
stage_driver spi poll_spi SPI_MASTER
stage_driver spi spi_fixture SPI_MASTER tests/qemu/spi-fixture.c
stage_driver usb/host ohci_usb USB_OHCI_HCD
stage_driver usb/typec usb_typec_fixture TYPEC tests/qemu/usb-typec-fixture.c
stage_driver usb/dwc3 usb_dwc3_versal_fixture USB_DWC3 tests/qemu/usb-dwc3-versal-fixture.c

kmake() {
    make -C "$kernel_src" O="$kernel_out" ARCH=arm64 CROSS_COMPILE="$cross" HOSTCC="$hostcc" "$@"
}
cat "$root/drivers/usb/stack.config" "$root/tests/qemu/kernel.config" > "$work/kernel.config"
kmake KCONFIG_ALLCONFIG="$work/kernel.config" allnoconfig
while IFS= read -r option; do
    case "$option" in
        CONFIG_*=y)
            if ! grep -Fxq "$option" "$kernel_out/.config"; then
                printf 'Missing required kernel option %s\n' "$option" >&2
                exit 1
            fi
            ;;
    esac
done < "$work/kernel.config"
kmake -j"$jobs" Image
for driver in pl061_gpio sbsa_wdt pl031_rtc pl011_uart poll_spi ohci_usb \
    usbcore xhci-hcd xhci-plat-hcd libcomposite udc-core dummy_hcd usb_f_mass_storage \
    usb-storage uas dwc3 dwc3-xilinx roles typec tcpm tcpci \
    usb_typec_fixture usb_dwc3_versal_fixture; do
    grep -Fq "/$driver.ko" "$kernel_out/modules.builtin"
done

build_initramfs() {
    entry=$1
    shift
    "${cross}gcc" -static -std=c11 -O2 -Wall -Wextra -Werror \
        "$root/tests/qemu/usb-host.c" "$@" -o "$work/$entry"
    "$kernel_out/usr/gen_init_cpio" -t 0 - <<EOF > "$work/$entry.cpio"
dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
dir /sys 0755 0 0
file /init $work/$entry 0755 0 0
EOF
}
build_initramfs init "$root/tests/qemu/init.c" "$root/tests/qemu/usb-system.c"
build_initramfs dwc3-init "$root/tests/qemu/usb-dwc3.c" "$root/tests/qemu/usb-system.c"

dtb="$work/virt.dtb"
gpio=/pl061@9030000
usb_image="$work/usb-storage.img"
printf '%s' 'Lean USB data via OHCI' > "$usb_image"
truncate -s 1M "$usb_image"
# The dump and boot use the same CPU, RAM and SMP topology.
set -- -accel tcg -cpu cortex-a57 -m 256M -smp 2 -device sbsa-gwdt \
    -object memory-backend-memfd,id=spi_regs,size=1M,share=on \
    -device ivshmem-plain,memdev=spi_regs \
    -device pci-ohci,id=leanusb,addr=0x5,num-ports=3 \
    -device usb-hub,bus=leanusb.0,port=3 \
    -drive "if=none,id=lean_usb_disk,format=raw,readonly=on,file=$usb_image" \
    -device usb-storage,bus=leanusb.0,port=3.1,drive=lean_usb_disk
machine=virt,highmem-mmio=off
"$qemu" -machine "$machine,dumpdtb=$dtb" "$@" -display none -monitor none -serial null -serial null
case "$(fdtget -t s "$dtb" "$gpio" compatible)" in
    'arm,pl061'*) ;;
    *) printf '%s\n' 'Unexpected QEMU PL061 device tree.' >&2; exit 1 ;;
esac
fdtput -t s "$dtb" "$gpio" compatible 'lean-demo,pl061-gpio'
fdtput -t s "$dtb" /watchdog@f001000 compatible 'lean-demo,sbsa-wdt'
fdtput -t s "$dtb" /pl031@9010000 compatible 'lean-demo,pl031-rtc'
fdtput -t s "$dtb" /pl011@9040000 compatible 'lean-demo,pl011-uart'
if fdtget -l "$dtb" /gpio-keys >/dev/null 2>&1; then
    fdtput -r "$dtb" /gpio-keys
fi

fixture() {
    fdtput -c "$dtb" "$1"
    fdtput -t s "$dtb" "$1" compatible 'lean-demo,gpio-test-fixture'
}
fixture /short-gpio@9050000
fdtput -t x "$dtb" /short-gpio@9050000 reg 0 9050000 0 400
fixture /unaligned-gpio@9051001
fdtput -t x "$dtb" /unaligned-gpio@9051001 reg 0 9051001 0 1000
fixture /missing-gpio

# This node points at the same MMIO. After unbind its malformed hog
# reaches gpiolib registration and is rejected before any GPIO is changed.
fixture /retry-gpio@9030000
fdtput -t x "$dtb" /retry-gpio@9030000 reg 0 9030000 0 1000
fdtput "$dtb" /retry-gpio@9030000 gpio-controller
fdtput -t x "$dtb" /retry-gpio@9030000 '#gpio-cells' 2
fdtput -c "$dtb" /retry-gpio@9030000/invalid-hog
fdtput "$dtb" /retry-gpio@9030000/invalid-hog gpio-hog
fdtput "$dtb" /retry-gpio@9030000/invalid-hog input
fdtput -t x "$dtb" /retry-gpio@9030000/invalid-hog gpios 8 0

log="$work/serial.log"
if timeout --kill-after=5 "$qemu_timeout" "$qemu" -machine "$machine" "$@" \
    -display none -monitor none -serial stdio -serial null -no-reboot \
    -kernel "$kernel_out/arch/arm64/boot/Image" -dtb "$dtb" \
    -initrd "$work/init.cpio" -append 'console=ttyAMA0 panic=1 rdinit=/init' \
    > "$log" 2>&1 &&
    grep -Fq 'LEAN DRIVER TEST PASS' "$log" &&
    grep -Fq 'Linux spi_sync loopback and timeout passed' "$log" &&
    grep -Fq 'OHCI port control, USB control and bulk transfers, and PCI rebind passed' "$log" &&
    grep -Fq 'Type-C-controlled gadget enumeration, bulk I/O, reconnect and teardown passed' "$log" &&
    grep -Eq 'gpiochip_add_data_with_key: .*\(pl061-gpio\) failed to register, -22' "$log"; then
    tr -d '\r' < "$log" | grep '^lean-'
    printf 'Full QEMU log: %s\n' "$log"
else
    cat "$log" >&2
    exit 1
fi

dwc3_machine=xlnx-versal-virt,usb=on
dwc3_dtb="$work/versal.dtb"
"$qemu" -machine "$dwc3_machine,dumpdtb=$dwc3_dtb" \
    -accel tcg -m 256M -nic none -display none -monitor none -serial null
# QEMU exposes the DWC3 core and xHCI, but the Versal wrapper has no reset provider.
fdtput -t s "$dwc3_dtb" /usb@ff9d0000 compatible simple-bus
fdtput -t s "$dwc3_dtb" /usb@ff9d0000/dwc3@fe200000 compatible 'lean-demo,versal-dwc3-host'
fdtput "$dwc3_dtb" /usb@ff9d0000/dwc3@fe200000 'lean-demo,role-controlled-host'

run_versal() {
    transport=$1
    log=$2
    shift 2
    image="$work/dwc3-$transport.img"
    printf '%s' 'Lean USB data via DWC3' > "$image"
    truncate -s 1M "$image"
    if timeout --kill-after=5 "$qemu_timeout" "$qemu" -machine "$dwc3_machine" \
        -accel tcg -m 256M -nic none -display none -monitor none \
        -drive "if=none,id=versal_usb_disk,format=raw,file=$image" "$@" \
        -dtb "$dwc3_dtb" -serial stdio -no-reboot \
        -kernel "$kernel_out/arch/arm64/boot/Image" -initrd "$work/dwc3-init.cpio" \
        -append "console=ttyAMA0 panic=1 rdinit=/init -- $transport" > "$log" 2>&1 &&
        grep -Fq 'one Type-C device switched between Gadget and DWC3 host, with bulk I/O in both roles' "$log"; then
        tr -d '\r' < "$log" | grep '^lean-'
        printf 'Full QEMU log: %s\n' "$log"
    else
        cat "$log" >&2
        exit 1
    fi
}

run_versal bot "$work/dwc3-serial.log" \
    -device usb-hub,bus=usb-bus.0,port=1 \
    -device usb-storage,bus=usb-bus.0,port=1.1,drive=versal_usb_disk
run_versal uas "$work/dwc3-uas-serial.log" \
    -device usb-uas,bus=usb-bus.0,port=1,id=lean_uas \
    -device scsi-hd,bus=lean_uas.0,drive=versal_usb_disk
