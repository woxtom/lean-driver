import Driver.Subsystems.AsyncRequest

namespace Driver.AsyncRequest

theorem usbInterruptDelivers (status : Int) (actual minimum maximum : Nat) :
    (usbInterruptDecision status actual minimum maximum).delivers = true ↔
      status = 0 ∧ minimum ≤ actual ∧ actual ≤ maximum := by
  by_cases ok : status = 0
  · by_cases bounded : minimum ≤ actual ∧ actual ≤ maximum <;>
      simp [usbInterruptDecision, CompletionDecision.delivers, ok, bounded]
  · by_cases terminal : status ∈ terminalStatuses <;>
      simp [usbInterruptDecision, CompletionDecision.delivers, ok, terminal]

theorem usbInterruptResubmits (status : Int) (actual minimum maximum : Nat) :
    (usbInterruptDecision status actual minimum maximum).resubmits = true ↔
      status ∉ terminalStatuses := by
  by_cases ok : status = 0
  · subst status
    by_cases bounded : minimum ≤ actual ∧ actual ≤ maximum <;>
      simp [usbInterruptDecision, CompletionDecision.resubmits, terminalStatuses, bounded]
  · by_cases terminal : status ∈ terminalStatuses <;>
      simp [usbInterruptDecision, CompletionDecision.resubmits, ok, terminal]

variable {state next : State} {context : Context} {event : Event} {effect : Effect}

theorem State.initialSafe : State.initial.Safe := by
  simp [State.Safe, State.Quiescent, State.initial]

theorem State.stepUsesContext (accepted : state.step context event = some (effect, next)) :
    event.context = context := by
  cases context <;> cases event <;> first | rfl | contradiction

theorem State.stepSafe (safe : state.Safe)
    (accepted : state.step context event = some (effect, next)) : next.Safe := by
  cases context <;> cases event <;> simp only [State.step] at accepted <;>
    repeat (first | split at accepted | contradiction)
  all_goals
    try simp only [Option.some.injEq, Prod.mk.injEq] at accepted
    obtain ⟨rfl, rfl⟩ := accepted
  all_goals simp_all [State.Safe, State.Quiescent]

theorem State.scheduleSafe {events : List (Context × Event)} {effects : List Effect}
    (safe : state.Safe) (accepted : state.schedule events = some (effects, next)) :
    next.Safe := by
  induction events generalizing state effects with
  | nil =>
    simp [State.schedule] at accepted
    exact accepted.2 ▸ safe
  | cons head tail ih =>
    rcases head with ⟨context, event⟩
    cases firstStep : state.step context event with
    | none => simp [State.schedule, firstStep] at accepted
    | some step =>
      rcases step with ⟨effect, middle⟩
      cases rest : middle.schedule tail with
      | none => simp [State.schedule, firstStep, rest] at accepted
      | some result =>
        rcases result with ⟨effects', final⟩
        simp [State.schedule, firstStep, rest] at accepted
        obtain ⟨_, rfl⟩ := accepted
        exact ih (State.stepSafe safe firstStep) rest

theorem State.releasesOnlyWhenDrained
    (accepted : state.step context .release = some (effect, next)) :
    state.phase = .disconnected ∧ state.Quiescent ∧ next.bufferOwner = .released := by
  have ctx := State.stepUsesContext accepted
  change .sleepable = context at ctx
  subst context
  by_cases ready : state.phase = .disconnected ∧ state.Quiescent
  · simp [State.step, ready] at accepted
    obtain ⟨_, rfl⟩ := accepted
    exact ⟨ready.1, ready.2, by simp [State.bufferOwner, ready.2.1]⟩
  · simp [State.step, ready] at accepted

theorem State.drainRequiresQuiescence
    (accepted : state.step context .drain = some (effect, next)) :
    state.Quiescent := by
  have ctx := State.stepUsesContext accepted
  change .sleepable = context at ctx
  subst context
  by_cases quiet : state.Quiescent
  · exact quiet
  · simp [State.step, quiet] at accepted

theorem State.quiescentRejectsAtomic (quiet : state.Quiescent) (atomic : event.context = .atomic) :
    state.step .atomic event = none := by
  cases event <;> simp_all [Event.context, State.step, State.Quiescent]

theorem State.finishUsbPacket {status : Int} {actual minimum maximum : Nat}
    {submitted : Bool} {resubmit : Option Bool}
    (request : state.request = .completing (usbInterruptDecision status actual minimum maximum))
    (accepted : state.step .atomic (.finishCompletion submitted) =
      some (.completion true resubmit, next)) :
    state.phase = .opened ∧ status = 0 ∧ minimum ≤ actual ∧ actual ≤ maximum := by
  simp only [State.step, request, Option.some.injEq, Prod.mk.injEq,
    Effect.completion.injEq, Bool.and_eq_true, beq_iff_eq] at accepted
  exact ⟨accepted.1.1.1, (usbInterruptDelivers status actual minimum maximum).mp accepted.1.1.2⟩

theorem State.completionWithoutOpen (notOpen : state.phase ≠ .opened)
    (request : state.request = .completing decision) (submitted : Bool) :
    state.step .atomic (.finishCompletion submitted) =
      some (.completion false none,
        { state with request := .idle, returning := state.returning + 1 }) := by
  simp [State.step, request, notOpen]

theorem State.disconnectStartsRemoval
    (accepted : state.step context .disconnect = some (effect, next)) :
    next.phase = .disconnecting := by
  cases context <;> cases phase : state.phase <;> simp [State.step, phase] at accepted
  all_goals
    obtain ⟨_, rfl⟩ := accepted
    rfl

theorem State.stepWhileRemoving (removing : state.phase.removing = true)
    (accepted : state.step context event = some (effect, next)) :
    next.phase.removing = true ∧ effect.attemptsSubmission = false := by
  cases phase : state.phase <;> try simp [phase, Phase.removing] at removing
  all_goals
    cases context <;> cases event <;> simp only [State.step, phase] at accepted <;>
      repeat (first | split at accepted | contradiction)
  all_goals simp_all [Phase.removing, Effect.attemptsSubmission]
  all_goals
    obtain ⟨rfl, rfl⟩ := accepted
    simp_all [Phase.removing, Effect.attemptsSubmission]

theorem State.scheduleWhileRemoving {events : List (Context × Event)} {effects : List Effect}
    (removing : state.phase.removing = true)
    (accepted : state.schedule events = some (effects, next)) :
    next.phase.removing = true ∧ ∀ effect ∈ effects, effect.attemptsSubmission = false := by
  induction events generalizing state effects with
  | nil =>
    simp [State.schedule] at accepted
    obtain ⟨rfl, rfl⟩ := accepted
    simp [removing]
  | cons head tail ih =>
    rcases head with ⟨context, event⟩
    cases firstStep : state.step context event with
    | none => simp [State.schedule, firstStep] at accepted
    | some step =>
      rcases step with ⟨effect, middle⟩
      cases rest : middle.schedule tail with
      | none => simp [State.schedule, firstStep, rest] at accepted
      | some result =>
        rcases result with ⟨effects', final⟩
        simp [State.schedule, firstStep, rest] at accepted
        obtain ⟨rfl, rfl⟩ := accepted
        obtain ⟨stillRemoving, noSubmit⟩ := State.stepWhileRemoving removing firstStep
        obtain ⟨finalRemoving, restNoSubmit⟩ := ih stillRemoving rest
        refine ⟨finalRemoving, ?_⟩
        intro item member
        cases List.mem_cons.mp member with
        | inl same => exact same.symm ▸ noSubmit
        | inr belongs => exact restNoSubmit item belongs

theorem State.initialSubmitFailure (closed : state.phase = .closed) :
    state.step .sleepable (.openRequest false) = some (.initialSubmit false, state) := by
  simp [State.step, closed]

theorem State.closeAndReopen (opened : state.phase = .opened) (quiet : state.Quiescent) :
    state.schedule [(.sleepable, .close), (.sleepable, .drain),
      (.sleepable, .openRequest true)] =
      some ([.none, .drained, .initialSubmit true], { state with request := .submitted }) := by
  simp [State.schedule, State.step, opened, State.Quiescent, quiet.1, quiet.2]

end Driver.AsyncRequest
