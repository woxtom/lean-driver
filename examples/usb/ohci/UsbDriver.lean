import UsbDevice

open Driver.Usb

def usbDriver : VerifiedDriver usbDevice := standardOhci
