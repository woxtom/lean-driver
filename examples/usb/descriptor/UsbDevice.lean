import Driver.Agent.Usb

open Driver Driver.Usb

/-- A diagnostic interface on QEMU's keyboard. Return its 18-byte device
descriptor only when the length and descriptor type fields are correct. -/
def keyboard : Commands.Device where
  id := { interfaceClass := byte 3, interfaceSubClass := byte 1, interfaceProtocol := byte 1,
          device := some ⟨word 0x0627, word 0x0001⟩ }
  responseWidth := ⟨18, by decide⟩
  expectedTrace := [.control (byte 0x80) (byte 6) (word 0x0100) (.fixed (word 0)) 18 1000 []]
  validResponse b := b (idx 0) = 18 ∧ b (idx 1) = 1

def usbDevice : DeviceSpec := ⟨⟨"lean-usb-descriptor", by decide⟩, .commands, keyboard⟩
