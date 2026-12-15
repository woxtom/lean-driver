import UsbDriver
import Driver.Agent.Usb.Audit
import Driver.Linux.Usb.Generate

open Driver

-- Check this exact model and program, including evidence erased at runtime.
private def renderedDriver := Linux.Usb.render usbDevice usbDriver

run_cmd do
  Usb.checkPublicRoot ``usbDevice `UsbDevice
  Usb.checkPublicRoot ``usbDriver `UsbDriver
  Usb.checkCatalog
  Driver.Proofs.checkBinding ``renderedDriver

def main (args : List String) : IO Unit := do
  let [directory] := args | throw (IO.userError "expected a staging directory")
  let out : System.FilePath := directory
  Usb.writeDescription usbDevice out
  IO.FS.writeFile (out / "driver.c") renderedDriver
