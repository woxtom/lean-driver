import Std

namespace Driver.Usb.Roles

inductive DataRole where
  | host | device
  deriving DecidableEq, Repr

inductive Operation where
  | start (role : DataRole)
  | stop (role : DataRole)
  deriving DecidableEq, Repr

structure Work where
  sequence : Nat
  operation : Operation
  deriving DecidableEq, Repr

inductive Phase where
  | idle
  | starting (role : DataRole)
  | running (role : DataRole)
  | stopping (role : DataRole)
  deriving DecidableEq, Repr

/-- A role switch has one worker. A new request replaces the target even while
    a previous operation is running, without starting overlapping work. -/
structure State where
  desired : Option DataRole
  phase : Phase
  sequence : Nat
  deriving DecidableEq, Repr

def State.initial : State := ⟨none, .idle, 0⟩

def State.request (state : State) (role : Option DataRole) : State :=
  { state with desired := role }

def State.inFlight (state : State) : Option Work :=
  match state.phase with
  | .starting role => some ⟨state.sequence, .start role⟩
  | .stopping role => some ⟨state.sequence, .stop role⟩
  | _ => none

def State.schedule (state : State) : Option (Work × State) :=
  match state.phase, state.desired with
  | .idle, some role =>
      let sequence := state.sequence + 1
      some (⟨sequence, .start role⟩, { state with phase := .starting role, sequence })
  | .running role, desired =>
      if desired = some role then
        none
      else
        let sequence := state.sequence + 1
        some (⟨sequence, .stop role⟩, { state with phase := .stopping role, sequence })
  | _, _ => none

/-- A successful stop certifies that the old engine has stopped its I/O and
    released its DMA, IRQ and child-device resources. A failed start has
    already unwound any resources it acquired. Failed stops retain ownership. -/
def State.finish (state : State) (work : Work) (success : Bool) : Option State :=
  if state.inFlight = some work then
    match work.operation with
    | .start role => some { state with phase := if success then .running role else .idle }
    | .stop role => some { state with phase := if success then .idle else .running role }
  else
    none

def State.readyRole (state : State) : Option DataRole :=
  match state.phase with
  | .running role => if state.desired = some role then some role else none
  | _ => none

theorem startRequiresIdle {state next : State} {sequence : Nat} {role : DataRole}
    (work : state.schedule = some (⟨sequence, .start role⟩, next)) :
    state.phase = .idle ∧ state.desired = some role := by
  cases phase : state.phase <;> cases desired : state.desired <;> simp [State.schedule, phase, desired] at work ⊢
  exact work.1.2

theorem noOverlappingWork {state : State} {work : Work} (active : state.inFlight = some work) :
    state.schedule = none := by
  cases phase : state.phase <;> simp_all [State.inFlight, State.schedule] <;> cases state.desired <;> rfl

theorem rejectsStaleCompletion {state : State} {work : Work}
    (stale : state.sequence ≠ work.sequence) : state.finish work success = none := by
  have invalid : state.inFlight ≠ some work := by
    intro current
    cases phase : state.phase <;> simp [State.inFlight, phase] at current
    · exact stale (congrArg Work.sequence current)
    · exact stale (congrArg Work.sequence current)
  simp [State.finish, invalid]

theorem failedStopRetainsOldRole {state next : State} {sequence : Nat} {role : DataRole}
    (result : state.finish ⟨sequence, .stop role⟩ false = some next) :
    next.phase = .running role := by
  simp [State.finish] at result
  rw [← result.2]

theorem nextActionAfterFailedStopCannotStart {state next after : State} {sequence : Nat} {old new : DataRole}
    (failed : state.finish ⟨sequence, .stop old⟩ false = some next) :
    next.schedule ≠ some (⟨retry, .start new⟩, after) := by
  intro started
  have idle := (startRequiresIdle started).1
  rw [failedStopRetainsOldRole failed] at idle
  contradiction

private def startHost : State := ⟨some .host, .starting .host, 1⟩
private def stopHost : State := ⟨some .device, .stopping .host, 2⟩

example : (State.initial.request (some .host)).schedule = some (⟨1, .start .host⟩, startHost) :=
  by decide

example : (startHost.request (some .device)).finish ⟨1, .start .host⟩ true =
    some ⟨some .device, .running .host, 1⟩ := by decide

example : State.schedule ⟨some .device, .running .host, 1⟩ =
    some (⟨2, .stop .host⟩, stopHost) := by decide

example : stopHost.finish ⟨2, .stop .host⟩ true = some ⟨some .device, .idle, 2⟩ :=
  by decide

example : State.schedule ⟨some .device, .idle, 2⟩ =
    some (⟨3, .start .device⟩, ⟨some .device, .starting .device, 3⟩) := by decide

end Driver.Usb.Roles
