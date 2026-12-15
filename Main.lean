import Driver.Tests.UsbChannel
import Driver.Tests.UsbHidKeys
import Driver.Tests.UsbEcm
import Driver.Targets
import Driver.Tests.UsbInput
import Driver.Tests.UsbCommands
import Driver.Tests.UsbInterruptCommands
import Driver.Tests.UsbSerial
import Driver.Tests.UsbStreamLifecycle
import Driver.Agent.Usb.Capabilities
import Driver.Tests.CoreCases

open Driver

def main (args : List String) : IO UInt32 := do
  match args with
  | [directory] =>
    let output : System.FilePath := directory
    IO.FS.createDirAll output
    for (name, contents) in Targets.sources ++
        [("core_cases.inc", Tests.coreCases),
         ("usb_input_cases.inc", Tests.UsbInput.cases),
         ("usb_input_reuse.c", Tests.UsbInput.fixture),
         ("usb_stream_lifecycle_cases.inc", Tests.UsbStreamLifecycle.cases),
         ("usb_hid_key_cases.inc", Tests.UsbHidKeys.cases),
         ("usb_channel_cases.inc", Tests.UsbChannel.cases),
         ("usb_ecm_cases.inc", Tests.UsbEcm.cases),
         ("usb_serial_cases.inc", Tests.UsbSerial.cases),
         ("usb_command_cases.inc", Tests.UsbCommands.cases),
         ("usb_interrupt_command_cases.inc", Tests.UsbInterruptCommands.cases),
         ("usb_command_reuse.c", Tests.UsbCommands.bulkFixture),
         ("usb_descriptor.c", Tests.UsbCommands.descriptorFixture),
         ("usb-capabilities.json", Usb.Catalog.contents),
         ("dma_reuse.c", Linux.AsyncDma.emit Tests.DmaReuse.binding)] do
      IO.FS.writeFile (output / name) contents
    return 0
  | _ =>
    IO.eprintln "Usage: emit OUTPUT_DIRECTORY"
    return 2
