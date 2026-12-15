# USB synchronous commands

The `commands` profile binds one USB interface and exposes a fixed command/response transaction. A transaction runs up to four outbound operations in order, then receives one exact-length input response. The device model specifies the interface match, expected transfer trace, response width and predicate over the received bytes. The driver supplies the operations and finite byte checks, with Lean proofs that the operations match the trace and that a full response passes the checks exactly when it satisfies the predicate. A concrete sample must also pass the checks. This rules out contradictory checks that reject all responses.

Mix control, bulk and interrupt operations in a single transaction. Control OUT targets the interface with a class or vendor request, with or without a data stage. Control IN supports standard device requests and standard, class or vendor interface requests. Linux supplies the bound interface number. Bulk and interrupt operations support either direction on endpoints 1–15. Each OUT has a fixed payload of 0–512 bytes and the response is 1–512 bytes. Each call has its own timeout of 1–60,000 ms. An empty bulk or interrupt payload submits a zero-length transfer. Bulk OUT uses ordinary `usb_bulk_msg` framing.

## Author a driver

Use `Driver.Agent.Usb` for the authoring interface. Checked constructors `Driver.Usb.byte`, `word` and `idx` reject values that would otherwise wrap when used as bounded numerals. The example reads the device descriptor through QEMU's boot keyboard interface and checks the two header bytes. Supply the matching and wire fields from the device protocol for a different device.

The device owner defines the model in `UsbDevice.lean`.

```lean
import Driver.Agent.Usb

open Driver.Usb
open Driver.Usb.Commands

def model : Device where
  id := { interfaceClass := byte 3, interfaceSubClass := byte 1, interfaceProtocol := byte 1,
          device := some ⟨word 0x0627, word 0x0001⟩ }
  responseWidth := ⟨18, by decide⟩
  expectedTrace := [.control (byte 0x80) (byte 0x06) (word 0x0100) (.fixed (word 0)) 18 1000 []]
  validResponse b := b (idx 0) = byte 18 ∧ b (idx 1) = byte 1

def usbDevice : DeviceSpec := ⟨⟨"lean-usb-descriptor", by decide⟩, .commands, model⟩
```

The author implements this model in `UsbDriver.lean`.

```lean
import UsbDevice

open Driver.Usb
open Driver.Usb.Commands

def usbDriver : VerifiedDriver usbDevice where
  profile := {
    response := .control ⟨.device (word 0), byte 0x06, word 0x0100, ⟨1000, by decide⟩⟩ }
  traceCorrect := by decide
  checks := ⟨[⟨idx 0, byte 18⟩, ⟨idx 1, byte 1⟩], by decide⟩
  responseCorrect := by
    intro b
    simp [checksPass, ByteCheck.accepts, byte, usbDevice, model]
```

The generated sample uses the first required value at each checked offset and zero elsewhere. The default `feasible` proof uses `by decide`. For a model with no response checks, specify `validResponse _ := True` and `checks := ⟨[], by decide⟩`. Model acceptance precisely. A response predicate that needs arithmetic, a checksum or comparisons between offsets requires an extension to the byte-test language.

| Operation in the program | Wire request in `expectedTrace` |
| --- | --- |
| `.control ⟨.interfaceClass, byte r, word v, timeout⟩ payload` as an OUT | `.control 0x21 r v .interfaceNumber length timeoutMs bytes` |
| `.control ⟨.interfaceVendor, byte r, word v, timeout⟩ payload` as an OUT | `.control 0x41 r v .interfaceNumber length timeoutMs bytes` |
| `.control ⟨.interface .vendor, byte r, word v, timeout⟩` as the response | `.control 0xc1 r v .interfaceNumber width timeoutMs []`. The `.standard` and `.classSpecific` values use 0x81 and 0xa1. |
| `.control ⟨.device (word index), byte r, word v, timeout⟩` as the response | `.control 0x80 r v (.fixed index) width timeoutMs []` |
| `.bulk ⟨⟨2, by decide⟩⟩ timeout payload` as an OUT | `.bulk 2 length timeoutMs bytes` |
| `.bulk ⟨⟨1, by decide⟩⟩ timeout` as the response | `.bulk 0x81 width timeoutMs []` |
| `.interrupt ⟨⟨7, by decide⟩⟩ timeout payload` as an OUT | `.interrupt 0x07 length timeoutMs bytes` |
| `.interrupt ⟨⟨5, by decide⟩⟩ timeout` as the response | `.interrupt 0x85 width timeoutMs []` |

Here `timeout : Interface.TimeoutMs := ⟨timeoutMs, by decide⟩`, `payload : Commands.Payload := ⟨bytes, by decide⟩` and `profile.setup := ⟨[first, second], by decide⟩` for two outputs. Omit the setup field when there are no outputs. Each occurrence has its own result, even if two wire requests are identical.

Use the endpoint **number** in `Input.bulk`, `Output.bulk`, `Input.interrupt` and `Output.interrupt`. Give `expectedTrace` the complete **address** with bit 7 set for IN. Compare the [bulk loopback](../../examples/usb/bulk-loopback) with the [interrupt model](../../examples/usb/interrupt-command/UsbDevice.lean) and [driver](../../examples/usb/interrupt-command/UsbDriver.lean). The latter sends `Ping` to 0x07 and checks the first two bytes of a four-byte reply from 0x85. The default proof of `compatible` checks `profile.consistentEndpoints`. A single address cannot switch between bulk and interrupt during this transaction. Opposite directions can use the same number.

### Validate the route

`usbDriver.profile.preflight` takes a list of `Interface.Endpoint` values whose fields are address, attributes, raw maximum packet size and interval. For example, `⟨0x85, 3, 8, 4⟩` describes interrupt IN endpoint 5 with eight packet bytes. The list represents enabled endpoints on the active setting that the device's pipe table routes to this interface. A driver can add `#guard usbDriver.profile.preflight [⟨0x85, 3, 8, 4⟩, ⟨0x07, 3, 8, 4⟩]` for the interrupt example. The binding checks the type and direction of each required endpoint at probe and before the first transfer, including endpoints used only at the end. Interrupt requests require nonzero `bInterval`, positive `wMaxPacketSize & 0x7ff` and room for the entire request in one packet. Each repeated request is checked with its own width. Bulk can span packets.

An interrupt command performs a synchronous transfer. It offers no scheduling guarantee. For a continuously resubmitted interrupt IN stream with Linux Input reporting, use [interrupt-input](input.md).

## Linux read ABI and lifecycle

The module creates the root-readable binary attribute `/sys/bus/usb/devices/<interface>/command_response`. Read from offset zero with a buffer at least as large as the device model's response. Each admitted offset-zero read runs the transaction once. A successful read returns exactly the response width, followed by EOF when the file position advances. A new open or an offset-zero `pread` can trigger a new transaction. Zero-byte reads and positive offsets return EOF. A smaller nonempty offset-zero read returns `EINVAL` before issuing a USB request.

| Condition | Result |
| --- | --- |
| Device lock held by another reader or core operation | `EBUSY` |
| Device unavailable or a required endpoint fails route, type, interval or width checks | `ENODEV` before the transaction |
| USB transfer error | Underlying Linux errno |
| Successful transfer shorter than the specified length | `EREMOTEIO` |
| Impossible actual length reported by the transport | `EOVERFLOW` |
| Exact response fails a declared byte check | `EBADMSG` |

The first failed transfer stops the sequence. An earlier successful OUT may already have changed the device. A retry from offset zero starts the entire sequence again, so the protocol defines whether a retry is appropriate. The module's static interface match controls binding and it disables dynamic IDs.

The callback acquires the USB device lock with `usb_trylock_device`, holds it through all transfers, and releases it before returning. Linux uses that same lock for interface binding, unbind and configuration changes. A reader whose lock acquisition loses to unbind returns immediately. Disconnect removes the attribute and kernfs waits for active callbacks to leave. Physical removal can still cause the in-flight USB transfer to fail. Blocking USB APIs handle completion and cancellation of their internal URBs before returning. The driver needs only one temporary kmalloc-backed DMA buffer per admitted read and publishes data into the sysfs buffer only after exact completion and response checks. The module uses usbcore's defaults for interface drivers without runtime PM callbacks. Linux can unbind and later rebind it across system sleep or reset.

## Linux 7.1.8 API contracts

| Kernel API | Consequence for this profile |
| --- | --- |
| `usb_control_msg` | Uses the endpoint-zero pipe, host-order request fields and a DMA-capable data buffer for nonzero lengths. It returns the transferred byte count or a negative errno. That count lets the driver distinguish a short OUT from a full one. |
| `usb_control_msg_send`, `usb_control_msg_recv` | These convenience wrappers stage their own DMA buffers. Send maps both full and short success to zero. Receive copies only an exact positive-length reply and returns `-EREMOTEIO` for a mismatch. The shared control lowering uses the counted API for both directions. |
| `usb_bulk_msg`, `usb_interrupt_msg` | These calls return status and report an actual length separately. Allocate a DMA-capable buffer and initialize the length output since early failures may leave it unwritten. The bulk helper can dispatch an interrupt URB when given an interrupt endpoint. In Linux 7.1.8 the interrupt helper calls the bulk helper. The generated driver validates the requested transfer type independently before dispatch. |
| `usb_bulk_msg_killable` | Exposes a killable wait and permits an unbounded wait with a nonpositive timeout. This profile selects the ordinary finite blocking API. |
| `usb_get_descriptor`, `usb_get_status`, `usb_clear_halt` | Descriptor helpers may retry, status helpers have request-specific decoding, and clearing halt also resets host endpoint state. The emitted transaction makes only its declared transfers, with their chosen wait limits. |
| `usb_set_interface`, `usb_driver_claim_interface`, `usb_submit_urb` | Alternate-setting changes, sibling ownership and explicit URBs require their own lifetime and cancellation rules. See [Linux interface-driver contracts](linux-contracts.md). |

USB's 60,000 ms cap bounds each requested wait. Submission, scheduling, timeout cleanup and device-specific USB quirks can add latency. The pinned source paths are `drivers/usb/core/{message,driver,config,hub,urb}.c`, `include/linux/{usb,sysfs}.h`, and `fs/{sysfs,kernfs}` in Linux 7.1.8.

## What is checked

`Driver/Proofs/UsbCommands.lean` connects successful publication to the declared attempted call trace, exact transfer lengths, the initialized response prefix and the author-proved byte predicate. It also proves buffer capacity bounds, read admission and a unique transfer type for each required address. At the routed-endpoint boundary, `CommandDriver.missingEndpoint` proves a missing requirement gives `-ENODEV` and an empty trace. `CommandDriver.transacted` proves success requires all routes, the exact trace and a valid response. These results operate at the Lean transport contract. The C emitter, Linux lock and sysfs lifetimes, USB core/HCD reporting of initialized bytes, and the physical device are trust boundaries. The host differential harness checks the generated transfer sequence, address validation, errno and publication behavior with mocked Linux transport calls. ARM64 QEMU exercises the generated driver against an emulated keyboard, a bulk peer and a composite disk/HID gadget. The interrupt exchange covers both directions, a short reply, a malformed reply and recovery.
