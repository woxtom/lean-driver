import Driver.Subsystems.Usb.TypeC

namespace Driver.Usb.Dwc3

open Roles (DataRole Work)

/-! Dual-role lifecycle contract for a DWC3 controller with a USB Role Switch.
    Linux selects the configured default controller mode for USB_ROLE_NONE.
    The controller may be ready in that mode with no USB link attached. -/

structure Configuration where
  defaultRole : DataRole
  connector : TypeC.Capabilities
  deriving DecidableEq, Repr

structure State where
  configuration : Configuration
  port : TypeC.Port
  worker : Roles.State
  registered : Bool
  deriving DecidableEq, Repr

def State.initial (configuration : Configuration) : State :=
  ⟨configuration, TypeC.Port.initial, Roles.State.initial.request (some configuration.defaultRole), true⟩

def State.connectorEvent (state : State) (event : TypeC.Event) : Option State := do
  if !state.registered then none else
    let port ← TypeC.step state.configuration.connector state.port event
    let target := port.dataRole.getD state.configuration.defaultRole
    some { state with port, worker := state.worker.request (some target) }

def State.schedule (state : State) : Option (Work × State) := do
  let (work, worker) ← state.worker.schedule
  return (work, { state with worker })

def State.finish (state : State) (work : Work) (success : Bool) : Option State := do
  let worker ← state.worker.finish work success
  return { state with worker }

/-- Unregister the role provider and prevent future connector requests. Drain
    in-flight work before releasing controller resources. Unlike cable detach,
    removal has no default engine to restart. -/
def State.beginRemove (state : State) : State :=
  { state with
    registered := false
    port := { state.port with partner := none }
    worker := state.worker.request none }

def State.canRelease (state : State) : Prop :=
  state.registered = false ∧ state.worker.desired = none ∧ state.worker.phase = .idle

/-- The link is available once the requested engine has been brought up for the
    attached connector. The Type-C orientation and power state live separately
    from the controller worker. -/
def State.dataRole (state : State) : Option DataRole :=
  if state.registered = true ∧ state.port.dataRole = state.worker.readyRole then
    state.port.dataRole
  else
    none

theorem linkRequiresMatchingEngine {state : State} {role : DataRole}
    (ready : state.dataRole = some role) :
    state.port.dataRole = some role ∧ state.worker.phase = .running role := by
  unfold State.dataRole at ready
  split at ready
  · rename_i available
    refine ⟨ready, ?_⟩
    have engine := available.2.symm.trans ready
    cases phase : state.worker.phase <;> simp [Roles.State.readyRole, phase] at engine ⊢
    exact engine.2
  · simp at ready

theorem detachUsesDefaultMode {state next : State}
    (detach : state.connectorEvent (.detach generation) = some next) :
    next.worker.desired = some state.configuration.defaultRole ∧ next.dataRole = none := by
  unfold State.connectorEvent at detach
  split at detach
  · simp at detach
  · cases result : TypeC.step state.configuration.connector state.port (.detach generation) with
    | none => simp [result] at detach
    | some port =>
      have noRole := (TypeC.detachedHasNoDataRole result).1
      simp [result] at detach
      rw [← detach]
      simp [Roles.State.request, State.dataRole, noRole]

theorem rejectsConnectorAfterRemove (state : State) (event : TypeC.Event) :
    state.beginRemove.connectorEvent event = none := by
  rfl

theorem releasedHasNoOutstandingWork {state : State} (released : state.canRelease) :
    state.worker.inFlight = none ∧ state.schedule = none := by
  simp [State.schedule, Roles.State.schedule, Roles.State.inFlight, released.2.1, released.2.2]

private def configuration : Configuration := ⟨.device, ⟨.dual, .dual⟩⟩

private def detachedDevice : State :=
  { State.initial configuration with worker := ⟨some .device, .running .device, 1⟩ }

private def attachingHost : State :=
  ⟨configuration, ⟨1, some ⟨.reverse, .host, .source, true⟩⟩, ⟨some .host, .running .device, 1⟩, true⟩

private def stoppingDevice : State :=
  { attachingHost with worker := ⟨some .host, .stopping .device, 2⟩ }

example : detachedDevice.connectorEvent (.attach .reverse .source true) = some attachingHost := by decide
example : attachingHost.schedule = some (⟨2, .stop .device⟩, stoppingDevice) := by decide
example : stoppingDevice.finish ⟨2, .stop .device⟩ true =
    some { stoppingDevice with worker := ⟨some .host, .idle, 2⟩ } := by decide
example : (stoppingDevice.finish ⟨2, .stop .device⟩ true).bind State.schedule =
    some (⟨3, .start .host⟩, { stoppingDevice with worker := ⟨some .host, .starting .host, 3⟩ }) := by decide
example : (State.finish { stoppingDevice with worker := ⟨some .host, .starting .host, 3⟩ }
    ⟨3, .start .host⟩ true).bind State.dataRole = some .host := by decide
example : (attachingHost.connectorEvent (.detach 1)).map (fun next => next.worker.desired) =
    some (some .device) := by decide
example : attachingHost.beginRemove.worker.desired = none := by decide

end Driver.Usb.Dwc3
