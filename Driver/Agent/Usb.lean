import Driver.Agent.Usb.Profile
import Driver.Subsystems.Usb.Name
import Driver.Proofs.UsbChannel
import Driver.Proofs.UsbCommands
import Driver.Proofs.UsbEcm
import Driver.Proofs.UsbHidKeys
import Driver.Proofs.UsbInput
import Driver.Proofs.UsbSerial
import Driver.Proofs.UsbStreamLifecycle
import Driver.Proofs.OHCI

/-! Public USB authoring API. A model selects a supported composition.
The corresponding program contains its device-specific evidence. -/

namespace Driver.Usb

/-- Checked literals for specification authors. Ordinary Fin and UInt literals
reduce modulo their bound, which is rarely intended for descriptor fields. -/
def idx {n : Nat} (i : Nat) (fits : i < n := by decide) : Fin n := ⟨i, fits⟩
def byte (i : Nat) (_fits : i < 256 := by decide) : UInt8 := UInt8.ofNat i
def word (i : Nat) (_fits : i < 65536 := by decide) : UInt16 := UInt16.ofNat i

abbrev Profile.Model : Profile → Type
  | .interruptInput => InputDevice
  | .commands => Commands.Device
  | .channel => Channel.Device
  | .serial => Serial.Device
  | .hidKeys => HidKeys.Device
  | .ecm => Ecm.Device
  | .ohci => Hardware.OHCI.PciDevice

/-- The OHCI profile keeps Linux's native scheduling engine. Reuse the
certified port implementation when the hardware follows the OHCI model. -/
abbrev OhciDriver := Linux.Usb.RootHubDriver Hardware.OHCI.rootHub
def standardOhci : OhciDriver := Ohci.driver

abbrev Profile.Program : (profile : Profile) → profile.Model → Type
  | .interruptInput, model => InputDriver model
  | .commands, model => Commands.CommandDriver model
  | .channel, model => Channel.PacketDriver model
  | .serial, model => Serial.Decoder model
  | .hidKeys, model => HidKeys.KeyDriver model
  | .ecm, model => Ecm.FrameDriver model
  | .ohci, _ => OhciDriver

structure DeviceSpec where
  name : DriverName
  profile : Profile
  model : profile.Model

/-- A program for a different device or composition cannot be substituted
unless it also satisfies this device's obligations. -/
abbrev VerifiedDriver (device : DeviceSpec) := device.profile.Program device.model

end Driver.Usb
