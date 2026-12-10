import Driver.Subsystems.Usb.Dwc3
import Driver.Subsystems.Usb.Gadget
import Driver.Subsystems.Usb.Storage
import Driver.Linux.Usb.Transfer

namespace Driver.Usb.Validation

open Roles (DataRole Work)

/-! A virtual dual-role USB device and its cooperating peer. The bus state is
    shared by the current host and peripheral. When the local controller is a
    device, the hub and BOT host belong to the peer. When it is a host, the
    peripheral belongs to the peer. The model observes completed transactions
    and drives the existing USB specifications without modeling wire timing. -/

def configuration : Dwc3.Configuration :=
  ⟨.device, ⟨.dual, .dual⟩⟩

def address : Core.Address := ⟨7, by decide⟩

def configurationValue : Core.Configuration := ⟨1, by decide⟩

def bulkEndpoint (direction : Udc.Direction) : Udc.Endpoint :=
  ⟨⟨⟨1, by decide⟩, direction⟩, .bulk, ⟨512, by decide⟩, false⟩

structure State where
  controller : Dwc3.State
  /-- This hub has one high-speed port on the virtual cable. -/
  hub : Core.Hub := Core.Hub.initial 1
  gadget : Gadget.State := {}
  storage : Storage.State := .disconnected
  linkRole : Option DataRole := none
  deriving DecidableEq, Repr

def State.initial : State := { controller := Dwc3.State.initial configuration }

def State.linkReady (state : State) : Bool :=
  state.linkRole.isSome && state.linkRole == state.controller.dataRole

def State.connectorEvent (state : State) (event : TypeC.Event) : Option State := do
  let controller ← state.controller.connectorEvent event
  return { state with controller }

def State.schedule (state : State) : Option (Work × State) := do
  let (work, controller) ← state.controller.schedule
  return (work, { state with controller })

/-- A successful stop is observed only after its previous bus has drained.
    A failed stop leaves the old engine in place for retry. -/
def State.finishWork (state : State) (work : Work) (success : Bool) : Option State := do
  match work.operation with
  | .stop _ => if success && state.linkRole.isSome then none else pure ()
  | .start _ => pure ()
  let controller ← state.controller.finish work success
  return { state with controller }

def State.beginRemove (state : State) : State :=
  { state with controller := state.controller.beginRemove }

def State.canRelease (state : State) : Bool :=
  let controller := state.controller
  decide ((controller.registered = false ∧ controller.worker.desired = none ∧
      controller.worker.phase = .idle) ∧
    state.linkRole = none ∧ state.gadget.udc.pending = [] ∧ state.storage = .disconnected)

/-- Attach the virtual cable to the engine selected by the Type-C port. -/
def State.openLink (state : State) : Option State := do
  if state.linkRole.isSome then none else pure ()
  let role ← state.controller.dataRole
  let hub ← state.hub.step 1 .powerOn
  let hub ← hub.step 1 (.connect .high)
  let gadget ← state.gadget.connect
  return { state with hub, gadget, linkRole := some role }

private def readDeviceDescriptor (gadget : Gadget.State) : Option Gadget.State := do
  let setup ← Gadget.SetupPacket.decode [0x80, 6, 0, 1, 0, 0, 18, 0]
  let (generation, pending) ← gadget.receiveSetup setup [configurationValue]
  let data ← pending.replySetup generation 18
  let status ← data.finishData generation .inToHost 18
  (status.finishStatus generation .outFromHost).map Prod.snd

private def commitControlWrite (gadget : Gadget.State) (request : UInt8) (value : UInt16) :
    Option Gadget.State := do
  let (generation, pending) ← gadget.receiveSetup ⟨0, request, value, 0, 0⟩ [configurationValue]
  (pending.finishStatus generation .inToHost).map Prod.snd

/-- Reset, address, configure and bind the BOT interface. Hub updates follow
    the corresponding gadget-side status completion. -/
def State.enumerate (state : State) : Option State := do
  if !state.linkReady || state.storage != .disconnected then none else pure ()
  let hub ← state.hub.step 1 .startReset
  let (_, gadget) ← state.gadget.reset
  let hub ← hub.step 1 .finishReset
  let gadget ← readDeviceDescriptor gadget
  let gadget ← commitControlWrite gadget 5 (UInt16.ofNat address.val)
  let hub ← hub.step 1 (.assignAddress address)
  let gadget ← commitControlWrite gadget 9 (UInt16.ofNat configurationValue.val)
  let hub ← hub.step 1 (.selectConfiguration (some configurationValue))
  let gadget ← gadget.enableEndpoint (bulkEndpoint .outFromHost)
  let gadget ← gadget.enableEndpoint (bulkEndpoint .inToHost)
  let storage ← Storage.step 0 state.storage .connect
  return { state with hub, gadget, storage := storage.state }

def State.submit (state : State) (command : Storage.Command) : Option State := do
  if !state.linkReady then none else pure ()
  let outcome ← Storage.step 0 state.storage (.submit command)
  return { state with storage := outcome.state }

/-- Additional endpoint requests may be left pending to exercise teardown. -/
def State.queue (state : State) (direction : Udc.Direction) (request : Udc.Request) :
    Option (Nat × State) := do
  if !state.linkReady then none else pure ()
  let (ticket, gadget) ← state.gadget.queue (bulkEndpoint direction).address request
  return (ticket, { state with gadget })

/-- A request may be retired while the USB link is shutting down. -/
def State.retire (state : State) (ticket : Nat) : Option State := do
  let udc ← state.gadget.udc.retire ticket
  return { state with gadget := { state.gadget with udc } }

private def completeBulk (state : State) (direction : Udc.Direction) (length actual : Nat) :
    Option (Udc.Completion × State) := do
  let (ticket, queued) ← state.queue direction ⟨state.gadget.udc.nextTicket, length, false⟩
  let retired ← queued.retire ticket
  let (completion, udc) ← retired.gadget.udc.giveback ticket 0 actual
  return (completion, { retired with gadget := { retired.gadget with udc } })

inductive BulkStage where
  | commandWrapper
  | data (actual : Nat)
  | statusWrapper (status : Storage.Status)
  deriving DecidableEq, Repr

def Storage.Direction.udcDirection : Storage.Direction → Udc.Direction
  | .bulkIn => .inToHost
  | .bulkOut => .outFromHost

structure Transfer where
  device : Udc.Completion
  host : Linux.Usb.UrbCompletion
  bot : Option (UInt32 × Storage.Completion)
  deriving Repr

private def completeStage (state : State) (direction : Udc.Direction) (length actual : Nat)
    (observe : Nat → Storage.Event) : Option (Transfer × State) := do
  let (device, next) ← completeBulk state direction length actual
  let host : Linux.Usb.UrbCompletion := ⟨device.status, device.actual, length, false⟩
  let outcome ← Storage.step 0 next.storage (observe host.actualLength)
  return (⟨device, host, outcome.completed⟩, { next with storage := outcome.state })

/-- Feed the BOT state machine with the actual length from a completed UDC
    transfer. The paired host completion uses the same bytes and status. -/
def State.transfer (state : State) (stage : BulkStage) : Option (Transfer × State) :=
  match state.storage, stage with
  | .sendCbw cmd, .commandWrapper => do
    let wrapper ← cmd.cbw 0
    completeStage state .outFromHost 31 wrapper.length .cbwSent
  | .data cmd, .data actual =>
    completeStage state (Storage.Direction.udcDirection cmd.direction) cmd.transferLength.toNat
      actual .dataTransferred
  | .receiveCsw _ _ _, .statusWrapper status =>
    completeStage state .inToHost 13 status.length fun actual =>
      .cswReceived { status with length := actual }
  | _, _ => none

structure Disconnect where
  requests : List Udc.Completion
  storage : Option (UInt32 × Storage.Completion)
  deriving DecidableEq, Repr

/-- Close the bus after all pending device buffers have been retired. In-flight
    BOT commands and queued requests receive disconnect completions. -/
def State.closeLink (state : State) : Option (Disconnect × State) := do
  if state.linkReady || state.linkRole.isNone then none else pure ()
  let (requests, gadget) ← state.gadget.disconnect
  let hub ← state.hub.step 1 .powerOff
  let storage ← Storage.step 0 state.storage .disconnect
  return (⟨requests, storage.completed⟩,
    { state with hub, gadget, storage := storage.state, linkRole := none })

theorem State.stopRequiresClosedLink (state : State) (sequence : Nat) (role : DataRole)
    (stopped : state.finishWork ⟨sequence, .stop role⟩ true = some next) :
    state.linkRole = none := by
  cases link : state.linkRole <;> simp_all [State.finishWork]

theorem State.queueRequiresReadyLink (state : State) (direction : Udc.Direction)
    (request : Udc.Request) (queued : state.queue direction request = some result) :
    state.linkReady = true := by
  cases ready : state.linkReady <;> simp_all [State.queue]

theorem State.releaseRequiresControllerDrain (state : State) (released : state.canRelease = true) :
    state.controller.canRelease ∧ state.linkRole = none ∧ state.gadget.udc.pending = [] := by
  unfold State.canRelease at released
  have drained := of_decide_eq_true released
  exact ⟨drained.1, drained.2.1, drained.2.2.1⟩

open Driver.Linux.Usb in
/-- The host side of a virtual transfer has a legal URB ownership trace. The
    endpoint request ID identifies the URB and the ticket its incarnation. -/
theorem Transfer.hostTrace (transfer : Transfer) (valid : transfer.host.status ≤ 0) :
    let submission : UrbSubmission := ⟨transfer.device.request.id, transfer.device.ticket⟩
    let status := transfer.host.clientStatus none
    ∃ final, HcdLifecycleTrace HcdLifecycleState.initial
      [.start, .prepareEnqueue submission, .commitEnqueue submission,
        .retireHardware submission, .unlinkEndpoint submission, .giveback submission transfer.host,
        .deliverCompletion submission status] final ∧
      final.requests submission = some (.returned status) := by
  let submission : UrbSubmission := ⟨transfer.device.request.id, transfer.device.ticket⟩
  let status := transfer.host.clientStatus none
  let started := { HcdLifecycleState.initial with phase := .running }
  let ownership := [UrbOwnership.preparing, .owned true true none, .owned true false none,
    .owned false false none, .completionPending status, .returned status]
  let final := ownership.foldl (fun state value => state.setRequest submission value) started
  refine ⟨final, ?_, ?_⟩
  · refine .cons (.start rfl) (.cons (.prepareEnqueue (.inl rfl) rfl) ?_)
    refine .cons (.commitEnqueue rfl (by simp [HcdLifecycleState.setRequest])) ?_
    refine .cons (.retireHardware (linked := true) (cancel := none)
      (by simp [HcdLifecycleState.setRequest])) ?_
    refine .cons (.unlinkEndpoint (busy := false) (cancel := none)
      (by simp [HcdLifecycleState.setRequest])) ?_
    refine .cons (.giveback (cancel := none) (by simp [HcdLifecycleState.setRequest]) valid) ?_
    refine .cons (.deliverCompletion (by simp [HcdLifecycleState.setRequest])) .nil
  · simp [final, ownership, HcdLifecycleState.setRequest, submission, status]

end Driver.Usb.Validation
