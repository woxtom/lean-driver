import Driver.Proofs.AsyncRequest
import Driver.Subsystems.Usb.StreamLifecycle

namespace Driver.Usb.StreamLifecycle

variable {state next : State} {effect : Effect} {event : Event} {context : AsyncRequest.Context}

theorem State.transferStepProjects {event : AsyncRequest.Event}
    (accepted : state.transferStep event = some (effect, next)) :
    state.transfer.step event.context event = some (effect.transfer, next.transfer) := by
  cases result : state.transfer.step event.context event with
  | none => simp [State.transferStep, result] at accepted
  | some resultPair =>
    rcases resultPair with ⟨observed, transfer⟩
    simp [State.transferStep, result] at accepted
    obtain ⟨rfl, rfl⟩ := accepted
    rfl

theorem State.finishCompletionProjects {submitted : Bool}
    (accepted : state.step .atomic (.finishCompletion submitted) = some (effect, next)) :
    state.transfer.step .atomic (.finishCompletion submitted) =
      some (effect.transfer, next.transfer) := by
  exact State.transferStepProjects accepted

theorem State.finishCompletionWithGateClosed (closed : state.transfer.phase ≠ .opened)
    (pending : state.transfer.request = .completing decision) (submitted : Bool) :
    state.step .atomic (.finishCompletion submitted) =
      some ({ transfer := .completion false none },
        { state with transfer :=
          { state.transfer with request := .idle, returning := state.transfer.returning + 1 } }) := by
  simp [State.step, State.transferStep, AsyncRequest.Event.context,
    AsyncRequest.State.completionWithoutOpen closed pending]

private theorem State.transferStepSafe {event : AsyncRequest.Event}
    (accepted : state.transferStep event = some (effect, next)) (safe : state.transfer.Safe) :
    next.transfer.Safe :=
  AsyncRequest.State.stepSafe safe (State.transferStepProjects accepted)

private theorem State.submitSafe {prior : Effect} {submitted : Bool}
    (accepted : state.submit prior submitted = some (effect, next)) (safe : state.transfer.Safe) :
    next.transfer.Safe := by
  cases result : state.transfer.step .sleepable (.openRequest submitted) with
  | none => simp [State.submit, result] at accepted
  | some resultPair =>
    rcases resultPair with ⟨observed, transfer⟩
    simp [State.submit, result] at accepted
    obtain ⟨rfl, rfl⟩ := accepted
    exact AsyncRequest.State.stepSafe safe result

private theorem State.openInputSafe {valid submitted : Bool} (safe : state.transfer.Safe)
    (accepted : state.openInput valid submitted = some (effect, next)) : next.transfer.Safe := by
  unfold State.openInput at accepted
  split at accepted
  · cases accepted; exact safe
  · split at accepted
    · cases accepted; exact safe
    · split at accepted
      · cases accepted; exact safe
      · split at accepted
        · exact State.submitSafe accepted safe
        · cases accepted; exact safe

private theorem State.resumeSafe {valid submitted : Bool} (safe : state.transfer.Safe)
    (accepted : state.resume valid submitted = some (effect, next)) : next.transfer.Safe := by
  unfold State.resume at accepted
  split at accepted
  · cases accepted; exact safe
  · split at accepted
    · cases accepted; exact safe
    · split at accepted
      · cases accepted; exact safe
      · split at accepted
        · exact State.submitSafe accepted safe
        · cases accepted; exact safe

private theorem State.recoverSafe {valid setupOK submitted : Bool}
    (accepted : state.recover valid setupOK submitted = some (effect, next)) (safe : state.transfer.Safe) :
    next.transfer.Safe := by
  by_cases ready : (valid && setupOK && state.opened && !state.paused) = true
  · simp only [State.recover, if_pos ready] at accepted
    exact State.submitSafe accepted safe
  · simp only [State.recover, if_neg ready, Option.some.injEq, Prod.mk.injEq] at accepted
    obtain ⟨_, rfl⟩ := accepted
    exact safe

private theorem State.finishDrainSafe (safe : state.transfer.Safe)
    (accepted : state.finishDrain = some (effect, next)) : next.transfer.Safe := by
  unfold State.finishDrain at accepted
  split at accepted
  · split at accepted
    · cases accepted; exact safe
    · exact State.transferStepSafe accepted safe
  · contradiction

private theorem State.quiesceSafe {event : AsyncRequest.Event}
    (accepted : state.quiesce event = some (effect, next)) (safe : state.transfer.Safe) :
    next.transfer.Safe :=
  State.transferStepSafe (state := { state with draining := true }) accepted safe

theorem State.stepTransferSafe (safe : state.transfer.Safe)
    (accepted : state.step context event = some (effect, next)) : next.transfer.Safe := by
  cases context <;> cases event <;> simp only [State.step] at accepted
  all_goals
    try first
    | contradiction
    | exact State.transferStepSafe accepted safe
    | exact State.finishDrainSafe (accepted := accepted) safe
  all_goals
    split at accepted
    · contradiction
    · first
      | exact State.transferStepSafe accepted safe
      | exact State.quiesceSafe accepted safe
      | exact State.openInputSafe safe accepted
      | exact State.resumeSafe safe accepted
      | contradiction
      | split at accepted
        · exact State.recoverSafe accepted safe
        · contradiction

theorem State.drainRequiresQuiescence
    (accepted : state.step .sleepable .drain = some (effect, next)) :
    state.transfer.Quiescent := by
  by_cases quiet : state.transfer.Quiescent
  · exact quiet
  · simp [State.step, State.finishDrain, quiet] at accepted

private theorem State.quiesceClosesGate
    (accepted : state.quiesce .close = some (effect, next)) :
    next.transfer.phase ≠ .opened := by
  have projected := State.transferStepProjects accepted
  cases phase : state.transfer.phase <;> simp [AsyncRequest.State.step, State.quiesce,
    AsyncRequest.Event.context, phase] at projected
  all_goals
    rw [← projected.2]
    simp [phase]

theorem State.suspendClosesGate
    (accepted : state.step .sleepable .suspend = some (effect, next)) :
    next.transfer.phase ≠ .opened := by
  simp only [State.step] at accepted
  split at accepted
  · contradiction
  · exact State.quiesceClosesGate accepted

theorem State.preResetClosesGate
    (accepted : state.step .sleepable .preReset = some (effect, next)) :
    next.transfer.phase ≠ .opened := by
  simp only [State.step] at accepted
  split at accepted
  · contradiction
  · exact State.quiesceClosesGate accepted

theorem State.sleepableWhileDraining (draining : state.draining = true) (other : event ≠ .drain) :
    state.step .sleepable event = none := by
  cases event <;> simp_all [State.step]

private theorem State.transferStepKeepsDemand {event : AsyncRequest.Event}
    (accepted : state.transferStep event = some (effect, next)) : next.opened = state.opened := by
  cases result : state.transfer.step event.context event with
  | none => simp [State.transferStep, result] at accepted
  | some resultPair =>
    rcases resultPair with ⟨observed, transfer⟩
    simp [State.transferStep, result] at accepted
    obtain ⟨rfl, rfl⟩ := accepted
    rfl

theorem State.closeDisablesRestart
    (accepted : state.step .sleepable .closeInput = some (effect, next)) :
    next.opened = false ∧ next.transfer.phase ≠ .opened := by
  simp only [State.step] at accepted
  split at accepted
  · contradiction
  · exact ⟨State.transferStepKeepsDemand (state := { state with opened := false, draining := true })
      accepted, State.quiesceClosesGate accepted⟩

private theorem State.recoverSubmissionRequiresReady {valid setupOK submitted : Bool}
    (accepted : state.recover valid setupOK submitted = some (effect, next))
    (attempted : effect.transfer.attemptsSubmission = true) :
    state.opened = true ∧ state.paused = false ∧ valid = true ∧ setupOK = true := by
  by_cases ready : (valid && setupOK && state.opened && !state.paused) = true
  · simpa [Bool.and_eq_true, and_comm, and_left_comm, and_assoc] using ready
  · simp [State.recover, ready] at accepted
    obtain ⟨rfl, rfl⟩ := accepted
    contradiction

theorem State.postResetSubmissionRequiresReady {valid setupOK submitted : Bool}
    (accepted : state.step .sleepable (.postReset valid setupOK submitted) = some (effect, next))
    (attempted : effect.transfer.attemptsSubmission = true) :
    state.opened = true ∧ state.suspended = false ∧ valid = true ∧ setupOK = true := by
  simp only [State.step] at accepted
  split at accepted
  · contradiction
  · split at accepted
    · simpa [State.paused] using State.recoverSubmissionRequiresReady accepted attempted
    · contradiction

theorem State.resetResumeSubmissionRequiresReady {valid setupOK submitted : Bool}
    (accepted : state.step .sleepable (.resetResume valid setupOK submitted) = some (effect, next))
    (attempted : effect.transfer.attemptsSubmission = true) :
    state.opened = true ∧ state.resetting = false ∧ valid = true ∧ setupOK = true := by
  simp only [State.step] at accepted
  split at accepted
  · contradiction
  · split at accepted
    · simpa [State.paused] using State.recoverSubmissionRequiresReady accepted attempted
    · contradiction

theorem State.resumeSubmissionRequiresReady {valid submitted : Bool}
    (accepted : state.step .sleepable (.resume valid submitted) = some (effect, next))
    (attempted : effect.transfer.attemptsSubmission = true) :
    state.opened = true ∧ state.resetting = false ∧ state.resetFailed = false ∧ valid = true := by
  simp only [State.step, State.resume] at accepted
  split at accepted
  · contradiction
  · split at accepted
    · cases accepted; contradiction
    · split at accepted
      · cases accepted; contradiction
      · rename_i resetFinished
        split at accepted
        · cases accepted; contradiction
        · rename_i setupOK
          split at accepted
          · rename_i ready
            simp only [Bool.and_eq_true] at ready
            simp_all
          · cases accepted; contradiction

theorem State.disconnectStartsRemoval
    (accepted : state.step .sleepable .disconnect = some (effect, next)) :
    next.transfer.phase = .disconnecting := by
  simp only [State.step, State.quiesce] at accepted
  split at accepted
  · contradiction
  · exact AsyncRequest.State.disconnectStartsRemoval (State.transferStepProjects accepted)

private theorem State.transferStepWhileRemoving {event : AsyncRequest.Event}
    (accepted : state.transferStep event = some (effect, next))
    (removing : state.transfer.phase.removing = true) :
    next.transfer.phase.removing = true ∧ effect.transfer.attemptsSubmission = false :=
  AsyncRequest.State.stepWhileRemoving removing (State.transferStepProjects accepted)

private theorem State.finishDrainWhileRemoving
    (accepted : state.finishDrain = some (effect, next)) (removing : state.transfer.phase.removing = true) :
    next.transfer.phase.removing = true ∧ effect.transfer.attemptsSubmission = false := by
  unfold State.finishDrain at accepted
  split at accepted
  · split at accepted
    · cases accepted
      simp_all [AsyncRequest.Phase.removing]
    · exact State.transferStepWhileRemoving accepted removing
  · contradiction

theorem State.stepWhileRemoving (removing : state.transfer.phase.removing = true)
    (accepted : state.step context event = some (effect, next)) :
    next.transfer.phase.removing = true ∧ effect.transfer.attemptsSubmission = false := by
  cases context <;> cases event <;> simp [State.step, removing, State.quiesce] at accepted
  all_goals
    first
    | exact State.transferStepWhileRemoving accepted removing
    | exact State.finishDrainWhileRemoving accepted removing
    | exact State.transferStepWhileRemoving accepted.2 removing

theorem State.releaseRequiresQuiescence
    (accepted : state.step .sleepable .release = some (effect, next)) :
    state.transfer.phase = .disconnected ∧ state.transfer.Quiescent ∧
      next.transfer.bufferOwner = .released := by
  simp [State.step] at accepted
  exact AsyncRequest.State.releasesOnlyWhenDrained (State.transferStepProjects accepted.2)

theorem State.scheduleTransferSafe {events : List Event} {effects : List Effect}
    (safe : state.transfer.Safe) (accepted : state.schedule events = some (effects, next)) :
    next.transfer.Safe := by
  induction events generalizing state effects with
  | nil =>
    simp [State.schedule] at accepted
    exact accepted.2 ▸ safe
  | cons event rest ih =>
    cases firstStep : state.step event.context event with
    | none => simp [State.schedule, firstStep] at accepted
    | some step =>
      rcases step with ⟨effect, middle⟩
      cases remainder : middle.schedule rest with
      | none => simp [State.schedule, firstStep, remainder] at accepted
      | some result =>
        rcases result with ⟨effects', final⟩
        simp [State.schedule, firstStep, remainder] at accepted
        obtain ⟨_, rfl⟩ := accepted
        exact ih (State.stepTransferSafe safe firstStep) remainder

end Driver.Usb.StreamLifecycle
