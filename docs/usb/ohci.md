# PCI OHCI root ports

Use `.ohci` only for a controller compatible with the standard little-endian OHCI root-port register bank and the Linux OHCI engine. An interface device connected to that controller needs a peripheral profile.

The model is a `Driver.Hardware.OHCI.PciDevice`. Its `id` contains numeric PCI vendor, device, subvendor and subdevice fields (`UInt16`) and a 24-bit class code. The standard OHCI programming interface uses class code `0x0c0310`. Set `relaxedTiming` only for hardware or emulation requiring the QEMU timing quirk. The existing `Hardware.OHCI.qemuPci` value selects the emulated test device.

```lean
import UsbDevice

open Driver.Usb

def usbDriver : VerifiedDriver usbDevice := standardOhci
```

This reuses the certified program for the standardized port bank. See [the full package](../../examples/usb/ohci). A different bank or scheduling engine needs a framework extension.

For an alternative implementation on this same bank, an `OhciDriver` supplies `body : RootPortOp → Stmt` and `valid`, a proof of `ValidRootPortBodies` over `Hardware.OHCI.rootHub`. The framework guards the request and supplies the controller lock. The two callbacks receive the one-based port index and number of ports in slots 0 and 1. Slot 2 holds the requested change feature for `.acknowledgeChange`. No DMA, transfer queues or sleeping operations belong in these bodies.

- `.getStatus` reads the 32-bit word at offset `0x54 + 4 * (port - 1)` and returns it without changing any port.
- `.acknowledgeChange` writes exactly the selected W1C bit (feature 16..20) to that word and returns zero. Every other bit on every port must be unchanged.
- The model assumes the mapped port window, at most 15 ports, and valid 32-bit arguments. The shared guard rejects port zero, out-of-range ports and unsupported change features with `-EPIPE`. The lowering theorem covers the guarded C-subset callback.

The trusted wrapper checks PCI resources, native callback presence and the HCD ABI and delegates all other requests. Hardware IRQs, DMA scheduling, port state changes outside these transactions, device lifecycle and the native engine remain external assumptions. This profile depends on the matching OHCI kernel source header. Kbuild supplies its include path automatically. Disable competing bindings in a test kernel. Validate root port reads, W1C, enumeration and PCI rebind with a real transfer, as in the QEMU suite.
