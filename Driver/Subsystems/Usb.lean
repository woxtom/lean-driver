import Driver.Core.Language
import Driver.Hardware.MMIO

namespace Driver.Usb

inductive RootPortOp where
  | getStatus | acknowledgeChange

/-- The arguments are the one-based port, port count, and the change feature when present. -/
def RootPortOp.argc : RootPortOp → Nat
  | .getStatus => 2
  | .acknowledgeChange => 3

def firstChangeFeature : Nat := 16
def lastChangeFeature : Nat := 20

def validRequest (op : RootPortOp) (portCount port feature : Nat) : Bool :=
  decide (0 < port ∧ port ≤ portCount) &&
    match op with
    | .getStatus => true
    | .acknowledgeChange => decide (firstChangeFeature ≤ feature ∧ feature ≤ lastChangeFeature)

/-- USB port status and change words packed into one value, with status in the low half. -/
abbrev PortStatus := Nat → BitVec 32

/-- A device's transaction model and its projection to USB-visible root-port state. -/
structure RootHubModel (State : Type) where
  mmio : MmioDevice State
  portCount : State → Nat
  portStatus : State → PortStatus
  requiredBytes : UInt64
  maxPorts : Nat
  maxPortsFits : maxPorts < modulus32

/-- Observable result and port state of the USB root-hub operations implemented in Lean. -/
def Satisfies (op : RootPortOp) (portCount port feature : Nat)
    (before : PortStatus) (result : Int) (after : PortStatus) : Prop :=
  if validRequest op portCount port feature then
    match op with
    | .getStatus => result = Int.ofNat (before port).toNat ∧ after = before
    | .acknowledgeChange =>
      result = 0 ∧ ∀ i bitIndex,
        (after i).getLsbD bitIndex =
          if i = port ∧ bitIndex = feature then false else (before i).getLsbD bitIndex
  else
    result = errorCode .pipe ∧ after = before

end Driver.Usb
