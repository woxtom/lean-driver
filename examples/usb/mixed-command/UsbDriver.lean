import UsbDevice

open Driver Driver.Usb
open Driver.Usb.Commands

def usbDriver : VerifiedDriver usbDevice where
  profile := {
    setup := ⟨[
      .control ⟨.interfaceClass, byte 0x10, word 0x3412, ⟨1000, by decide⟩⟩
        ⟨[], by decide⟩,
      .control ⟨.interfaceVendor, byte 0x42, word 0x0123, ⟨1000, by decide⟩⟩
        ⟨[byte 0x11, byte 0x22], by decide⟩,
      .bulk ⟨⟨2, by decide⟩⟩ ⟨1000, by decide⟩
        ⟨[byte 1, byte 2, byte 3, byte 4], by decide⟩
    ], by decide⟩
    response := .bulk ⟨⟨3, by decide⟩⟩ ⟨1000, by decide⟩ }
  traceCorrect := by decide
  checks := ⟨[⟨idx 0, byte 0x7e⟩], by decide⟩
  responseCorrect := by
    intro b
    simp [checksPass, ByteCheck.accepts, byte, usbDevice, model]
