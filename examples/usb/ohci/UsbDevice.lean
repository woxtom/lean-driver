import Driver.Agent.Usb

open Driver Driver.Usb

def usbDevice : DeviceSpec := ⟨⟨"ohci-usb", by decide⟩, .ohci, Hardware.OHCI.qemuPci⟩
