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
stage_driver misc edu_dma PCI
stage_driver gpio pl061_gpio GPIOLIB
stage_driver watchdog sbsa_wdt WATCHDOG_CORE
stage_driver rtc pl031_rtc RTC_CLASS
stage_driver tty/serial pl011_uart SERIAL_CORE
stage_driver spi poll_spi SPI_MASTER
stage_driver spi spi_fixture SPI_MASTER tests/qemu/spi-fixture.c
stage_driver usb/host ohci_usb USB_OHCI_HCD
stage_driver input/mouse usb_mouse INPUT_MOUSE
stage_driver input/mouse usb_tablet INPUT_MOUSE build/usb/lean-usb-tablet/lean-usb-tablet.c
stage_driver usb/misc usb_descriptor USB build/usb/lean-usb-descriptor/lean-usb-descriptor.c
stage_driver usb/misc usb_bulk_loopback USB build/usb/lean-usb-bulk-loopback/lean-usb-bulk-loopback.c
stage_driver usb/misc usb_interrupt_commands USB build/usb/lean-usb-interrupt/lean-usb-interrupt.c
stage_driver usb/misc usb_fixed_serial USB_SERIAL build/usb/lean-usb-serial/lean-usb-serial.c
stage_driver net/usb usb_lean_ecm USB_NET_CDCETHER build/usb/lean-usb-ecm/lean-usb-ecm.c
stage_driver usb/typec usb_typec_fixture TYPEC tests/qemu/usb-typec-fixture.c
stage_driver usb/dwc3 usb_dwc3_versal_fixture USB_DWC3 tests/qemu/usb-dwc3-versal-fixture.c

kmake() {
    make -C "$kernel_src" O="$kernel_out" ARCH=arm64 CROSS_COMPILE="$cross" HOSTCC="$hostcc" "$@"
}
cat "$root/drivers/usb/stack.config" "$root/tests/qemu/kernel.config" > "$work/kernel.config"
kmake KCONFIG_ALLCONFIG="$work/kernel.config" allnoconfig
while IFS= read -r option; do
    case "$option" in
        CONFIG_*=y|CONFIG_*=m)
            if ! grep -Fxq "$option" "$kernel_out/.config"; then
                printf 'Missing required kernel option %s\n' "$option" >&2
                exit 1
            fi
            ;;
    esac
done < "$work/kernel.config"
# Compile the alternate bindings without registering their synthetic device IDs.
install -m 644 "$root/build/rendered/dma_reuse.c" "$kernel_src/drivers/misc/lean_dma_reuse.c"
install -m 644 "$root/build/rendered/usb_input_reuse.c" "$kernel_src/drivers/misc/lean_usb_input_reuse.c"
install -m 644 "$root/build/rendered/usb_command_reuse.c" "$kernel_src/drivers/misc/lean_usb_command_reuse.c"
kmake -j"$jobs" drivers/misc/lean_dma_reuse.o drivers/misc/lean_usb_input_reuse.o drivers/misc/lean_usb_command_reuse.o
# Link standalone modules against the same exports and configuration as the boot tests.
kmake -j"$jobs" Image modules
for package in lean-volume-buttons lean-usb-tablet lean-usb-descriptor lean-usb-bulk-loopback \
    lean-usb-bulk-fixture lean-usb-interrupt lean-usb-channel lean-usb-serial lean-usb-ecm lean-usb-hid ohci-usb; do
    kmake -j"$jobs" M="$root/build/usb/$package" modules
    test -s "$root/build/usb/$package/$package.ko"
done
for driver in edu_dma pl061_gpio sbsa_wdt pl031_rtc pl011_uart poll_spi ohci_usb usb_mouse \
    usb_lean_ecm usb_fixed_serial usb_tablet usb_descriptor usb_bulk_loopback usb_interrupt_commands usbcore \
    xhci-hcd xhci-plat-hcd libcomposite udc-core dummy_hcd usb_f_mass_storage usb_f_hid \
    usb-storage uas dwc3 dwc3-xilinx roles typec tcpm tcpci \
    usb_typec_fixture usb_dwc3_versal_fixture; do
    grep -Fq "/$driver.ko" "$kernel_out/modules.builtin"
done

build_initramfs() {
    entry=$1
    shift
    "${cross}gcc" -static -std=c11 -O2 -Wall -Wextra -Werror \
        "$root/tests/qemu/usb-host.c" "$@" -o "$work/$entry"
    cat > "$work/$entry.files" <<EOF
dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
dir /sys 0755 0 0
file /init $work/$entry 0755 0 0
EOF
    if [ "$entry" = init ]; then
        cat >> "$work/$entry.files" <<EOF
file /lean-usb-channel.ko $root/build/usb/lean-usb-channel/lean-usb-channel.ko 0644 0 0
file /usbhid.ko $kernel_out/drivers/hid/usbhid/usbhid.ko 0644 0 0
file /lean-usb-hid.ko $root/build/usb/lean-usb-hid/lean-usb-hid.ko 0644 0 0
EOF
    fi
    "$kernel_out/usr/gen_init_cpio" -t 0 "$work/$entry.files" > "$work/$entry.cpio"
}
build_initramfs init "$root/tests/qemu/init.c" "$root/tests/qemu/usb-system.c" "$root/tests/qemu/usb-bulk.c" "$root/tests/qemu/usb-network.c" "$root/tests/qemu/usb-sleep.c" \
    "$root/tests/qemu/usb-hid.c" "$root/tests/qemu/usb-channel.c"
build_initramfs dwc3-init "$root/tests/qemu/usb-dwc3.c" "$root/tests/qemu/usb-system.c"

dtb="$work/virt.dtb"
gpio=/pl061@9030000
usb_image="$work/usb-storage.img"
printf '%s' 'Lean USB data via OHCI' > "$usb_image"
truncate -s 1M "$usb_image"
# The two ends of the serial backend share one FIFO, providing a local echo.
[ -p "$work/usb-bulk.in" ] || mkfifo "$work/usb-bulk.in"
[ -L "$work/usb-bulk.out" ] || ln -s usb-bulk.in "$work/usb-bulk.out"
# The dump and boot use the same CPU, RAM and SMP topology.
set -- -accel tcg -cpu cortex-a57 -m 256M -smp 2 -nic none -device sbsa-gwdt \
    -object memory-backend-memfd,id=spi_regs,size=1M,share=on \
    -device ivshmem-plain,memdev=spi_regs \
    -device edu,addr=0x6,dma_mask=0xffffffff \
    -device pci-ohci,id=leanusb,addr=0x5,num-ports=3 \
    -device usb-mouse,bus=leanusb.0,port=2 \
    -device usb-hub,bus=leanusb.0,port=3 \
    -netdev hubport,id=lean_ecm_tx,hubid=17 -netdev hubport,id=lean_ecm_rx,hubid=17 \
    -device usb-net,bus=leanusb.0,port=3.5,netdev=lean_ecm_tx,mac=52:54:00:67:89:01,serial=LeanNetwork1,msos-desc=off \
    -device usb-net,bus=leanusb.0,port=3.6,netdev=lean_ecm_rx,mac=52:54:00:67:89:02,serial=LeanNetwork2,msos-desc=off \
    -device usb-kbd,bus=leanusb.0,port=3.3 \
    -device usb-tablet,bus=leanusb.0,port=3.4 \
    -chardev "pipe,id=lean_bulk_echo,path=$work/usb-bulk" \
    -device usb-serial,bus=leanusb.0,port=3.2,chardev=lean_bulk_echo \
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
if timeout --kill-after=5 "$qemu_timeout" python3 "$root/tests/qemu/usb-mouse-qmp.py" \
    "$qemu" -machine "$machine" "$@" -display none -monitor none -no-reboot \
    -kernel "$kernel_out/arch/arm64/boot/Image" -dtb "$dtb" \
    -initrd "$work/init.cpio" -append 'console=ttyAMA0 panic=1 suspend.pm_test_delay=0 rdinit=/init' \
    > "$log" 2>&1 &&
    grep -Fq 'concurrent IRQ-driven DMA round trips and rebind passed' "$log" &&
    grep -Fq 'LEAN DRIVER TEST PASS' "$log" &&
    grep -Fq 'Linux spi_sync loopback and timeout passed' "$log" &&
    grep -Fq 'the same evdev client received fresh input' "$log" &&
    grep -Fq 'volume-only HID mapping, disconnect and command rebind passed' "$log" &&
    grep -Fq 'packet I/O, concurrent queue, timeout, disconnect and handoff passed' "$log" &&
    grep -Fq 'live USB reset preserved the evdev client' "$log" &&
    grep -Fq 'USB mouse motion, button transitions, disconnect and rebind passed' "$log" &&
    grep -Fq 'absolute coordinates, wheel and button passed' "$log" &&
    grep -Fq 'generated control descriptor, rejection, disconnect and rebind passed' "$log" &&
    grep -Fq 'multi-packet raw TTY echo, hangup and interface handoff passed' "$log" &&
    grep -Fq 'isolated CDC Ethernet frames, rejection and rebind passed' "$log" &&
    grep -Fq 'generated bulk challenge and echo passed' "$log" &&
    grep -Fq 'OHCI interrupt URBs returned once on cancellation and PCI removal' "$log" &&
    grep -Fq 'OHCI port control, USB control and bulk transfers, and PCI rebind passed' "$log" &&
    grep -Fq 'interrupt OUT and IN commands passed' "$log" &&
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
        grep -Fq 'interrupt OUT and IN commands passed' "$log" &&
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
