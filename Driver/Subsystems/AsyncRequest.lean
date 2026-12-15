import Std

namespace Driver.AsyncRequest

inductive CompletionDecision where
  | deliverAndResubmit
  | dropAndResubmit
  | stop
  deriving DecidableEq, Repr

def CompletionDecision.delivers : CompletionDecision → Bool
  | .deliverAndResubmit => true
  | _ => false

def CompletionDecision.resubmits : CompletionDecision → Bool
  | .deliverAndResubmit | .dropAndResubmit => true
  | .stop => false

/-- Linux USB unlink, shutdown and endpoint stall statuses. -/
def terminalStatuses : List Int := [-104, -2, -108, -32]

/-- A successful packet is deliverable only within the consumer's inclusive
length bounds. Other completion errors discard the packet. -/
def usbInterruptDecision (status : Int) (actualLength minLength maxLength : Nat) :
    CompletionDecision :=
  if status = 0 then
    if minLength ≤ actualLength ∧ actualLength ≤ maxLength then .deliverAndResubmit
    else .dropAndResubmit
  else if status ∈ terminalStatuses then .stop
  else .dropAndResubmit

inductive Context where
  | sleepable
  | atomic
  deriving DecidableEq, Repr

inductive Phase where
  | closed
  | opened
  | closing
  | disconnecting
  | disconnected
  | released
  deriving DecidableEq, Repr

def Phase.removing : Phase → Bool
  | .disconnecting | .disconnected | .released => true
  | _ => false

inductive Request where
  | idle
  | submitted
  | completing (decision : CompletionDecision)
  deriving DecidableEq, Repr

inductive BufferOwner where
  | driver
  | transport
  | callback
  | released
  deriving DecidableEq, Repr

/-- One allocated request and its buffer. After the callback hands the
buffer back to the transport it can still be returning, so quiescence
also requires every callback tail to have finished. -/
structure State where
  phase : Phase := .closed
  request : Request := .idle
  returning : Nat := 0
  deriving DecidableEq, Repr

def State.initial : State := {}

def State.bufferOwner (state : State) : BufferOwner :=
  match state.request with
  | .submitted => .transport
  | .completing _ => .callback
  | .idle => if state.phase = .released then .released else .driver

def State.Quiescent (state : State) : Prop :=
  state.request = .idle ∧ state.returning = 0

instance (state : State) : Decidable state.Quiescent :=
  inferInstanceAs (Decidable (state.request = .idle ∧ state.returning = 0))

def State.Safe (state : State) : Prop :=
  (state.phase = .closed ∨ state.phase = .disconnected ∨ state.phase = .released) →
    state.Quiescent

inductive Event where
  | openRequest (submitted : Bool)
  | beginCompletion (decision : CompletionDecision)
  | finishCompletion (submitted : Bool)
  | returnCallback
  | close
  | disconnect
  | drain
  | release
  deriving DecidableEq, Repr

def Event.context : Event → Context
  | .beginCompletion _ | .finishCompletion _ | .returnCallback => .atomic
  | _ => .sleepable

inductive Effect where
  | none
  | initialSubmit (submitted : Bool)
  /-- `resubmit` records the transport outcome when the callback attempts a
  submission. `none` represents a stopped callback. -/
  | completion (delivered : Bool) (resubmit : Option Bool)
  | drained
  | released
  deriving DecidableEq, Repr

def Effect.attemptsSubmission : Effect → Bool
  | .initialSubmit _ | .completion _ (some _) => true
  | _ => false

/-- Process events are serialized by the client. The process closes the
gate before waiting for the transport to drain. The completion decision
and optional resubmit share the gate's atomic critical section. The
transport supplies the submit outcomes and issues one completion per
accepted submission, followed by its callback return. -/
def State.step (state : State) : Context → Event → Option (Effect × State)
  | .sleepable, .openRequest submitted =>
    if state.phase = .closed then
      some (.initialSubmit submitted,
        if submitted then { state with phase := .opened, request := .submitted } else state)
    else none
  | .atomic, .beginCompletion decision =>
    match state.request with
    | .submitted => some (.none, { state with request := .completing decision })
    | _ => none
  | .atomic, .finishCompletion submitted =>
    match state.request with
    | .completing decision =>
      let enabled := state.phase == .opened
      let resubmit := if enabled && decision.resubmits then some submitted else none
      let request := if resubmit = some true then Request.submitted else .idle
      some (.completion (enabled && decision.delivers) resubmit,
        { state with request, returning := state.returning + 1 })
    | _ => none
  | .atomic, .returnCallback =>
    match state.returning with
    | 0 => none
    | count + 1 => some (.none, { state with returning := count })
  | .sleepable, .close =>
    match state.phase with
    | .opened => some (.none, { state with phase := .closing })
    | .closed | .disconnected => some (.none, state)
    | _ => none
  | .sleepable, .disconnect =>
    match state.phase with
    | .opened | .closed => some (.none, { state with phase := .disconnecting })
    | _ => none
  | .sleepable, .drain =>
    if state.Quiescent then
      match state.phase with
      | .closing => some (.drained, { state with phase := .closed })
      | .disconnecting => some (.drained, { state with phase := .disconnected })
      | _ => none
    else none
  | .sleepable, .release =>
    if state.phase = .disconnected ∧ state.Quiescent then
      some (.released, { state with phase := .released })
    else none
  | _, _ => none

def State.schedule (state : State) : List (Context × Event) → Option (List Effect × State)
  | [] => some ([], state)
  | (context, event) :: rest => do
    let (effect, next) ← state.step context event
    let (effects, final) ← next.schedule rest
    return (effect :: effects, final)

end Driver.AsyncRequest
