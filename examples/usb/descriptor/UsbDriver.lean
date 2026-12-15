import UsbDevice

open Driver.Usb Driver.Usb.Commands

def usbDriver : VerifiedDriver usbDevice where
  profile := { response := .control ⟨.device (word 0), byte 6, word 0x0100, ⟨1000, by decide⟩⟩ }
  traceCorrect := by decide
  checks := ⟨[⟨idx 0, byte 18⟩, ⟨idx 1, byte 1⟩], by decide⟩
  responseCorrect := by
    intro view
    simp [checksPass, ByteCheck.accepts, byte, usbDevice, keyboard]
