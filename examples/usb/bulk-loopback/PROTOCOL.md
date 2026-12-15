# Bulk loopback fixture

Implement a root-readable binary sysfs transaction for the emulated FTDI loopback device in the QEMU fixture. Use the Linux driver name `lean-usb-bulk-loopback`. This fixture assumes the serial peer echoes every transmitted byte. A physical device with the same identifiers may be attached to an entirely different peer.

## Device and interface

Match USB vendor `0x0403`, product `0x6001`, interface number 0. The interface class, subclass and protocol are all `0xff`. Use the current alternate setting. Require enabled bulk OUT endpoint 2 and bulk IN endpoint 1 on this interface. Reject the transaction before sending anything if either route is unavailable. Keep the serial and packet-channel drivers unbound during the test.

## Transaction on a read

| Step | Wire behavior | Success condition |
| --- | --- | --- |
| 1 | Send `9d 12 e7 68` to address `0x02` with a 1,000 ms timeout | All four bytes transferred |
| 2 | Request six bytes from address `0x81` with a 1,000 ms timeout | Two arbitrary status bytes followed by the exact four challenge bytes |

Return all six bytes, including the two status bytes. The first error stops the sequence. Publish no bytes on an error, short transfer or incorrect echo. Do not replay within a read. A new offset-zero read may repeat the entire transaction after any outcome.

| Reply in hexadecimal | Result |
| --- | --- |
| `00 00 9d 12 e7 68` | Accept |
| `ff 81 9d 12 e7 68` | Accept |
| `ff 81 9d 12 e7 69` | Reject with `EBADMSG` |
| `ff 81 9d 12 e7` | Reject with `EREMOTEIO` |

Use the `commands` profile's read admission and EOF behavior. Check that a second read after success returns EOF and that rewinding to offset zero permits a fresh exchange.
