import UsbDevice

open Driver Driver.Usb

def usbDriver : VerifiedDriver usbDevice where
  fields := [.key .volumeUp (idx 0) (idx 7), .key .volumeDown (idx 0) (idx 3)]
  correct := by intro bytes; rfl
