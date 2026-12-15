import Driver.Agent.Usb

open Driver.Usb

/-- QEMU FTDI loopback. One USB packet per syscall, sharing four slots
across all clients. The first two bytes of every IN packet are status. -/
def channel : Channel.Device where
  transport := {
    id := ⟨⟨word 0x0403, word 0x6001⟩, ⟨byte 0xff, byte 0xff, byte 0xff⟩, byte 0⟩
    rxEndpoint := ⟨1, by decide⟩
    txEndpoint := ⟨2, by decide⟩
    rxPacketSize := ⟨64, by decide⟩
    txPacketSize := ⟨64, by decide⟩ }
  node := ⟨"lean-usb-channel", by decide⟩
  depth := ⟨4, by decide⟩
  timeout := ⟨1000, by decide⟩
  expectedIn packet := match packet.val with
    | _modem :: _line :: payload => payload
    | _ => []
  expectedOut bytes := bytes

def usbDevice : DeviceSpec := ⟨⟨"lean-usb-channel", by decide⟩, .channel, channel⟩
