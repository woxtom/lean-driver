import UsbDevice

open Driver Driver.Usb

def usbDriver : VerifiedDriver usbDevice where
  fields := [
    .key .left (idx 0) (idx 0),
    .key .right (idx 0) (idx 1),
    .key .middle (idx 0) (idx 2),
    .key .side (idx 0) (idx 3),
    .key .extra (idx 0) (idx 4),
    .absolute16 .x (idx 1) (idx 2) ⟨32767, by decide⟩,
    .absolute16 .y (idx 3) (idx 4) ⟨32767, by decide⟩,
    .relative .wheel (idx 5)]
  correct := by intro bytes; rfl

-- Alternating button states, distinct little-endian coordinates, and a negative wheel delta.
#guard InputDriver.events (d := tablet) usbDriver 0
    [byte 0x15, byte 0x34, byte 0x12, byte 0x78, byte 0x56, byte 0xff] ==
  [.key .left true, .key .right false, .key .middle true, .key .side false,
   .key .extra true, .absolute .x 4660, .absolute .y 22136, .relative .wheel (-1), .sync]

-- A report missing its wheel byte is dropped.
#guard InputDriver.events (d := tablet) usbDriver 0
    [byte 0x15, byte 0x34, byte 0x12, byte 0x78, byte 0x56] == []

-- Coordinates beyond the declared maximum saturate on both axes.
#guard InputDriver.events (d := tablet) usbDriver 0
    [byte 0, byte 0, byte 0x80, byte 0xff, byte 0xff, byte 1] ==
  [.key .left false, .key .right false, .key .middle false, .key .side false,
   .key .extra false, .absolute .x 32767, .absolute .y 32767, .relative .wheel 1, .sync]

-- A report larger than the transfer capacity is dropped.
#guard InputDriver.events (d := tablet) usbDriver 0
    [byte 0, byte 0, byte 0, byte 0, byte 0, byte 0, byte 0, byte 0, byte 0] == []
