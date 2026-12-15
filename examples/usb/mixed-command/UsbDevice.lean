import Driver.Agent.Usb

open Driver Driver.Usb

/-- A synthetic interface used to test command sequencing. Issue two
control OUTs to this interface and a bulk challenge, then read a fixed reply.
Only replies bearing the specified marker are valid. -/
def model : Commands.Device where
  id := { interfaceClass := byte 0xff, interfaceSubClass := byte 1, interfaceProtocol := byte 2,
          device := some ⟨word 0xfeed, word 0x4321⟩ }
  responseWidth := ⟨3, by decide⟩
  expectedTrace := [
    .control 0x21 0x10 0x3412 .interfaceNumber 0 1000 [],
    .control 0x41 0x42 0x0123 .interfaceNumber 2 1000 [0x11, 0x22],
    .bulk 0x02 4 1000 [1, 2, 3, 4],
    .bulk 0x83 3 1000 []]
  validResponse b := b (idx 0) = 0x7e

def usbDevice : DeviceSpec := ⟨⟨"lean-usb-bulk-fixture", by decide⟩, .commands, model⟩
