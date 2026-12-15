import Driver.Agent.Usb

open Driver.Usb

/-- QEMU's usb-serial device sends two status bytes at the start of each IN packet. -/
def model : Serial.Device where
  transport := {
    id := ⟨⟨word 0x0403, word 0x6001⟩, ⟨byte 0xff, byte 0xff, byte 0xff⟩, byte 0⟩
    rxEndpoint := ⟨1, by decide⟩
    txEndpoint := ⟨2, by decide⟩
    rxPacketSize := ⟨64, by decide⟩
    txPacketSize := ⟨64, by decide⟩
    rxPackets := ⟨4, by decide⟩ }
  expected packet := match packet.val with
    | _modemStatus :: _lineStatus :: payload => payload
    | _ => []

def usbDevice : DeviceSpec := ⟨⟨"lean-usb-serial", by decide⟩, .serial, model⟩
