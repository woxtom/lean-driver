import UsbDevice

open Driver.Usb

def usbDriver : VerifiedDriver usbDevice where
  policy := .only ⟨0x88b5, by decide⟩
  correct := by intro size protocol; rfl
