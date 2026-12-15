import Driver.Agent.Usb

open Driver Driver.Usb

/-- QEMU's USB serial device presents an FTDI interface. The looped-back
challenge follows the two modem status bytes in the bulk IN packet. -/
def serialLoopback : Commands.Device where
  id := { interfaceClass := byte 0xff, interfaceSubClass := byte 0xff,
          interfaceProtocol := byte 0xff, device := some ⟨word 0x0403, word 0x6001⟩,
          number := some (byte 0) }
  responseWidth := ⟨6, by decide⟩
  expectedTrace := [.bulk 0x02 4 1000 [0x9d, 0x12, 0xe7, 0x68], .bulk 0x81 6 1000 []]
  validResponse b := b (idx 2) = 0x9d ∧ b (idx 3) = 0x12 ∧
    b (idx 4) = 0xe7 ∧ b (idx 5) = 0x68

def usbDevice : DeviceSpec := ⟨⟨"lean-usb-bulk-loopback", by decide⟩, .commands, serialLoopback⟩
