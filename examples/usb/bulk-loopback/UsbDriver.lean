import UsbDevice

open Driver.Usb Driver.Usb.Commands

private def timeout : Interface.TimeoutMs := ⟨1000, by decide⟩

def usbDriver : VerifiedDriver usbDevice where
  profile := {
    setup := ⟨[.bulk ⟨⟨2, by decide⟩⟩ timeout
      ⟨[byte 0x9d, byte 0x12, byte 0xe7, byte 0x68], by decide⟩], by decide⟩
    response := .bulk ⟨⟨1, by decide⟩⟩ timeout }
  traceCorrect := by decide
  checks := ⟨[⟨idx 2, byte 0x9d⟩, ⟨idx 3, byte 0x12⟩,
    ⟨idx 4, byte 0xe7⟩, ⟨idx 5, byte 0x68⟩], by decide⟩
  responseCorrect := by
    intro view
    simp [checksPass, ByteCheck.accepts, byte, usbDevice, serialLoopback]
