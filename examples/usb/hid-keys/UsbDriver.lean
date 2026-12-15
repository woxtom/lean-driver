import UsbDevice

open Driver Driver.Usb

def usbDriver : VerifiedDriver usbDevice where
  mappings := [⟨HidKeys.usage 7 4, .volumeUp⟩,
               ⟨HidKeys.usage 7 5, .volumeDown⟩]
  correct := by intro usage; rfl

#guard usbDriver.assign 0x70004 {} [] == some .volumeUp
#guard usbDriver.assign 0x70006 {} [] == none
#guard usbDriver.assign 0x70005 {} [.volumeDown] == none
