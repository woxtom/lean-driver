import Driver.Hardware.PCI
import Driver.Subsystems.Usb

namespace Driver.Hardware.OHCI

def firstPortStatus : Nat := 0x54
def maxPorts : Nat := 15
def requiredBytes : Nat := firstPortStatus + 4 * maxPorts
def changeBits : Nat := 0x1f0000

/-- OHCI numbers root-hub ports starting at one. -/
def portOffset (port : Nat) : Nat := firstPortStatus - 4 + 4 * port

structure Registers where
  portCount : Nat
  portStatus : Nat → BitVec 32

def decodePort (portCount offset : Nat) : Option Nat :=
  let port := (offset - (firstPortStatus - 4)) / 4
  if portOffset port = offset ∧ 0 < port ∧ port ≤ portCount then some port else none

def clearChangeBits (hw : Registers) (port : Nat) (mask : BitVec 32) : Registers :=
  { hw with portStatus := fun i => if i = port then hw.portStatus i &&& ~~~mask else hw.portStatus i }

/-- Port status reads and write-one-to-clear changes in the OHCI register bank. -/
def device : MmioDevice Registers where
  read32 hw offset :=
    (decodePort hw.portCount offset).map fun port => ((hw.portStatus port).toNat, hw)
  write32 hw offset value :=
    if value &&& changeBits = value then
      (decodePort hw.portCount offset).map fun port => clearChangeBits hw port (BitVec.ofNat 32 value)
    else none

def rootHub : Usb.RootHubModel Registers :=
  ⟨device, Registers.portCount, Registers.portStatus, UInt64.ofNat requiredBytes, maxPorts, by decide⟩

/-- An OHCI PCI device uses the standard port bank. Emulation can relax timing. -/
structure PciDevice where
  id : PciId
  relaxedTiming : Bool := false

def qemuPci : PciDevice :=
  ⟨⟨0x106b, 0x003f, 0x1af4, 0x1100, 0x0c0310⟩, true⟩

end Driver.Hardware.OHCI
