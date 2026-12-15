# Fixed interrupt reports to Linux Input

Use the `.interruptInput` profile for one interface with a single interrupt IN stream and one synchronization event per decoded frame. The device model contains `stream : InterruptStream` and `expected : ByteView stream.width → List Input.Event`. A byte view is a function from a bounded index to an initialized byte. A C callback and an Input capability table are both derived from the same field list.

## Device contract

| Field | Meaning |
| --- | --- |
| `stream.id` | Supply `interfaceClass`, `interfaceSubClass`, `interfaceProtocol` using `byte`. Optional `device := some ⟨word vendor, word product⟩` and `number := some (byte interfaceNumber)` constrain the match. A vendor-specific **device class** needs a vendor match. Supply VID/PID for a device-specific protocol. |
| `stream.endpoint` | `{ minPacketBytes := ⟨width, by decide⟩, number := some ⟨endpointNumber, by decide⟩ }`. Omit `number` to select the first qualifying endpoint. Number 1..15 excludes direction, so IN address 0x83 is number 3. Width 1..2047 is the prefix decoded on every accepted packet. The active alternate setting must provide a nonzero interval and enough bytes in one packet. |
| `stream.capacity` | `⟨n, by decide⟩` with width ≤ n ≤ 2047. Linux requests the smaller of the capacity and the endpoint packet size. Only use this profile when that can hold the actual report and extra bytes are safe to ignore. |
| `stream.setup` | Optional ordered list of class or vendor interface OUTs without data. Use `Interface.ControlRequest.interfaceOutNoData .classSpecific (byte 0x0b) (word 0) ⟨1000, by decide⟩` for HID SET_PROTOCOL Boot. The interface supplies the index. The last argument is a timeout in 1..60000 ms. The helper also accepts `.vendor`. Setup must preserve the selected interface and endpoints. |
| `expected b` | List the events in protocol order and finish with `.sync`. A bit read is `(b (idx 0)).toNat.testBit 7`. A signed byte is `Input.signedByte (b (idx 1)).toNat`. Bytes above 127 represent negative values. |

## Driver obligation

Define `usbDriver` in the [two-file package](README.md). For the [volume remote](../../examples/usb/volume-buttons/UsbDevice.lean), bit seven means volume up and bit three means volume down. This is the entire driver.

```lean
import UsbDevice

open Driver Driver.Usb

def usbDriver : VerifiedDriver usbDevice where
  fields := [.key .volumeUp (idx 0) (idx 7), .key .volumeDown (idx 0) (idx 3)]
  correct := by intro bytes; rfl
```

| Field constructor | Supported codes | Meaning |
| --- | --- | --- |
| `.key code (idx byteOffset) (idx bitIndex)` | `.left`, `.right`, `.middle`, `.side`, `.extra`, `.volumeUp`, `.volumeDown` | Bit 0 is least significant. A set bit means pressed. |
| `.relative axis (idx byteOffset)` | `.x`, `.y`, `.wheel` | Signed 8-bit relative delta. |
| `.absolute16 axis (idx lo) (idx hi) ⟨limit, by decide⟩` | `.x`, `.y`, `.pressure` | Report `.absolute axis (min (low + high * 256) limit)` in 0..limit. Set the same maximum in Linux. The low and high byte positions are independent. Choose a limit in 1..65535. |

All fields reporting the same absolute axis must use the same maximum. The default `absoluteMaximumConsistent` proof checks literal field lists with `by decide`. The field list omits `.sync`. The framework adds it. Prove `∀ b, Input.frame fields b = model.expected b`. Definitional equality often suffices. If the model uses a different expression, prove the expressions agree on every view. The [volume example](../../examples/usb/volume-buttons) uses distinct bit positions. The decoder models events offered to Input. Linux may filter repeated state or zero motion.

## Execution contract

Probe checks the endpoint and runs the setup list. Opening starts one URB. Submission transfers the buffer to usbcore until completion. The completion callback may read only the successful initialized prefix and may never sleep. The transport drops short, oversized or error completions. It resubmits while open except on unlink, shutdown, stall or submission failure. There is no automatic endpoint stall recovery. Close, suspend, pre-reset and disconnect stop further submissions before waiting for completion and callback tails to drain. Resume revalidates the selected endpoint. Post-reset and reset-resume also replay setup. Setup must be safe to repeat. Only an open client may restart. The profile leaves runtime autosuspend disabled. Usbcore and the host controller own DMA mapping and hardware interrupts.

Use `InputDriver.events (d := model) usbDriver status bytes` as a pure packet oracle. Supply `status : Int` and `bytes : List UInt8` containing only the initialized bytes. The result is a `List Input.Event`. For example, `#guard InputDriver.events (d := model) usbDriver 0 [] == []` checks that an empty successful completion delivers nothing. See [the tablet](../../examples/usb/tablet/UsbDriver.lean) for valid, short, saturated and oversized reports. The delivery and rejection theorems cover the bounded decoder and success decision. The scheduling theorems assume serialized process callbacks and the USB submission, completion and cancellation contract. Use [the lifecycle reference](linux-contracts.md) for Linux-side assumptions. A generic HID parser, arbitrary report IDs, multi-touch state, unrelated output endpoints or concurrent URB queues need another composition.
