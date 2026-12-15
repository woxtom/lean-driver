import UsbDevice

open Driver.Usb Driver.Usb.Commands

private def timeout : Interface.TimeoutMs := ⟨1500, by decide⟩

def usbDriver : VerifiedDriver usbDevice where
  profile := {
    setup := ⟨[.interrupt ⟨⟨7, by decide⟩⟩ timeout
      ⟨[byte 0x50, byte 0x69, byte 0x6e, byte 0x67], by decide⟩], by decide⟩
    response := .interrupt ⟨⟨5, by decide⟩⟩ timeout }
  traceCorrect := by decide
  checks := ⟨[⟨idx 0, byte 0x52⟩, ⟨idx 1, byte 0x58⟩], by decide⟩
  responseCorrect := by
    intro view
    simp [checksPass, ByteCheck.accepts, byte, usbDevice, reportDevice]

#guard usbDriver.profile.preflight [⟨0x85, 3, 8, 4⟩, ⟨0x07, 3, 8, 4⟩]
#guard !(usbDriver.profile.preflight [⟨0x85, 3, 2, 4⟩, ⟨0x07, 3, 8, 4⟩])
#guard !(usbDriver.profile.preflight [⟨0x85, 3, 8, 0⟩, ⟨0x07, 3, 8, 4⟩])
#guard !(usbDriver.profile.preflight [⟨0x85, 3, 8, 4⟩, ⟨0x07, 2, 8, 4⟩])
