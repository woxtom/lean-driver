import Driver.Agent.Usb

open Driver.Usb

/-- QEMU's two-interface CDC Ethernet function, restricted to experimental
EtherType 0x88b5 for the isolated two-device test. Frames exclude the FCS. -/
def ecm : Ecm.Device where
  transport := {
    id := ⟨word 0x0525, word 0xa4a2⟩
    control := byte 0
    data := byte 1
    activeAlt := ⟨1, by decide⟩
    rxEndpoint := ⟨2, by decide⟩
    txEndpoint := ⟨2, by decide⟩
    segment := ⟨1514, by decide⟩ }
  expected size protocol := decide (14 ≤ size ∧ size ≤ 1514) && protocol.toNat == 0x88b5

def usbDevice : DeviceSpec := ⟨⟨"lean-usb-ecm", by decide⟩, .ecm, ecm⟩
