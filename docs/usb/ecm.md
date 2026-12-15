# Two-interface CDC Ethernet

The `cdc-ethernet` profile creates a Linux network interface for a fixed CDC ECM function. Select the `.ecm` constructor in Lean. The driver author supplies a symmetric receive and transmit frame policy. The framework supplies interface matching, the two-interface binding, endpoint checks, and the Linux USB networking hooks.

## Device contract

Import `Driver.Agent.Usb` and open `Driver.Usb`. The owner supplies an `Ecm.Device` and a top-level `usbDevice : DeviceSpec`. [Example device](../../examples/usb/ecm/UsbDevice.lean)

- `transport.id` is the pair of 16-bit vendor and product IDs. `control` and `data` are distinct 8-bit interface numbers in the active configuration. The control interface matches class, subclass and protocol `02/06/00` on alternate setting zero. Its functional descriptors must include a CDC header, a selected union linking this master to exactly one slave, and an Ethernet descriptor with a nonzero MAC string index and the declared segment size.
- The data interface uses class `0a` and exactly two alternate settings. Setting zero has no endpoints. `activeAlt` is a number from 1 through 255 with one bulk IN and one bulk OUT, in either descriptor order. Declare `rxEndpoint` and `txEndpoint` as endpoint **numbers** 1 through 15, without the direction bit. Each endpoint needs a nonzero maximum packet size. The selected pipes must point to those enabled descriptors after binding.
- `segment` is the maximum frame length including the Ethernet header and excluding the frame check sequence. This profile accepts segment sizes 82 through 1514. `expected : Nat → UInt16 → Bool` consumes the frame length and big-endian word at offsets 12 and 13. Define the acceptance predicate independently of the implementation. It must reject lengths outside 14 through `segment`, inclusive.

## Implement only UsbDriver.lean

Set `policy` and prove `correct` for **all** lengths and protocol words. Use `.any` to admit any two-byte field, including length fields, or `.only ⟨n, by decide⟩` for a single EtherType from 1536 through 65535. The same policy applies in both directions. For a segment of 1514 and the model `fun size tag => decide (14 ≤ size ∧ size ≤ 1514) && tag.toNat == 0x88b5` the complete driver is

```lean
import UsbDevice
open Driver.Usb

def usbDriver : VerifiedDriver usbDevice where
  policy := .only ⟨0x88b5, by decide⟩
  correct := by intro size protocol; rfl
```

For a model using just `decide (14 ≤ size ∧ size ≤ limit)`, set `policy := .any` and use `correct := by intro size protocol; exact Bool.and_true _` when the segment reduces to `limit`. A different predicate may require unfolding the model or a new profile. `Ecm.FrameDriver.forward usbDriver bytes` returns the original byte list on success and `none` on failure. Test the boundary lengths, the protocol in both byte orders, and a rejected frame.

## Linux behavior and limits

The native CDC parser selects the functional descriptors. Linux checks the MAC string, claims the data interface, selects the active alternate setting and manages receive filters. If a post-bind pipe check fails, the framework calls the paired native unbind. Native usbnet manages URBs, DMA, queueing, power management and interface teardown. The receive and transmit hooks read the word with a bounded copy that also works on non-linear packets. Receive rejection hands the packet back to usbnet to discard. Transmit rejection frees the packet once. For an accepted frame whose length is a multiple of the USB max packet size the binding requests a zero-length terminator. The device must support this behavior. Linux advertises a maximum MTU of `segment - 14`. A receive buffer of `segment + 1` bytes leaves room for a delimiter after a full-sized frame and stays independent of local MTU reductions. An overlong frame is rejected.

The [Lean results](../../Driver/Proofs/UsbEcm.lean) cover the normalized descriptor checks, the lowered length and protocol expression, and preservation and validity of forwarded bytes. They assume faithful native parsing and packet representation. They do not establish wire delivery, absence of malformed descriptor tails, hardware behavior or correctness of Linux networking. There is no VLAN decapsulation, custom aggregation, NCM, RNDIS, or class-specific power policy in this profile. A policy checking only the outer EtherType can discard ARP and IP traffic.

Enable the configuration in the package manifest. Linux's `cdc_ether` can match the same function and exports the reused binding. Arrange a deliberate handoff of the control interface on an isolated test device. A matching ID alone does not displace an existing driver.

The [QEMU fixture](../../tests/qemu/usb-network.c) connects two emulated USB Ethernet devices on a private hub without a host uplink. One uses the example policy, the other uses native CDC. It checks bidirectional bytes, rejection on both paths, a max-packet boundary, a 1514-byte frame, alternate settings and rebind. The [host tests](../../tests/host/usb-ecm.c) also inject descriptor, copy, claim and pipe failures.
