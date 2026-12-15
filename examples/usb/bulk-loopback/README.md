# QEMU USB bulk loopback

`UsbDevice.lean` describes a fixed challenge and echo on QEMU's FTDI-style `usb-serial` device (`0403:6001`, interface 0). `UsbDriver.lean` sends `9d 12 e7 68` to bulk OUT endpoint `0x02` and reads six bytes from bulk IN endpoint `0x81`. The driver checks all four echoed bytes and includes the two modem status bytes in the returned response.

Build the driver from the repository root.

```sh
scripts/usb-driver build examples/usb/bulk-loopback
```

The QEMU suite attaches `usb-serial` behind the external OHCI hub at port `3.2`. The test kernel leaves `CONFIG_USB_SERIAL` disabled so the generated driver can claim the interface. The pipe chardev's input and output refer to one FIFO, so bytes written by the emulated device become its serial input.

```sh
mkfifo usb-bulk.in
ln -s usb-bulk.in usb-bulk.out
```

Use these QEMU device options with the guest's boot options.

```text
-device pci-ohci,id=leanusb,addr=0x5,num-ports=3 \
-device usb-hub,bus=leanusb.0,port=3 \
-chardev pipe,id=lean_bulk_echo,path=usb-bulk \
-device usb-serial,bus=leanusb.0,port=3.2,chardev=lean_bulk_echo
```

When the generated driver binds, a root read of the interface's `command_response` attribute at offset zero requests a fresh exchange. A successful read returns exactly six bytes. For example, with the device on USB bus 1, run `od -An -tx1 /sys/bus/usb/drivers/lean-usb-bulk-loopback/1-3.2:1.0/command_response`.
