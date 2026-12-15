import Driver.Agent.Usb
import Driver.Linux.OHCI
import Driver.Linux.Usb.Channel
import Driver.Linux.Usb.Commands
import Driver.Linux.Usb.Serial
import Driver.Linux.Usb.HidKeys
import Driver.Linux.Usb.Ecm

namespace Driver.Linux.Usb

open Driver.Usb

/-- One typed dispatch point shared by in-tree targets and standalone device
packages. The device contains no C, filenames, includes or hook definitions. -/
private def generate (name : DriverName) : (profile : Profile) →
    (model : profile.Model) → profile.Program model → String
  | .interruptInput, model, program => emitInput (spec := model) name.val program
  | .commands, model, program => emitCommands (device := model) name program
  | .channel, model, program => emitChannel (spec := model) name program
  | .serial, model, program => emitSerial (spec := model) name program
  | .hidKeys, model, program => emitHidKeys (spec := model) name program
  | .ecm, model, program => emitEcm (spec := model) name program
  | .ohci, model, program => Linux.Ohci.emit model name.val "Lean OHCI USB controller" program

def render (device : DeviceSpec) (program : VerifiedDriver device) : String :=
  generate device.name device.profile device.model program

end Driver.Linux.Usb
