import Std

namespace Driver.Usb

/-- Only profiles with a complete Lean-to-Linux binding have constructors. -/
inductive Profile where
  | interruptInput
  | commands
  | channel
  | serial
  | hidKeys
  | ecm
  | ohci
  deriving DecidableEq, Repr

def Profile.all : List Profile := [.interruptInput, .commands, .channel, .serial, .hidKeys, .ecm, .ohci]

theorem Profile.listed (profile : Profile) : profile ∈ Profile.all := by
  cases profile <;> simp [all]

def Profile.id : Profile → String
  | .interruptInput => "interrupt-input"
  | .commands => "commands"
  | .channel => "packet-channel"
  | .serial => "serial"
  | .hidKeys => "hid-keys"
  | .ecm => "cdc-ethernet"
  | .ohci => "pci-ohci"

end Driver.Usb
