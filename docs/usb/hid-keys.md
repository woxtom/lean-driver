# USB HID to Linux keys

Choose the `hid-keys` profile (`.hidKeys` in Lean) when Linux can parse the HID report descriptor and only a small, fixed set of keys or buttons should be exposed. Native USB HID discovers the endpoints and transfers reports. HID Input supplies the parsed usages. The generated policy runs during input setup, before the first user opens evdev.

## Model supplied by the device owner

Import `Driver.Agent.Usb` and open `Driver Driver.Usb`. A `HidKeys.Device` declares the exact 16-bit vendor and product pair in `id`, an 8-bit interface `number` and `expected : Nat → Option Input.Key`. The [example model](../../examples/usb/hid-keys/UsbDevice.lean) gives a USB keyboard a two-button volume policy. Use a device whose active configuration has one interface in the generic USB HID group. The HID ID table can affect all interfaces sharing a VID/PID during fallback selection. The probe rechecks the transport, group, device identity and interface even for dynamic matches. Avoid this profile for composite devices.

A usage is the **full 32-bit number** `page * 65536 + id`. Use a nonzero low word. Allowed pages are keyboard (7, IDs from 4), button (9), consumer (12) and vendor-defined (0xff00 through 0xffff). Use `HidKeys.usage page id` for checked literals. For example, `HidKeys.usage 0xff01 6` produces `0xff010006` without truncating either half. The initial mapping is a partial function on usages. `none` suppresses an unlisted usage. The policy applies across reports and applications on this interface. Use only inputs that have ordinary key press and release semantics. The hook accepts non-relative input arrays and non-relative variables with logical range 0 through 1. It ignores other fields and key bits already reserved on the same input device.

## Implement UsbDriver.lean

Set `mappings` to a list of `HidKeys.Mapping` entries. Each entry contains a checked usage and one of `.left`, `.right`, `.middle`, `.side`, `.extra`, `.volumeUp` or `.volumeDown`. The defaults prove that there are one through seven entries, every usage is unique, and each key is used once. Supply `correct` for every possible natural number including unmatched ones. The function `HidKeys.lookup usage mappings` compares the usage for equality in list order and returns the first match or `none`. List entries in the same order as the owner's chain of `if` expressions for a definitional proof.

```lean
import UsbDevice
open Driver Driver.Usb

def usbDriver : VerifiedDriver usbDevice where
  mappings := [⟨HidKeys.usage 7 4, .volumeUp⟩,
               ⟨HidKeys.usage 7 5, .volumeDown⟩]
  correct := by intro usage; rfl

#guard usbDriver.assign 0x70004 {} [] == some .volumeUp
#guard usbDriver.assign 0x70006 {} [] == none
#guard usbDriver.assign 0x70005 {} [.volumeDown] == none
```

`assign` takes the usage, a `HidKeys.Field` and the keys already reserved on this input device. The default `{}` field is an input array. Try `{ relative := true }` or `{ variableValue := true, logicalMax := 255 }` for rejection cases.

## Binding and proof limits

The framework uses HID Input and requires every declared key to appear in the input capability bitmaps after parsing. If a required capability is absent, it stops the transport and refuses the binding. Matching a HID ID alone does not guarantee a usable Input device. Linux can also match other drivers for this ID. Coordinate the binding on an isolated test device. The HID module depends on the native `usbhid` driver.

[Lean proofs](../../Driver/Proofs/UsbHidKeys.lean) cover the lowered lookup, field eligibility, absence of shadowed entries and uniqueness of selected keys. This is the initial mapping policy. Native parsing, any descriptor quirks, event values, hardware behavior, callback scheduling and evdev delivery are trusted. Linux keymap ioctls may change mappings later. The profile has no descriptor fixup, raw report rewriting, output, feature protocol, or per-report state. See the [HID contract reference](hid.md) for the distinction between the USB and HID buses.

The [QEMU check](../../tests/qemu/usb-hid.c) loads `usbhid.ko` and the generated module. It hands a keyboard from the command driver to USB HID, checks the initial evdev key bitmap and press/release values for A and B while suppressing C, then disconnects with an open client and hands the keyboard back.
