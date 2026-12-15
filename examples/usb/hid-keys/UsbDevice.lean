import Driver.Agent.Usb

open Driver Driver.Usb

/-- Turn the QEMU USB keyboard into a two-key volume remote.
HID keyboard page 7, usages 4 and 5 correspond to the A and B keys. -/
def remote : HidKeys.Device where
  id := ⟨word 0x0627, word 0x0001⟩
  number := byte 0
  expected usage :=
    if usage = 0x00070004 then some .volumeUp
    else if usage = 0x00070005 then some .volumeDown
    else none

def usbDevice : DeviceSpec := ⟨⟨"lean-usb-hid", by decide⟩, .hidKeys, remote⟩
