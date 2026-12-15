import UsbDevice

open Driver.Usb

def usbDriver : VerifiedDriver usbDevice where
  skip := ⟨2, by decide⟩
  correct := by
    intro ⟨bytes, _⟩
    cases bytes with
    | nil => rfl
    | cons _ rest => cases rest <;> rfl
