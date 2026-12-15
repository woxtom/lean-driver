import Driver.Agent.Usb

open Driver.Usb

/-- The second function of the composite test gadget. The first function
    exports a disk. The HID function accepts a four-byte interrupt challenge
    and returns a four-byte report beginning with the two ASCII bytes RX. -/
def reportDevice : Commands.Device where
  id := { interfaceClass := byte 3, interfaceSubClass := byte 0, interfaceProtocol := byte 0,
          device := some ⟨word 0x1d6b, word 0x0104⟩, number := some (byte 1) }
  responseWidth := ⟨4, by decide⟩
  expectedTrace := [.interrupt 0x07 4 1500 [0x50, 0x69, 0x6e, 0x67], .interrupt 0x85 4 1500 []]
  validResponse b := b (idx 0) = 0x52 ∧ b (idx 1) = 0x58

def usbDevice : DeviceSpec := ⟨⟨"lean-usb-interrupt", by decide⟩, .commands, reportDevice⟩
