import Driver.Subsystems.Usb.Core
import Driver.Subsystems.Usb.Udc

namespace Driver.Usb.Gadget

open Core (Address Configuration)
open Udc (Completion Direction)

structure SetupPacket where
  requestType : UInt8
  request : UInt8
  value : UInt16
  index : UInt16
  length : UInt16
  deriving DecidableEq, Repr

/-- The Chapter 9 setup header is always eight bytes, with little-endian words. -/
def SetupPacket.decode : List UInt8 → Option SetupPacket
  | [ty, req, v0, v1, i0, i1, l0, l1] => some ⟨ty, req, word v0 v1, word i0 i1, word l0 l1⟩
  | _ => none
where
  word (lo hi : UInt8) := UInt16.ofNat (lo.toNat + 256 * hi.toNat)

def SetupPacket.direction (packet : SetupPacket) : Direction :=
  if packet.requestType.toNat < 128 then .outFromHost else .inToHost

inductive Link where
  | detached | powered | defaultAddress
  | addressed (address : Address)
  | configured (address : Address) (configuration : Configuration)
  deriving DecidableEq, Repr

def Link.address : Link → Option Address
  | .addressed address | .configured address _ => some address
  | _ => none

def Link.canReceiveSetup : Link → Bool
  | .defaultAddress | .addressed _ | .configured _ _ => true
  | .detached | .powered => false

def Link.isConfigured : Link → Bool
  | .configured _ _ => true
  | _ => false

inductive ControlEffect where
  | noChange
  | setAddress (address : Option Address)
  | setConfiguration (address : Address) (configuration : Option Configuration)
  deriving DecidableEq, Repr

inductive ControlStage where
  | idle
  | awaitingReply (setup : SetupPacket)
  | data (direction : Direction) (length : Nat)
  | status (direction : Direction) (effect : ControlEffect)
  | stalled
  deriving DecidableEq, Repr

structure State where
  link : Link := .detached
  control : ControlStage := .idle
  generation : Nat := 0
  udc : Udc.State := {}
  deriving DecidableEq, Repr

/-- Connection follows Linux gadget binding and pull-up enable. A bus reset
    transitions the powered device to the USB default address. -/
def State.connect (state : State) : Option State :=
  if state.link = .detached then some { state with link := .powered } else none

private def State.clearLink (state : State) (link : Link) : Option (List Completion × State) := do
  let (completed, udc) ← state.udc.shutdown
  some (completed, { state with
    link := link
    control := .idle
    generation := state.generation + 1
    udc := udc })

def State.reset (state : State) : Option (List Completion × State) :=
  if state.link = .detached then none else state.clearLink .defaultAddress

def State.disconnect (state : State) : Option (List Completion × State) :=
  state.clearLink .detached

private def Link.addressStage (link : Link) (raw : Nat) : ControlStage :=
  if link.isConfigured then .stalled
  else if raw = 0 then .status .inToHost (.setAddress none)
  else if valid : 0 < raw ∧ raw < 128 then
    .status .inToHost (.setAddress (some ⟨raw, valid⟩))
  else .stalled

private def Link.configurationStage (link : Link) (raw : Nat)
    (configurations : List Configuration) : ControlStage :=
  match link.address with
  | none => .stalled
  | some address =>
    if raw = 0 then .status .inToHost (.setConfiguration address none)
    else
      match configurations.find? (·.val == raw) with
      | none => .stalled
      | some configuration => .status .inToHost (.setConfiguration address (some configuration))

private def State.planSetup (state : State) (setup : SetupPacket)
    (configurations : List Configuration) : ControlStage :=
  let standard := setup.requestType.toNat / 32 % 4 == 0
  if standard && (setup.request == 5 || setup.request == 9) then
    if setup.requestType != 0 || setup.index != 0 || setup.length != 0 then .stalled
    else if setup.request == 5 then state.link.addressStage setup.value.toNat
    else state.link.configurationStage setup.value.toNat configurations
  else .awaitingReply setup

/-- A new setup packet aborts the previous EP0 transaction. The generation is
    returned to the caller so callbacks from the previous transaction are stale. -/
def State.receiveSetup (state : State) (setup : SetupPacket)
    (configurations : List Configuration) : Option (Nat × State) :=
  if state.link.canReceiveSetup then
    let generation := state.generation + 1
    some (generation, { state with control := state.planSetup setup configurations, generation })
  else none

/-- Descriptors and class/vendor requests are dispatched to the gadget function.
    `length` is the response size for IN and the prepared receive size for OUT. -/
def State.replySetup (state : State) (generation length : Nat) : Option State := do
  if generation != state.generation then none else
  match state.control with
  | .awaitingReply setup =>
    let expected := setup.length.toNat
    if expected = 0 then
      if length = 0 then some { state with control := .status .inToHost .noChange } else none
    else if length > expected ∨ (setup.direction = .outFromHost ∧ length ≠ expected) then none
    else some { state with control := .data setup.direction length }
  | _ => none

def State.stallSetup (state : State) (generation : Nat) : Option State :=
  if generation != state.generation then none else
  match state.control with
  | .awaitingReply _ => some { state with control := .stalled }
  | _ => none

def State.finishData (state : State) (generation : Nat) (direction : Direction) (actual : Nat) :
    Option State :=
  if generation != state.generation then none else
  match state.control with
  | .data expected length =>
    if expected = direction ∧ actual ≤ length then
      some { state with control := .status direction.reverse .noChange }
    else none
  | _ => none

/-- A successful zero-length status transaction commits an address or
    configuration. Disabling/replacing a configuration also drains its endpoints. -/
def State.finishStatus (state : State) (generation : Nat) (direction : Direction) :
    Option (List Completion × State) :=
  if generation != state.generation then none else
  match state.control with
  | .status expected effect =>
    if expected ≠ direction then none else
    match effect with
    | .noChange => some ([], { state with control := .idle })
    | .setAddress address =>
      some ([], { state with control := .idle, link := address.elim .defaultAddress .addressed })
    | .setConfiguration address configuration =>
      state.clearLink (configuration.elim (.addressed address) (.configured address))
  | _ => none

def State.enableEndpoint (state : State) (endpoint : Udc.Endpoint) : Option State := do
  if !state.link.isConfigured then none else do
    let udc ← state.udc.enable endpoint
    some { state with udc }

def State.queue (state : State) (address : Udc.EndpointAddress) (request : Udc.Request) :
    Option (Nat × State) := do
  if !state.link.isConfigured then none else do
    let (ticket, udc) ← state.udc.queue address request
    some (ticket, { state with udc })

theorem State.setupPreservesLink (state : State) (setup : SetupPacket) (configurations : List Configuration)
    {generation : Nat} (accepted : state.receiveSetup setup configurations = some (generation, next)) :
    next.link = state.link := by
  unfold State.receiveSetup at accepted
  split at accepted
  · cases accepted
    rfl
  · contradiction

theorem State.finishStatusRejectsStale (state : State) (generation : Nat) (direction : Direction)
    (stale : generation ≠ state.generation) : state.finishStatus generation direction = none := by
  simp [State.finishStatus, stale]

theorem State.resetClearsConfiguration (state : State)
    (accepted : state.reset = some (completed, next)) :
    next.link = .defaultAddress ∧ next.control = .idle ∧ next.udc.pending = [] ∧ next.udc.endpoints = [] := by
  unfold State.reset State.clearLink at accepted
  split at accepted
  · contradiction
  · cases done : state.udc.shutdown with
    | none => simp [done] at accepted
    | some result =>
      obtain ⟨givebacks, udc⟩ := result
      have cleared := Udc.State.shutdownClearsOwnership state.udc done
      simp [done] at accepted
      rw [← accepted.2]
      exact ⟨rfl, rfl, cleared.1, cleared.2.1⟩

end Driver.Usb.Gadget
