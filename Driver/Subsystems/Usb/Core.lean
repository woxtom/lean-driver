import Std

namespace Driver.Usb.Core

inductive Speed where
  | low | full | high | super | superPlus
  deriving DecidableEq, Repr

/-- Addresses are allocated to an enumerated device after the default-address exchange. -/
abbrev Address := { address : Nat // 0 < address ∧ address < 128 }

abbrev Configuration := { value : Nat // 0 < value ∧ value < 256 }

inductive Device where
  | disconnected
  | attached (speed : Speed)
  | resetting (speed : Speed)
  | defaultAddress (speed : Speed)
  | addressed (speed : Speed) (address : Address)
  | configured (speed : Speed) (address : Address) (configuration : Configuration)
  deriving DecidableEq, Repr

def Device.speed : Device → Option Speed
  | .disconnected => none
  | .attached speed | .resetting speed | .defaultAddress speed
  | .addressed speed _ | .configured speed _ _ => some speed

def Device.address : Device → Option Address
  | .addressed _ address | .configured _ address _ => some address
  | _ => none

def Device.usesDefaultAddress : Device → Bool
  | .resetting _ | .defaultAddress _ => true
  | _ => false

inductive Change where
  | connection | reset
  deriving DecidableEq, Repr

inductive PortStatus where
  | off
  | powered (device : Device)
  deriving DecidableEq, Repr

def PortStatus.device : PortStatus → Device
  | .off => .disconnected
  | .powered device => device

structure Port where
  status : PortStatus := .off
  connectionChanged : Bool := false
  resetChanged : Bool := false
  deriving DecidableEq, Repr

def Port.changePending (port : Port) : Bool := port.connectionChanged || port.resetChanged

inductive PortEvent where
  | powerOn | powerOff
  | connect (speed : Speed) | disconnect
  | startReset | finishReset
  | assignAddress (address : Address)
  | selectConfiguration (configuration : Option Configuration)
  | clearChange (feature : Change)
  deriving DecidableEq, Repr

/-- `finishReset`, `assignAddress` and `selectConfiguration` observe completed bus
    operations. The hub checks bus address availability before calling this step. -/
def Port.step (port : Port) (event : PortEvent) : Option Port :=
  match event, port.status with
  | .powerOn, .off => some { port with status := .powered .disconnected }
  | .powerOn, .powered _ => some port
  | .powerOff, status =>
    some { port with
      status := .off
      connectionChanged := port.connectionChanged || status.device.speed.isSome }
  | .connect speed, .powered .disconnected =>
    some { port with status := .powered (.attached speed), connectionChanged := true }
  | .disconnect, .powered device =>
    some { port with
      status := .powered .disconnected
      connectionChanged := port.connectionChanged || device.speed.isSome }
  | .startReset, .powered device => do
    let speed ← device.speed
    some { port with status := .powered (.resetting speed) }
  | .finishReset, .powered (.resetting speed) =>
    some { port with status := .powered (.defaultAddress speed), resetChanged := true }
  | .assignAddress address, .powered (.defaultAddress speed) =>
    some { port with status := .powered (.addressed speed address) }
  | .selectConfiguration configuration, .powered (.addressed speed address)
  | .selectConfiguration configuration, .powered (.configured speed address _) =>
    let device := match configuration with
      | none => .addressed speed address
      | some value => .configured speed address value
    some { port with status := .powered device }
  | .clearChange .connection, _ => some { port with connectionChanged := false }
  | .clearChange .reset, _ => some { port with resetChanged := false }
  | _, _ => none

/-- The model tracks the ports of one hub. Other hubs, controller I/O and bus
    timing are handled by Linux. Supply pre-existing allocations from other hubs
    in `reservedAddresses` and hold the bus-wide default-address lock across reset
    and addressing when applying this contract to a multi-hub topology. -/
structure Hub where
  ports : List Port
  reservedAddresses : List Address := []
  deriving DecidableEq, Repr

def Hub.initial (portCount : Nat) : Hub := ⟨List.replicate portCount {}, []⟩

def Hub.readPort (hub : Hub) (number : Nat) : Option Port :=
  match number with
  | 0 => none
  | index + 1 => hub.ports[index]?

def Hub.permits (hub : Hub) (index : Nat) (event : PortEvent) : Bool :=
  match event with
  | .startReset =>
    !(hub.ports.set index {}).any (·.status.device.usesDefaultAddress)
  | .assignAddress address =>
    !hub.reservedAddresses.contains address &&
      !hub.ports.any (fun port => port.status.device.address == some address)
  | _ => true

def Hub.step (hub : Hub) (number : Nat) (event : PortEvent) : Option Hub := do
  let port ← hub.readPort number
  if !hub.permits (number - 1) event then none else do
    let next ← port.step event
    some { hub with ports := hub.ports.set (number - 1) next }

/-- Bit zero reports hub changes, which this port model does not track. Port
    change bit `n` appears on the next interrupt poll until it is cleared. -/
def Hub.changeBitmap (hub : Hub) : Nat :=
  2 * encode hub.ports
where
  encode : List Port → Nat
    | [] => 0
    | port :: tail => (if port.changePending then 1 else 0) + 2 * encode tail

theorem Hub.zeroPortRejected (hub : Hub) (event : PortEvent) : hub.step 0 event = none := rfl

theorem Hub.unavailableAddressRejected (hub : Hub) (port : Nat) (address : Address)
    (allocated : address ∈ hub.reservedAddresses ∨
      ∃ entry ∈ hub.ports, entry.status.device.address = some address) :
    hub.step port (.assignAddress address) = none := by
  unfold Hub.step
  cases hub.readPort port with
  | none => rfl
  | some entry =>
    cases allocated with
    | inl reserved =>
      simp [Hub.permits, reserved]
    | inr tracked =>
      obtain ⟨other, present, same⟩ := tracked
      have busy : hub.ports.any (fun p => p.status.device.address == some address) = true :=
        List.any_eq_true.mpr ⟨other, present, by simp [same]⟩
      simp [Hub.permits, busy]

theorem Port.disconnectReleasesAddress (port next : Port)
    (accepted : port.step .disconnect = some next) : next.status.device.address = none := by
  cases status : port.status <;> simp [Port.step, status] at accepted
  cases accepted
  rfl

theorem Port.addressRequiresReset (port next : Port) (address : Address)
    (accepted : port.step (.assignAddress address) = some next) :
    ∃ speed, port.status = .powered (.defaultAddress speed) := by
  cases status : port.status with
  | off => simp [Port.step, status] at accepted
  | powered device =>
    cases device <;> simp_all [Port.step]

end Driver.Usb.Core
