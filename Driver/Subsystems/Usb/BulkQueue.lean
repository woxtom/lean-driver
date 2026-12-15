import Driver.Subsystems.AsyncRequest

namespace Driver.Usb.BulkQueue

open AsyncRequest (Context)

inductive Direction where
  | input
  | output
  deriving DecidableEq, Repr

inductive Phase where
  | live
  | removing
  | disconnected
  | released
  deriving DecidableEq, Repr

inductive CompletionSource where
  | transport
  | syscallKill
  | disconnectKill
  deriving DecidableEq, Repr

inductive Stage where
  | submitted
  | callback
  | returning
  | retired
  | quiesced
  deriving DecidableEq, Repr

inductive WaitResult where
  | completed
  | timedOut
  | interrupted
  deriving DecidableEq, Repr

inductive BufferOwner where
  | process
  | transport
  | callback
  deriving DecidableEq, Repr

structure Operation where
  file : Nat
  direction : Direction
  deriving DecidableEq, Repr

structure Transfer where
  operation : Operation
  stage : Stage := .submitted
  waitResult : Option WaitResult := none
  deriving DecidableEq, Repr

def Transfer.bufferOwner (transfer : Transfer) : BufferOwner :=
  match transfer.stage with
  | .submitted => .transport
  | .callback | .returning => .callback
  | .retired | .quiesced => .process

def Transfer.completionPublished (transfer : Transfer) : Bool :=
  match transfer.stage with
  | .returning | .retired | .quiesced => true
  | _ => false

inductive TransferEvent where
  | beginCompletion (source : CompletionSource)
  | wakeWaiter
  | returnCallback
  | endWait (result : WaitResult)
  | finishKill
  deriving DecidableEq, Repr

def TransferEvent.context : TransferEvent → Context
  | .beginCompletion _ | .wakeWaiter | .returnCallback => .atomic
  | .endWait _ | .finishKill => .sleepable

def CompletionSource.allowed (source : CompletionSource) (phase : Phase)
    (transfer : Transfer) : Prop :=
  match source with
  | .transport => True
  | .syscallKill => transfer.waitResult.isSome = true
  | .disconnectKill => phase = .removing

instance (source : CompletionSource) (phase : Phase) (transfer : Transfer) :
    Decidable (source.allowed phase transfer) := by
  cases source <;> unfold CompletionSource.allowed <;> infer_instance

/-- The host transport supplies each callback. Finishing the synchronous kill
requires both a returned wait and the end of the callback tail. -/
def Transfer.step (transfer : Transfer) (phase : Phase) : TransferEvent → Option Transfer
  | .beginCompletion source =>
    if transfer.stage = .submitted ∧ source.allowed phase transfer then
      some { transfer with stage := .callback }
    else none
  | .wakeWaiter =>
    if transfer.stage = .callback then some { transfer with stage := .returning } else none
  | .returnCallback =>
    if transfer.stage = .returning then some { transfer with stage := .retired } else none
  | .endWait result =>
    if transfer.waitResult = none ∧
        (result = .completed → transfer.completionPublished = true) then
      some { transfer with waitResult := some result }
    else none
  | .finishKill =>
    if transfer.stage = .retired ∧ transfer.waitResult.isSome = true then
      some { transfer with stage := .quiesced }
    else none

/-- Requests carry fresh logical tickets rather than reusable slot numbers. -/
def takeTicket (ticket : Nat) : List (Nat × α) → Option (α × List (Nat × α))
  | [] => none
  | (key, value) :: rest =>
    if key = ticket then some (value, rest)
    else
      match takeTicket ticket rest with
      | none => none
      | some (result, remaining) => some (result, (key, value) :: remaining)

/-- The queue depth counts successful admissions whose syscalls have not yet
returned their slots. A prepared request has a process-owned allocation and
holds its file reference, but has not acquired a slot. -/
structure State where
  depth : Nat
  phase : Phase := .live
  files : List Nat := []
  pending : List (Nat × Operation) := []
  active : List (Nat × Transfer) := []
  nextFile : Nat := 0
  nextTicket : Nat := 0
  deriving DecidableEq, Repr

def State.initial (depth : Nat) : State := { depth }

def State.filesInUse (state : State) : List Nat :=
  state.pending.map (fun entry => entry.2.file) ++
    state.active.map (fun entry => entry.2.operation.file)

def State.tickets (state : State) : List Nat :=
  state.pending.map Prod.fst ++ state.active.map Prod.fst

inductive Event where
  | openFile
  | closeFile (file : Nat)
  | prepare (file : Nat) (direction : Direction)
  | submit (ticket : Nat) (accepted : Bool)
  | transfer (ticket : Nat) (event : TransferEvent)
  | reclaim (ticket : Nat)
  | disconnect
  | drain
  | release
  deriving DecidableEq, Repr

def Event.context : Event → Context
  | .transfer _ event => event.context
  | _ => .sleepable

inductive Effect where
  | none
  | opened (file : Nat)
  | prepared (ticket : Nat)
  | noDevice
  | queueFull
  | submitted (ticket : Nat) (accepted : Bool)
  | notified (ticket : Nat)
  | returnedSlot (ticket : Nat)
  | gateClosed
  | bindingReleased
  | released
  deriving DecidableEq, Repr

def Effect.attemptsSubmission : Effect → Bool
  | .submitted _ _ => true
  | _ => false

def State.submit (state : State) (ticket : Nat) (accepted : Bool) : Option (Effect × State) := do
  let (operation, pending) ← takeTicket ticket state.pending
  let next := { state with pending }
  if state.phase ≠ .live then return (.noDevice, next)
  else if state.depth ≤ state.active.length then return (.queueFull, next)
  else if accepted then
    return (.submitted ticket true,
      { next with active := (ticket, { operation }) :: state.active })
  else return (.submitted ticket false, next)

def State.transferStep (state : State) (ticket : Nat) (event : TransferEvent) :
    Option (Effect × State) := do
  let (transfer, active) ← takeTicket ticket state.active
  let updated ← transfer.step state.phase event
  let effect := if event = .wakeWaiter then Effect.notified ticket else .none
  return (effect, { state with active := (ticket, updated) :: active })

def State.reclaim (state : State) (ticket : Nat) : Option (Effect × State) := do
  let (transfer, active) ← takeTicket ticket state.active
  if transfer.stage = .quiesced then
    return (.returnedSlot ticket, { state with active })
  else none

/-- Open and admission are serialized with closing the gate. One submit step
covers reserving a slot, anchoring, and calling the transport, including
unanchoring and rollback on failure. Transfer events for distinct tickets can
interleave, including while disconnect is waiting outside the admission lock. -/
def State.run (state : State) : Event → Option (Effect × State)
  | .openFile =>
    if state.phase = .live then
      some (.opened state.nextFile,
        { state with files := state.nextFile :: state.files, nextFile := state.nextFile + 1 })
    else some (.noDevice, state)
  | .closeFile file =>
    if file ∈ state.files ∧ file ∉ state.filesInUse then
      some (.none, { state with files := state.files.erase file })
    else none
  | .prepare file direction =>
    if file ∈ state.files then
      if state.phase = .live then
        some (.prepared state.nextTicket,
          { state with
            pending := (state.nextTicket, { file, direction }) :: state.pending
            nextTicket := state.nextTicket + 1 })
      else some (.noDevice, state)
    else none
  | .submit ticket accepted => state.submit ticket accepted
  | .transfer ticket event => state.transferStep ticket event
  | .reclaim ticket => state.reclaim ticket
  | .disconnect =>
    if state.phase = .live then some (.gateClosed, { state with phase := .removing }) else none
  | .drain =>
    if state.phase = .removing ∧ state.active = [] then
      some (.bindingReleased, { state with phase := .disconnected })
    else none
  | .release =>
    if state.phase = .disconnected ∧ state.active = [] ∧
        state.files = [] ∧ state.pending = [] then
      some (.released, { state with phase := .released })
    else none

def State.step (state : State) (context : Context) (event : Event) : Option (Effect × State) :=
  if event.context = context ∧ state.phase ≠ .released then state.run event else none

def State.schedule (state : State) : List (Context × Event) → Option (List Effect × State)
  | [] => some ([], state)
  | (context, event) :: rest => do
    let (effect, next) ← state.step context event
    let (effects, final) ← next.schedule rest
    return (effect :: effects, final)

end Driver.Usb.BulkQueue
