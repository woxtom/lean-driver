# USB bulk serial

The `serial` profile binds a single USB interface and registers one Linux USB serial port, exposed as `/dev/ttyUSB<N>`. It serves devices that accept raw bulk OUT data and report incoming bytes after a fixed prefix on each bulk IN packet. The decoder supplies the prefix length and proves that dropping it from each packet produces the model's expected payload.

Specify a vendor and product ID, the interface number and its class, subclass and protocol. The active alternate setting must have exactly two parsed endpoint descriptors, one bulk endpoint at the declared IN address and one at the declared OUT address. Choose endpoint numbers from 1–15 and packet sizes from 8, 16, 32, 64, 512 or 1024 bytes. Linux validates the descriptors for the connection speed. The profile checks the full endpoint address, bulk attributes and packet size in each direction. It accepts either descriptor order. Both endpoints must be enabled and the device's pipe lookup must resolve them to the entries on that interface. The model also selects an IN buffer of one to eight full packets.

## Author a driver

Import `Driver.Agent.Usb` and define a `Serial.Device` in `UsbDevice.lean`. Fill in its `transport` and give `expected` a function from one bounded packet to its payload bytes. Select `.serial` in `usbDevice`. In `UsbDriver.lean`, give `VerifiedDriver usbDevice` a `skip` value smaller than the IN packet size and prove `correct` for every packet, including packets that end inside the prefix. Use `skip := ⟨0, by decide⟩` for a wire format that delivers each packet unchanged.

The example binds QEMU's `usb-serial` device at `0403:6001`, interface zero with class fields `ff/ff/ff`. Its full-speed endpoints are IN `0x81` and OUT `0x02`, both with a 64-byte maximum packet. Each IN packet begins with a modem-status byte and a line-status byte. The decoder delivers the following bytes. A 256-byte IN buffer can receive four full packets at once. QEMU can use a socket character backend to exchange raw bytes with a test program. [Example device](../../examples/usb/serial/UsbDevice.lean) · [Example decoder](../../examples/usb/serial/UsbDriver.lean)

The complete two-byte decoder is

```lean
import UsbDevice

open Driver.Usb

def usbDriver : VerifiedDriver usbDevice where
  skip := ⟨2, by decide⟩
  correct := by
    intro ⟨bytes, _⟩
    cases bytes with
    | nil => rfl
    | cons _ rest => cases rest <;> rfl
```

## Linux behavior

`usb_serial_module_driver()` registers the USB interface wrapper and the serial driver. The USB wrapper disables its own `new_id` attribute. The USB serial bus has its own `new_id` path, so the probe calls `usb_match_id()` with the static table before accepting the current alternate setting. A dynamic entry cannot expand the binding beyond the modeled identity. The descriptor and endpoint checks run before Linux allocates the port and its URBs.

Linux's USB serial core owns the TTY, open and close, read URB submission and resubmission, bulk OUT queue and callbacks, disconnect and power management. The generated driver selects the generic throttle and unthrottle callbacks. The driver's receive hook runs in the generic bulk completion path on successful completions. It checks the reported actual length against the URB buffer length and the configured receive capacity, then walks the initialized prefix in USB packet-sized chunks. A short final packet contributes only the bytes present after its prefix. A zero-length or prefix-only packet contributes no bytes. The hook copies payload bytes into the TTY flip buffer and pushes it once after inserting data. The generic completion path handles USB errors and decides whether to resubmit.

Applications can set the TTY to raw mode for byte-oriented reads and writes. The profile supports byte streaming with the device's existing settings. It implements no vendor-specific initialization, baud rate, modem control, line-status reporting, or hardware flow-control protocol. Linux can drop receive bytes when the TTY flip buffer runs out of space.

## Verification

The Lean proofs cover admitted endpoint pairs, the receive-capacity bound, progress and bounds for each packet slice, ordered composition of the author-specified payload, and rejection of unsuccessful or oversized completions. The slice proof assumes Linux supplies the bytes initialized by a bulk URB and that successful USB transfers have only a possible final short packet. The C emitter and Linux USB and TTY cores remain outside the Lean proof. The host differential test executes the generated probe and receive code against Lean expectations for identity and descriptor mismatches, endpoint order, buffer limits, URB errors, and full and short packet boundaries. The harness also checks that the probe rejects disabled, missing, or misrouted endpoints. [Lean proofs](../../Driver/Proofs/UsbSerial.lean) · [Host differential test](../../tests/host/usb-serial.c)

The Linux reference is 7.1.8. The relevant contracts are in `drivers/usb/serial/{bus,generic,usb-serial}.c`, `include/linux/usb/serial.h` and `include/linux/tty_flip.h`.
