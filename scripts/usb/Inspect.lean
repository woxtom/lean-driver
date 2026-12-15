import UsbDevice
import Driver.Agent.Usb.Audit

open Driver.Usb

run_cmd do
  checkPublicRoot ``usbDevice `UsbDevice
  checkCatalog

def main (args : List String) : IO Unit := do
  let [directory] := args | throw (IO.userError "expected a staging directory")
  let out : System.FilePath := directory
  writeDescription usbDevice out
