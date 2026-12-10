import Driver.Subsystems.Usb

namespace Driver.Tests.UsbDevice

/-- A one-port test controller with separate status and acknowledge registers. -/
def statusOffset : Nat := 0x10
def acknowledgeOffset : Nat := 0x30

def acknowledge (status : BitVec 32) (selector : Nat) : BitVec 32 :=
  status &&& ~~~(BitVec.ofNat 32 (2 ^ selector))

/-- The acknowledge register takes a feature number as its command word. -/
def mmio : MmioDevice (BitVec 32) where
  read32 status offset :=
    if offset = statusOffset then some (status.toNat, status) else none
  write32 status offset selector :=
    if offset = acknowledgeOffset ∧ 16 ≤ selector ∧ selector ≤ 20 then
      some (acknowledge status selector)
    else none

def model : Usb.RootHubModel (BitVec 32) where
  mmio := mmio
  portCount := fun _ => 1
  portStatus := fun status port => if port = 1 then status else 0
  requiredBytes := UInt64.ofNat (acknowledgeOffset + 4)
  maxPorts := 1
  maxPortsFits := by decide

end Driver.Tests.UsbDevice
