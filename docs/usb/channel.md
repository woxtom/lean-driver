# USB bulk packet channel

Choose `packet-channel` for devices that expose one bulk packet at a time to a user program. The program uses blocking `read` and `write` on a numbered character device. The driver can strip a fixed number of status bytes from IN and prepend a fixed header to OUT. Multiple calls may run concurrently. For a byte stream with TTY semantics see [serial](serial.md).

## Device model

The device owner supplies a `Channel.Device` in `UsbDevice.lean` and chooses `.channel` in `usbDevice`. Keep this file unchanged when implementing the driver.

- `transport` is a `Bulk.Pair`. Set `id` to `⟨⟨word vendor, word product⟩, ⟨byte class, byte subclass, byte protocol⟩, byte interfaceNumber⟩`. Use endpoint **numbers** 1–15 for `rxEndpoint` and `txEndpoint`, omitting the direction bit. Each of `rxPacketSize` and `txPacketSize` may be 8, 16, 32, 64, 512 or 1024 bytes as appropriate for the device speed. The active alternate setting must have exactly these two enabled bulk endpoints in either order, with both pipe lookups resolving to the interface's descriptors.
- `node` is a lowercase ASCII name of at most 16 characters beginning with a letter. Following characters may also be digits, hyphens or underscores. Linux appends the dynamic minor in decimal to form `/dev/<node>N` on systems with devtmpfs. Enable `CONFIG_USB` and `CONFIG_USB_DYNAMIC_MINORS=y`. Compilation checks the latter to avoid claiming a static minor range.
- `depth` selects 1–16 simultaneous requests per binding across all files and both directions. `timeout` selects 1–60000 milliseconds for the completion wait after submission. Use `⟨value, by decide⟩` for checked fields.
- `expectedIn` maps a `Bulk.Packet transport.rxPacketSize.val` to its payload. Its `packet.val` is the initialized `List UInt8`, possibly empty. `expectedOut` maps a `List UInt8` of user bytes to a wire packet. Describe the protocol independently of its implementation.

## Author the driver

A `Channel.PacketDriver` supplies `skip` strictly below the IN packet size and `header` shorter than the OUT packet size. The default header is empty. For example, `header := [byte 0x55, byte 0xa3]` adds two fixed bytes. The default `headerFits` proof uses `by decide`. Prove `packet.val.drop skip.val = channel.expectedIn packet` for every bounded packet, including ones shorter than the prefix. Prove `header ++ bytes = channel.expectedOut bytes` for all lists, including the empty list. For a specification written directly with `drop` and list constructors, `by intro x; rfl` often suffices for each proof.

The [QEMU FTDI example](../../examples/usb/packet-channel/UsbDevice.lean) specifies two IN status bytes by pattern matching and raw OUT data. Its four slots share a 1000 ms timeout setting. The full [driver](../../examples/usb/packet-channel/UsbDriver.lean) is

```lean
import UsbDevice

open Driver.Usb

def usbDriver : VerifiedDriver usbDevice where
  skip := ⟨2, by decide⟩
  header := []
  receiveCorrect := by
    intro ⟨bytes, _⟩
    cases bytes with
    | nil => rfl
    | cons _ rest => cases rest <;> rfl
  sendCorrect := by intro bytes; rfl

#guard usbDriver.outgoing [7, 8] == some [7, 8]
#guard usbDriver.incoming 0 4 [0x11, 0x22, 7, 8, 9] == some [7, 8]
#guard usbDriver.incoming 0 2 [0x11, 0x22] == none
#guard usbDriver.incoming (-32) 4 [0x11, 0x22, 7, 8] == none
```

## Application contract

- `usbDriver.rxLimit` is the IN packet size minus `skip`. Supply at least that much space per nonempty read. One successful read returns the payload of one received packet. A short or status-only packet with no payload returns `-ENODATA`. `incoming status actual buffer` inspects only the initialized prefix and rejects errors, invalid lengths and empty payloads.
- `usbDriver.txLimit` is the OUT packet size minus the header length. A nonempty write accepts 1 through `txLimit` bytes, sends one packet without an extra zero-length packet and returns the user byte count on success. `outgoing bytes` returns the corresponding wire packet or `none` when no transfer is allowed.
- A zero-length call on a live binding returns zero without submitting. For nonempty calls, an invalid size gives `-EMSGSIZE`, then `O_NONBLOCK` is rejected with `-EOPNOTSUPP`. A full queue returns `-EAGAIN`. The bound counts admitted transfers. Allocation and user copies can occur outside the queue.
- Timeout gives `-ETIMEDOUT`, interruption after submission gives `-EINTR`, overrun gives `-EOVERFLOW` and a short OUT gives `-EIO`. The wait timeout excludes admission and synchronous cancellation. USB failures propagate. An error after submission can occur after the device acted. The driver performs no retries. Serialize dependent transactions in the application. A write carries no guarantee of a corresponding read or cross-client completion order.
- During unplug an in-flight operation can see a transport error or `-ENODEV`. After disconnect the old file stays dead even if the same minor is reused. Reopen on a new binding. This profile has no custom suspend or reset callbacks. Linux may unbind and reprobe. There is no ioctl, poll, per-open stream parser, initialization protocol or user-selected URB callback.

## Verification and ownership

The [packet proofs](../../Driver/Proofs/UsbChannel.lean) link valid transfers to the device functions and bound payloads. The [queue proofs](../../Driver/Proofs/UsbBulkQueue.lean) preserve the model's configured depth, reject stale tickets and close admission during removal. The drain construction assumes transport callbacks and waiters can run. The template supplies the registry, file references, per-request DMA-safe buffer, USB anchor, atomic completion and synchronous cancellation. Linux maps buffers for DMA. See the [lifetime contract](bulk-lifetime.md) for ordering and trust assumptions.

The [host harness](../../tests/host/usb-channel.c) exercises the emitted code against Lean, including an asymmetric pair and a nonempty header. The guest binds the example to QEMU's USB serial adapter, tests data and concurrent operations, then unbinds with files open. The C template, Linux implementation, scheduling and physical device behavior remain outside the Lean proof.
