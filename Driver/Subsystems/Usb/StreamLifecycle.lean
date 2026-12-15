import Driver.Subsystems.AsyncRequest

namespace Driver.Usb.StreamLifecycle

open AsyncRequest (Context)

/-- The input user can retain demand while the transport gate is closed.
`draining` represents the task holding the lifecycle mutex across cancellation. -/
structure State where
  transfer : AsyncRequest.State := .initial
  opened : Bool := false
  suspended : Bool := false
  resetting : Bool := false
  resetFailed : Bool := false
  draining : Bool := false
  deriving DecidableEq, Repr

def State.initial : State := {}

def State.paused (state : State) : Bool := state.suspended || state.resetting

inductive Event where
  | openInput (endpointValid submitted : Bool)
  | closeInput
  | disconnect
  | suspend
  | preReset
  | drain
  | resume (endpointValid submitted : Bool)
  | postReset (endpointValid setupOK submitted : Bool)
  | resetResume (endpointValid setupOK submitted : Bool)
  | beginCompletion (decision : AsyncRequest.CompletionDecision)
  | finishCompletion (submitted : Bool)
  | returnCallback
  | release
  deriving DecidableEq, Repr

def Event.context : Event → Context
  | .beginCompletion _ | .finishCompletion _ | .returnCallback => .atomic
  | _ => .sleepable

/-- `none` for the validation and setup fields means that the operation was
skipped. The model records success and failure independently of Linux errno. -/
structure Effect where
  transfer : AsyncRequest.Effect := .none
  endpointValid : Option Bool := none
  setupOK : Option Bool := none
  failed : Bool := false
  deriving DecidableEq, Repr

def State.transferStep (state : State) (event : AsyncRequest.Event) :
    Option (Effect × State) := do
  let (effect, transfer) ← state.transfer.step event.context event
  return ({ transfer := effect }, { state with transfer })

def State.quiesce (state : State) (event : AsyncRequest.Event) :
    Option (Effect × State) :=
  ({ state with draining := true }).transferStep event

def State.finishDrain (state : State) : Option (Effect × State) :=
  if state.draining && decide state.transfer.Quiescent then
    if state.transfer.phase = .closed then
      some ({ transfer := .drained }, { state with draining := false })
    else
      ({ state with draining := false }).transferStep .drain
  else none

def State.submit (state : State) (effect : Effect) (submitted : Bool) :
    Option (Effect × State) := do
  let (transferEffect, transfer) ← state.transfer.step .sleepable (.openRequest submitted)
  return ({ effect with transfer := transferEffect, failed := !submitted }, { state with transfer })

def State.openInput (state : State) (endpointValid submitted : Bool) :
    Option (Effect × State) :=
  if state.opened then some ({}, state)
  else if state.paused then some ({}, { state with opened := true })
  else if state.resetFailed then some ({ failed := true }, state)
  else
    let effect : Effect := { endpointValid := some endpointValid, failed := !endpointValid }
    if endpointValid then
      ({ state with opened := submitted }).submit effect submitted
    else some (effect, state)

def State.resume (state : State) (endpointValid submitted : Bool) :
    Option (Effect × State) :=
  if !state.suspended then some ({}, state)
  else
    let awake := { state with suspended := false }
    if state.resetting then some ({}, awake)
    else if state.resetFailed then some ({ failed := true }, awake)
    else
      let effect : Effect := { endpointValid := some endpointValid, failed := !endpointValid }
      if endpointValid && state.opened then awake.submit effect submitted
      else some (effect, awake)

def State.recover (state : State) (endpointValid setupOK submitted : Bool) :
    Option (Effect × State) :=
  let restored := endpointValid && setupOK
  let next := { state with resetFailed := !restored }
  let effect : Effect := {
    endpointValid := some endpointValid
    setupOK := if endpointValid then some setupOK else none
    failed := !restored }
  if restored && state.opened && !state.paused then next.submit effect submitted
  else some (effect, next)

/-- The task retains the mutex from closing a gate until the last callback
tail returns. Completion and submission outcomes are supplied by the transport. -/
def State.step (state : State) (context : Context) (event : Event) : Option (Effect × State) :=
  match context, event with
  | .atomic, .beginCompletion decision => state.transferStep (.beginCompletion decision)
  | .atomic, .finishCompletion submitted => state.transferStep (.finishCompletion submitted)
  | .atomic, .returnCallback => state.transferStep .returnCallback
  | .sleepable, .drain => state.finishDrain
  | .sleepable, .release =>
    if state.draining then none else state.transferStep .release
  | .sleepable, .closeInput =>
    if state.draining then none
    else ({ state with opened := false }).quiesce .close
  | .sleepable, event =>
    if state.draining || state.transfer.phase.removing then none
    else match event with
      | .openInput valid submitted => state.openInput valid submitted
      | .disconnect => ({ state with opened := false }).quiesce .disconnect
      | .suspend => ({ state with suspended := true }).quiesce .close
      | .preReset => ({ state with resetting := true }).quiesce .close
      | .resume valid submitted => state.resume valid submitted
      | .postReset valid setupOK submitted =>
        if state.resetting then
          ({ state with resetting := false }).recover valid setupOK submitted
        else none
      | .resetResume valid setupOK submitted =>
        if state.suspended && !state.resetting then
          ({ state with suspended := false }).recover valid setupOK submitted
        else none
      | _ => none
  | _, _ => none

def State.schedule (state : State) (events : List Event) : Option (List Effect × State) :=
  match events with
  | [] => some ([], state)
  | event :: rest => do
    let (effect, next) ← state.step event.context event
    let (effects, final) ← next.schedule rest
    return (effect :: effects, final)

end Driver.Usb.StreamLifecycle
