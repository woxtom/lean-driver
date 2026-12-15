import Driver.Agent.Usb

open Driver Driver.Usb

/-- A vendor remote, interface two. Its interrupt IN endpoint three sends
one byte. Bits seven and three are independent volume keys. -/
def remote : InputDevice where
  stream := {
    id := { interfaceClass := byte 255, interfaceSubClass := byte 0, interfaceProtocol := byte 1,
            device := some ⟨word 0xfeed, word 0x4567⟩, number := some (byte 2) }
    endpoint := { minPacketBytes := ⟨1, by decide⟩, number := some ⟨3, by decide⟩ }
    capacity := ⟨1, by decide⟩ }
  expected b := [.key .volumeUp ((b (idx 0)).toNat.testBit 7),
                 .key .volumeDown ((b (idx 0)).toNat.testBit 3), .sync]

def usbDevice : DeviceSpec := ⟨⟨"lean-volume-buttons", by decide⟩, .interruptInput, remote⟩
