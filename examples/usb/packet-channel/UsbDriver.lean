import UsbDevice

open Driver.Usb

def usbDriver : VerifiedDriver usbDevice where
  skip := ⟨2, by decide⟩
  header := []
  receiveCorrect := by
    intro ⟨bytes, _⟩
    cases bytes with
    | nil => rfl
    | cons _ rest => cases rest <;> rfl
  sendCorrect := by intro bytes; rfl

#guard usbDriver.outgoing [7, 8] == some [7, 8]
#guard usbDriver.incoming 0 4 [0x11, 0x22, 7, 8, 9] == some [7, 8]
#guard usbDriver.incoming 0 2 [0x11, 0x22] == none
#guard usbDriver.incoming (-32) 4 [0x11, 0x22, 7, 8] == none
