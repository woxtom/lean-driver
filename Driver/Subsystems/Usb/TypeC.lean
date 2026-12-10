import Driver.Subsystems.Usb.Roles

namespace Driver.Usb.TypeC

open Roles (DataRole)

inductive Orientation where
  | normal | reverse
  deriving DecidableEq, Repr

inductive PowerRole where
  | source | sink
  deriving DecidableEq, Repr

def PowerRole.defaultDataRole : PowerRole → DataRole
  | .source => .host
  | .sink => .device

inductive Capability (Role : Type) where
  | fixed (role : Role)
  | dual
  deriving DecidableEq, Repr

def Capability.allows [DecidableEq Role] (capability : Capability Role) (role : Role) : Bool :=
  match capability with
  | .fixed only => decide (only = role)
  | .dual => true

structure Capabilities where
  data : Capability DataRole
  power : Capability PowerRole
  deriving DecidableEq, Repr

structure Partner where
  orientation : Orientation
  dataRole : DataRole
  powerRole : PowerRole
  pd : Bool
  deriving DecidableEq, Repr

/-- An attachment generation identifies asynchronous notifications from a
    specific connection. The port reporter provides already negotiated roles. -/
structure Port where
  generation : Nat
  partner : Option Partner
  deriving DecidableEq, Repr

def Port.initial : Port := ⟨0, none⟩

def Port.dataRole (port : Port) : Option DataRole := port.partner.map Partner.dataRole

def Port.orientation (port : Port) : Option Orientation := port.partner.map Partner.orientation

inductive Event where
  | attach (orientation : Orientation) (role : PowerRole) (pd : Bool)
  | detach (generation : Nat)
  | dataSwap (generation : Nat) (role : DataRole)
  | powerSwap (generation : Nat) (role : PowerRole)
  deriving DecidableEq, Repr

/-- The port publishes USB data and power roles independently after attachment.
    The policy models the standard initial role pairing and negotiated swaps.
    CC debounce, USB PD signaling and alternate modes are below this layer. -/
def step (capabilities : Capabilities) (port : Port) (event : Event) : Option Port :=
  match event, port.partner with
  | .attach orientation role pd, none =>
      if capabilities.power.allows role && capabilities.data.allows role.defaultDataRole then
        some ⟨port.generation + 1, some ⟨orientation, role.defaultDataRole, role, pd⟩⟩
      else none
  | .detach generation, some _ =>
      if generation = port.generation then some { port with partner := none } else none
  | .dataSwap generation role, some partner =>
      if generation = port.generation ∧ partner.pd ∧ capabilities.data.allows role then
        some { port with partner := some { partner with dataRole := role } }
      else none
  | .powerSwap generation role, some partner =>
      if generation = port.generation ∧ partner.pd ∧ capabilities.power.allows role then
        some { port with partner := some { partner with powerRole := role } }
      else none
  | _, _ => none

theorem detachedHasNoDataRole
    (detached : step capabilities port (.detach generation) = some next) :
    next.dataRole = none ∧ next.orientation = none := by
  cases partner : port.partner <;> simp [step, partner] at detached
  rw [← detached.2]
  exact ⟨rfl, rfl⟩

theorem staleDataSwapIgnored (stale : generation ≠ port.generation) :
    step capabilities port (.dataSwap generation role) = none := by
  cases partner : port.partner <;> simp [step, partner, stale]

theorem powerSwapPreservesDataRole
    (swapped : step capabilities port (.powerSwap generation role) = some next) :
    next.dataRole = port.dataRole := by
  cases partner : port.partner <;> simp [step, partner] at swapped
  rw [← swapped.2]
  simp [Port.dataRole, partner]

theorem dataSwapPreservesPowerRole (swapped : step capabilities port (.dataSwap generation role) = some next) :
    next.partner.map Partner.powerRole = port.partner.map Partner.powerRole := by
  cases partner : port.partner <;> simp [step, partner] at swapped
  rw [← swapped.2]
  rfl

private def dual : Capabilities := ⟨.dual, .dual⟩
private def attached : Port := ⟨1, some ⟨.reverse, .device, .sink, true⟩⟩

example : step dual Port.initial (.attach .reverse .sink true) = some attached := by decide
example : step dual attached (.dataSwap 1 .host) = some ⟨1, some ⟨.reverse, .host, .sink, true⟩⟩ := by decide
example : step dual attached (.powerSwap 1 .source) = some ⟨1, some ⟨.reverse, .device, .source, true⟩⟩ := by decide
example : step dual ⟨2, attached.partner⟩ (.dataSwap 1 .host) = none := by decide
example : step ⟨.fixed .device, .dual⟩ attached (.dataSwap 1 .host) = none := by decide

end Driver.Usb.TypeC
