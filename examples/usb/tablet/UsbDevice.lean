import Driver.Agent.Usb

open Driver Driver.Usb

/-- QEMU USB tablet. Its interrupt endpoint reports five button bits,
two unsigned little-endian axes with logical range 0..32767, and a
signed wheel delta. Saturate a corrupt coordinate at the advertised limit. -/
def tablet : InputDevice where
  stream := {
    id := { interfaceClass := byte 3, interfaceSubClass := byte 0, interfaceProtocol := byte 0,
            device := some ⟨word 0x0627, word 0x0001⟩, number := some (byte 0) }
    endpoint := { minPacketBytes := ⟨6, by decide⟩, number := some ⟨1, by decide⟩ }
    capacity := ⟨8, by decide⟩ }
  expected b :=
    let buttons := (b (idx 0)).toNat
    let x := (b (idx 1)).toNat + (b (idx 2)).toNat * 256
    let y := (b (idx 3)).toNat + (b (idx 4)).toNat * 256
    [.key .left (buttons.testBit 0), .key .right (buttons.testBit 1),
     .key .middle (buttons.testBit 2), .key .side (buttons.testBit 3),
     .key .extra (buttons.testBit 4), .absolute .x (min x 32767),
     .absolute .y (min y 32767), .relative .wheel (Input.signedByte (b (idx 5)).toNat), .sync]

def usbDevice : DeviceSpec := ⟨⟨"lean-usb-tablet", by decide⟩, .interruptInput, tablet⟩
