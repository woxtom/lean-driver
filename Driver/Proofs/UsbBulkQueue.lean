import Driver.Subsystems.Usb.BulkQueue

namespace Driver.Usb.BulkQueue

open AsyncRequest (Context)

theorem takeTicketPerm {entries : List (Nat × α)} {ticket : Nat} {entry : α}
    {rest : List (Nat × α)} (found : takeTicket ticket entries = some (entry, rest)) :
    entries.Perm ((ticket, entry) :: rest) := by
  induction entries generalizing rest with
  | nil => simp [takeTicket] at found
  | cons head tail ih =>
    rcases head with ⟨key, value⟩
    by_cases same : key = ticket
    · subst key
      simp [takeTicket] at found
      obtain ⟨rfl, rfl⟩ := found
      exact List.Perm.refl _
    · rcases result : takeTicket ticket tail with _ | ⟨remainingEntry, remaining⟩
      · simp [takeTicket, same, result] at found
      · simp [takeTicket, same, result] at found
        obtain ⟨rfl, rfl⟩ := found
        exact (List.Perm.cons _ (ih result)).trans (List.Perm.swap _ _ _)

theorem takeTicketNone {entries : List (Nat × α)} {ticket : Nat} :
    takeTicket ticket entries = none ↔ ticket ∉ entries.map Prod.fst := by
  induction entries with
  | nil => simp [takeTicket]
  | cons head tail ih =>
    rcases head with ⟨key, value⟩
    by_cases same : key = ticket
    · subst key
      simp [takeTicket]
    · have opposite : ticket ≠ key := Ne.symm same
      simp only [takeTicket, if_neg same, List.map_cons, Prod.fst, List.mem_cons, opposite,
        false_or, ← ih]
      rcases takeTicket ticket tail with _ | ⟨entry, rest⟩ <;> simp

variable {transfer updated : Transfer} {phase : Phase} {transferEvent : TransferEvent}

theorem Transfer.stepPreservesOperation (accepted : transfer.step phase transferEvent = some updated) :
    updated.operation = transfer.operation := by
  cases transferEvent <;> simp only [Transfer.step] at accepted <;>
    split at accepted <;> first | contradiction | cases accepted; rfl

theorem Transfer.beginCompletionRequiresSubmission {source : CompletionSource}
    (accepted : transfer.step phase (.beginCompletion source) = some updated) :
    transfer.stage = .submitted ∧ transfer.bufferOwner = .transport ∧
      source.allowed phase transfer ∧ updated.stage = .callback := by
  simp only [Transfer.step] at accepted
  split at accepted
  · rename_i ready
    cases accepted
    exact ⟨ready.1, by simp [Transfer.bufferOwner, ready.1], ready.2, rfl⟩
  · contradiction

theorem Transfer.completedWaitRequiresPublication
    (accepted : transfer.step phase (.endWait .completed) = some updated) :
    transfer.completionPublished = true ∧ updated.stage = transfer.stage := by
  simp only [Transfer.step, true_implies] at accepted
  split at accepted
  · rename_i ready
    cases accepted
    exact ⟨ready.2, rfl⟩
  · contradiction

theorem Transfer.finishKillRequiresCallbackExit
    (accepted : transfer.step phase .finishKill = some updated) :
    transfer.stage = .retired ∧ transfer.waitResult.isSome = true ∧
      updated.stage = .quiesced ∧ updated.bufferOwner = .process := by
  simp only [Transfer.step] at accepted
  split at accepted
  · rename_i ready
    cases accepted
    exact ⟨ready.1, ready.2, rfl, rfl⟩
  · contradiction

theorem Transfer.wakePrecedesCallbackExit
    (accepted : transfer.step phase .wakeWaiter = some updated) :
    transfer.stage = .callback ∧ updated.stage = .returning ∧
      updated.completionPublished = true ∧ updated.bufferOwner = .callback := by
  simp only [Transfer.step] at accepted
  split at accepted
  · rename_i running
    cases accepted
    exact ⟨running, rfl, rfl, rfl⟩
  · contradiction

/-- In particular, a ticket cannot re-enter the submitted stage after its
first callback. Wait outcomes may be recorded without changing the stage. -/
def Stage.rank : Stage → Nat
  | .submitted => 0
  | .callback => 1
  | .returning => 2
  | .retired => 3
  | .quiesced => 4

theorem Transfer.stepStageMonotone (accepted : transfer.step phase transferEvent = some updated) :
    transfer.stage.rank ≤ updated.stage.rank := by
  cases transferEvent <;> simp only [Transfer.step] at accepted <;>
    split at accepted <;> first | contradiction | cases accepted; simp_all [Stage.rank]

def Transfer.Safe (transfer : Transfer) : Prop :=
  (transfer.stage = .quiesced → transfer.waitResult.isSome = true) ∧
  (transfer.waitResult = some .completed → transfer.completionPublished = true)

theorem Transfer.initialSafe (operation : Operation) : (⟨operation, .submitted, none⟩ : Transfer).Safe := by
  simp [Transfer.Safe]

theorem Transfer.stepSafe (safe : transfer.Safe)
    (accepted : transfer.step phase transferEvent = some updated) : updated.Safe := by
  cases transferEvent <;> simp only [Transfer.step] at accepted <;> split at accepted
  all_goals try contradiction
  case beginCompletion.isTrue =>
    rename_i ready
    cases accepted
    simpa [Transfer.Safe, Transfer.completionPublished, ready.1] using safe
  case wakeWaiter.isTrue =>
    cases accepted
    simp [Transfer.Safe, Transfer.completionPublished]
  case returnCallback.isTrue =>
    cases accepted
    simp [Transfer.Safe, Transfer.completionPublished]
  case endWait.isTrue result ready =>
    cases accepted
    exact ⟨by simp, by simpa using ready.2⟩
  case finishKill.isTrue =>
    rename_i ready
    cases accepted
    simp [Transfer.Safe, Transfer.completionPublished, ready.2]

variable {state next : State} {context : Context} {event : Event} {effect : Effect}

private theorem State.stepRuns (accepted : state.step context event = some (effect, next)) :
    event.context = context ∧ state.phase ≠ .released ∧ state.run event = some (effect, next) := by
  unfold State.step at accepted
  split at accepted
  · rename_i ready
    exact ⟨ready.1, ready.2, accepted⟩
  · contradiction

theorem State.stepUsesContext (accepted : state.step context event = some (effect, next)) :
    event.context = context :=
  (State.stepRuns accepted).1

private theorem State.submitExtracts {ticket : Nat} {submitted : Bool}
    (accepted : state.submit ticket submitted = some (effect, next)) :
    ∃ operation pending, takeTicket ticket state.pending = some (operation, pending) ∧
      (if state.phase ≠ .live then
        some (.noDevice, { state with pending })
      else if state.depth ≤ state.active.length then
        some (.queueFull, { state with pending })
      else if submitted then
        some (.submitted ticket true,
          { state with pending, active := (ticket, { operation }) :: state.active })
      else some (.submitted ticket false, { state with pending })) = some (effect, next) := by
  rcases found : takeTicket ticket state.pending with _ | ⟨operation, pending⟩
  · simp [State.submit, found] at accepted
  · exact ⟨operation, pending, rfl, by simpa only [State.submit, found, Option.bind_some] using accepted⟩

theorem State.transferStepProjects {ticket : Nat} {action : TransferEvent}
    (accepted : state.transferStep ticket action = some (effect, next)) :
    ∃ before after remaining, takeTicket ticket state.active = some (before, remaining) ∧
      before.step state.phase action = some after ∧
      next = { state with active := (ticket, after) :: remaining } ∧
      effect = (if action = .wakeWaiter then .notified ticket else .none) := by
  rcases found : takeTicket ticket state.active with _ | ⟨before, remaining⟩
  · simp [State.transferStep, found] at accepted
  · cases updated : before.step state.phase action with
    | none => simp [State.transferStep, found, updated] at accepted
    | some after =>
      simp [State.transferStep, found, updated] at accepted
      exact ⟨before, after, remaining, rfl, updated, accepted.2.symm, accepted.1.symm⟩

theorem State.transferStepKeepsOtherRequests {ticket otherTicket : Nat} {action : TransferEvent}
    {other : Transfer} (different : otherTicket ≠ ticket)
    (accepted : state.step context (.transfer ticket action) = some (effect, next)) :
    (otherTicket, other) ∈ next.active ↔ (otherTicket, other) ∈ state.active := by
  obtain ⟨_, _, _, found, _, rfl, _⟩ := State.transferStepProjects (State.stepRuns accepted).2.2
  have prior := (takeTicketPerm found).mem_iff (a := (otherTicket, other))
  simpa [different] using prior.symm

private theorem State.reclaimExtracts {ticket : Nat}
    (accepted : state.reclaim ticket = some (effect, next)) :
    ∃ transfer remaining, takeTicket ticket state.active = some (transfer, remaining) ∧
      transfer.stage = .quiesced ∧ next = { state with active := remaining } ∧
      effect = .returnedSlot ticket := by
  rcases found : takeTicket ticket state.active with _ | ⟨transfer, remaining⟩
  · simp [State.reclaim, found] at accepted
  · by_cases quiet : transfer.stage = .quiesced
    · simp [State.reclaim, found, quiet] at accepted
      exact ⟨transfer, remaining, rfl, quiet, accepted.2.symm, accepted.1.symm⟩
    · simp [State.reclaim, found, quiet] at accepted

theorem State.reclaimRequiresQuiescence {ticket : Nat}
    (accepted : state.step context (.reclaim ticket) = some (effect, next)) :
    ∃ transfer, (ticket, transfer) ∈ state.active ∧
      transfer.stage = .quiesced ∧ transfer.bufferOwner = .process ∧
      next.active.length + 1 = state.active.length := by
  obtain ⟨transfer, remaining, found, quiet, rfl, _⟩ :=
    State.reclaimExtracts (State.stepRuns accepted).2.2
  have perm := takeTicketPerm found
  exact ⟨transfer, perm.mem_iff.mpr (by simp), quiet,
    by simp [Transfer.bufferOwner, quiet], perm.length_eq.symm⟩

theorem State.stepPreservesCapacity (bounded : state.active.length ≤ state.depth)
    (accepted : state.step context event = some (effect, next)) :
    next.depth = state.depth ∧ next.active.length ≤ next.depth := by
  have run := (State.stepRuns accepted).2.2
  cases event <;> simp only [State.run] at run
  case submit ticket submitted =>
    obtain ⟨_, _, _, result⟩ := State.submitExtracts run
    split at result
    · cases result; exact ⟨rfl, bounded⟩
    · split at result
      · cases result; exact ⟨rfl, bounded⟩
      · rename_i room
        split at result
        · cases result
          exact ⟨rfl, Nat.succ_le_of_lt (Nat.lt_of_not_ge room)⟩
        · cases result; exact ⟨rfl, bounded⟩
  case transfer ticket action =>
    obtain ⟨_, _, _, found, _, rfl, _⟩ := State.transferStepProjects run
    exact ⟨rfl, (takeTicketPerm found).length_eq ▸ bounded⟩
  case reclaim ticket =>
    obtain ⟨_, _, found, _, rfl, _⟩ := State.reclaimExtracts run
    have length := (takeTicketPerm found).length_eq
    simp only [List.length_cons] at length
    rw [length] at bounded
    exact ⟨rfl, Nat.le_trans (Nat.le_succ _) bounded⟩
  all_goals
    split at run <;> try split at run
    all_goals first | contradiction | cases run; exact ⟨rfl, bounded⟩

/-- Each transition keeps, removes, or allocates a ticket. A moved request
keeps its identity through admission and every callback action. -/
private theorem State.stepTicketAccounting (accepted : state.step context event = some (effect, next)) :
    (next.nextTicket = state.nextTicket ∧
      (state.tickets.Perm next.tickets ∨ ∃ ticket, state.tickets.Perm (ticket :: next.tickets))) ∨
    (next.nextTicket = state.nextTicket + 1 ∧
      next.tickets = state.nextTicket :: state.tickets) := by
  have run := (State.stepRuns accepted).2.2
  cases event <;> simp only [State.run] at run
  case prepare file direction =>
    split at run
    · split at run
      · cases run
        exact Or.inr ⟨rfl, rfl⟩
      · cases run
        exact Or.inl ⟨rfl, Or.inl (.refl _)⟩
    · contradiction
  case submit ticket submitted =>
    obtain ⟨_, pending, found, result⟩ := State.submitExtracts run
    have prior : state.tickets.Perm (ticket :: (pending.map Prod.fst ++ state.active.map Prod.fst)) :=
      ((takeTicketPerm found).map Prod.fst).append_right _
    split at result
    · cases result
      exact Or.inl ⟨rfl, Or.inr ⟨ticket, prior⟩⟩
    · split at result
      · cases result
        exact Or.inl ⟨rfl, Or.inr ⟨ticket, prior⟩⟩
      · split at result
        · cases result
          exact Or.inl ⟨rfl, Or.inl (prior.trans List.perm_middle.symm)⟩
        · cases result
          exact Or.inl ⟨rfl, Or.inr ⟨ticket, prior⟩⟩
  case transfer ticket action =>
    obtain ⟨_, _, _, found, _, rfl, _⟩ := State.transferStepProjects run
    exact Or.inl ⟨rfl, Or.inl (((takeTicketPerm found).map Prod.fst).append_left _)⟩
  case reclaim ticket =>
    obtain ⟨_, _, found, _, rfl, _⟩ := State.reclaimExtracts run
    exact Or.inl ⟨rfl, Or.inr ⟨ticket,
      (((takeTicketPerm found).map Prod.fst).append_left _).trans List.perm_middle⟩⟩
  all_goals
    split at run <;> first | contradiction | cases run; exact Or.inl ⟨rfl, Or.inl (.refl _)⟩

def State.TicketsUnique (state : State) : Prop :=
  state.tickets.Nodup ∧ ∀ ticket ∈ state.tickets, ticket < state.nextTicket

def State.TicketRetired (state : State) (ticket : Nat) : Prop :=
  ticket < state.nextTicket ∧ ticket ∉ state.tickets

theorem State.stepPreservesTicketIdentity (unique : state.TicketsUnique)
    (accepted : state.step context event = some (effect, next)) : next.TicketsUnique := by
  obtain ⟨counter, retained | ⟨removed, removedPerm⟩⟩ | ⟨counter, allocated⟩ :=
    State.stepTicketAccounting accepted
  · exact ⟨retained.nodup unique.1, fun ticket member =>
      counter ▸ unique.2 ticket (retained.mem_iff.mpr member)⟩
  · exact ⟨(List.nodup_cons.mp (removedPerm.nodup unique.1)).2, fun ticket member =>
      counter ▸ unique.2 ticket (removedPerm.mem_iff.mpr (List.mem_cons_of_mem _ member))⟩
  · rw [State.TicketsUnique, allocated, counter, List.nodup_cons]
    refine ⟨⟨fun member => Nat.lt_irrefl _ (unique.2 _ member), unique.1⟩, ?_⟩
    intro ticket member
    rcases List.mem_cons.mp member with rfl | prior
    · exact Nat.lt_succ_self _
    · exact Nat.lt.step (unique.2 _ prior)

theorem State.stepKeepsRetiredTicket {ticket : Nat} (retired : state.TicketRetired ticket)
    (accepted : state.step context event = some (effect, next)) : next.TicketRetired ticket := by
  obtain ⟨counter, retained | ⟨_, removed⟩⟩ | ⟨counter, allocated⟩ :=
    State.stepTicketAccounting accepted
  · exact ⟨counter ▸ retired.1, fun member => retired.2 (retained.mem_iff.mpr member)⟩
  · exact ⟨counter ▸ retired.1, fun member =>
      retired.2 (removed.mem_iff.mpr (List.mem_cons_of_mem _ member))⟩
  · refine ⟨counter ▸ Nat.lt.step retired.1, ?_⟩
    rw [allocated]
    intro member
    rcases List.mem_cons.mp member with same | prior
    · exact Nat.ne_of_lt retired.1 same
    · exact retired.2 prior

theorem State.retiredTicketRejectsTransfer {ticket : Nat} {action : TransferEvent}
    (retired : state.TicketRetired ticket) : state.step context (.transfer ticket action) = none := by
  have absent : ticket ∉ state.active.map Prod.fst :=
    fun member => retired.2 (List.mem_append_right _ member)
  simp [State.step, State.run, State.transferStep, takeTicketNone.mpr absent]

theorem State.failedSubmitRetiresTicket {ticket : Nat} {observedTicket : Nat} {submitted : Bool}
    (unique : state.TicketsUnique)
    (accepted : state.step context (.submit ticket submitted) = some (.submitted observedTicket false, next)) :
    observedTicket = ticket ∧ next.TicketRetired ticket ∧ next.active = state.active := by
  obtain ⟨_, pending, found, result⟩ := State.submitExtracts (State.stepRuns accepted).2.2
  have prior : state.tickets.Perm (ticket :: (pending.map Prod.fst ++ state.active.map Prod.fst)) :=
    ((takeTicketPerm found).map Prod.fst).append_right _
  split at result
  · simp at result
  · split at result
    · simp at result
    · split at result
      · simp at result
      · simp only [Option.some.injEq, Prod.mk.injEq, Effect.submitted.injEq, and_true] at result
        obtain ⟨rfl, rfl⟩ := result
        exact ⟨rfl, ⟨unique.2 _ (prior.mem_iff.mpr (List.mem_cons_self ..)),
          (List.nodup_cons.mp (prior.nodup unique.1)).1⟩, rfl⟩

def State.HoldsFileRefs (state : State) : Prop :=
  ∀ file ∈ state.filesInUse, file ∈ state.files

theorem State.stepPreservesFileRefs (refs : state.HoldsFileRefs)
    (accepted : state.step context event = some (effect, next)) : next.HoldsFileRefs := by
  have run := (State.stepRuns accepted).2.2
  cases event <;> simp only [State.run] at run
  case openFile =>
    split at run
    · cases run
      exact fun file used => List.mem_cons_of_mem _ (refs file used)
    · cases run; exact refs
  case closeFile file =>
    split at run
    · rename_i ready
      cases run
      intro client used
      have different : client ≠ file := fun same => ready.2 (same ▸ used)
      exact (List.mem_erase_of_ne different).mpr (refs client used)
    · contradiction
  case prepare file direction =>
    split at run
    · rename_i opened
      split at run
      · cases run
        intro client used
        rcases List.mem_cons.mp used with same | prior
        · exact same.symm ▸ opened
        · exact refs client prior
      · cases run; exact refs
    · contradiction
  case submit ticket submitted =>
    obtain ⟨operation, pending, found, result⟩ := State.submitExtracts run
    have prior : state.filesInUse.Perm
        (operation.file :: (pending.map (fun entry => entry.2.file) ++
          state.active.map (fun entry => entry.2.operation.file))) :=
      ((takeTicketPerm found).map (fun entry => entry.2.file)).append_right _
    have keepsRemaining : ∀ file ∈ pending.map (fun entry => entry.2.file) ++
        state.active.map (fun entry => entry.2.operation.file), file ∈ state.files :=
      fun file member => refs file (prior.mem_iff.mpr (List.mem_cons_of_mem _ member))
    split at result
    · cases result; exact keepsRemaining
    · split at result
      · cases result; exact keepsRemaining
      · split at result
        · cases result
          exact fun file member => refs file (prior.mem_iff.mpr (List.perm_middle.mem_iff.mp member))
        · cases result; exact keepsRemaining
  case transfer ticket action =>
    obtain ⟨before, after, _, found, updated, rfl, _⟩ := State.transferStepProjects run
    have prior := ((takeTicketPerm found).map (fun entry => entry.2.operation.file)).append_left
      (state.pending.map (fun entry => entry.2.file))
    simp only [List.map_cons, Prod.snd] at prior
    rw [← Transfer.stepPreservesOperation updated] at prior
    exact fun file used => refs file (prior.mem_iff.mpr used)
  case reclaim ticket =>
    obtain ⟨_, _, found, _, rfl, _⟩ := State.reclaimExtracts run
    have prior := ((takeTicketPerm found).map (fun entry => entry.2.operation.file)).append_left
      (state.pending.map (fun entry => entry.2.file))
    intro file used
    apply refs file
    apply prior.mem_iff.mpr
    exact List.perm_middle.mem_iff.mpr (List.mem_cons_of_mem _ used)
  all_goals
    split at run <;> first | contradiction | cases run; exact refs

theorem State.closeRequiresNoSyscalls {file : Nat}
    (accepted : state.step context (.closeFile file) = some (effect, next)) :
    file ∈ state.files ∧ file ∉ state.filesInUse := by
  have run := (State.stepRuns accepted).2.2
  simp only [State.run] at run
  split at run
  · assumption
  · contradiction

theorem State.disconnectClosesAdmission
    (accepted : state.step context .disconnect = some (effect, next)) :
    state.phase = .live ∧ next.phase = .removing ∧ next.active = state.active ∧
      effect = .gateClosed := by
  have run := (State.stepRuns accepted).2.2
  simp only [State.run] at run
  split at run
  · rename_i live
    cases run
    exact ⟨live, rfl, rfl, rfl⟩
  · contradiction

theorem State.drainRequiresReturnedSlots
    (accepted : state.step context .drain = some (effect, next)) :
    state.phase = .removing ∧ state.active = [] ∧
      next.phase = .disconnected ∧ next.files = state.files ∧ effect = .bindingReleased := by
  have run := (State.stepRuns accepted).2.2
  simp only [State.run] at run
  split at run
  · rename_i ready
    cases run
    exact ⟨ready.1, ready.2, rfl, rfl, rfl⟩
  · contradiction

theorem State.releaseRequiresNoReferences
    (accepted : state.step context .release = some (effect, next)) :
    state.phase = .disconnected ∧ state.active = [] ∧ state.files = [] ∧ state.pending = [] ∧
      next.phase = .released ∧ effect = .released := by
  have run := (State.stepRuns accepted).2.2
  simp only [State.run] at run
  split at run
  · rename_i ready
    cases run
    exact ⟨ready.1, ready.2.1, ready.2.2.1, ready.2.2.2, rfl, rfl⟩
  · contradiction

theorem State.releasedIsTerminal (released : state.phase = .released) :
    state.step context event = none := by
  simp [State.step, released]

theorem State.submitWhileClosed {ticket : Nat} {submitted : Bool}
    (closed : state.phase ≠ .live)
    (accepted : state.step context (.submit ticket submitted) = some (effect, next)) :
    effect = .noDevice ∧ next.active = state.active ∧ next.phase = state.phase := by
  obtain ⟨_, _, _, result⟩ := State.submitExtracts (State.stepRuns accepted).2.2
  simp only [if_pos closed] at result
  cases result
  exact ⟨rfl, rfl, rfl⟩

theorem State.stepWhileClosed (closed : state.phase ≠ .live)
    (accepted : state.step context event = some (effect, next)) :
    next.phase ≠ .live ∧ effect.attemptsSubmission = false := by
  have run := (State.stepRuns accepted).2.2
  cases event <;> simp only [State.run] at run
  case openFile =>
    simp only [if_neg closed] at run
    cases run
    exact ⟨closed, rfl⟩
  case prepare =>
    simp only [if_neg closed] at run
    split at run
    · cases run
      exact ⟨closed, rfl⟩
    · contradiction
  case disconnect =>
    simp [closed] at run
  case submit =>
    obtain ⟨rfl, _, same⟩ := State.submitWhileClosed closed accepted
    exact ⟨same ▸ closed, rfl⟩
  case transfer =>
    obtain ⟨_, _, _, _, _, rfl, rfl⟩ := State.transferStepProjects run
    exact ⟨closed, by split <;> rfl⟩
  case reclaim =>
    obtain ⟨_, _, _, _, rfl, rfl⟩ := State.reclaimExtracts run
    exact ⟨closed, rfl⟩
  case closeFile =>
    split at run
    · cases run
      exact ⟨closed, rfl⟩
    · contradiction
  all_goals
    split at run <;> first | contradiction | cases run; exact ⟨by simp, rfl⟩

theorem State.submitRequiresCapacity {ticket : Nat} {reported : Nat} {submitted outcome : Bool}
    (accepted : state.step context (.submit ticket submitted) = some (.submitted reported outcome, next)) :
    state.phase = .live ∧ state.active.length < state.depth ∧ reported = ticket := by
  obtain ⟨_, _, _, result⟩ := State.submitExtracts (State.stepRuns accepted).2.2
  split at result
  · simp at result
  · rename_i live
    split at result
    · simp at result
    · rename_i room
      refine ⟨by simpa using live, Nat.lt_of_not_ge room, ?_⟩
      split at result <;> simp only [Option.some.injEq, Prod.mk.injEq, Effect.submitted.injEq] at result
      all_goals exact result.1.1.symm

private theorem State.stepPreservesDrained
    (quiet : (state.phase = .disconnected ∨ state.phase = .released) → state.active = [])
    (accepted : state.step context event = some (effect, next))
    (done : next.phase = .disconnected ∨ next.phase = .released) : next.active = [] := by
  have run := (State.stepRuns accepted).2.2
  cases event <;> simp only [State.run] at run
  case submit =>
    obtain ⟨_, _, _, result⟩ := State.submitExtracts run
    split at result
    · cases result
      exact quiet done
    · rename_i live
      have prior : state.phase = .live := by simpa using live
      split at result <;> try split at result
      all_goals cases result; simp [prior] at done
  case transfer =>
    obtain ⟨_, _, _, found, _, rfl, _⟩ := State.transferStepProjects run
    have empty := quiet done
    simp [empty, takeTicket] at found
  case reclaim =>
    obtain ⟨_, _, found, _, rfl, _⟩ := State.reclaimExtracts run
    have empty := quiet done
    simp [empty, takeTicket] at found
  case disconnect =>
    obtain ⟨_, removal, _, _⟩ := State.disconnectClosesAdmission accepted
    simp [removal] at done
  case drain =>
    obtain ⟨_, empty, _, _, _⟩ := State.drainRequiresReturnedSlots accepted
    split at run
    · cases run; exact empty
    · contradiction
  case release =>
    obtain ⟨_, empty, _, _, _, _⟩ := State.releaseRequiresNoReferences accepted
    split at run
    · cases run; exact empty
    · contradiction
  all_goals
    split at run <;> try split at run
    all_goals first | contradiction | cases run; exact quiet done

def State.TransfersSafe (state : State) : Prop :=
  ∀ entry ∈ state.active, entry.2.Safe

theorem State.stepPreservesTransfers (safe : state.TransfersSafe)
    (accepted : state.step context event = some (effect, next)) : next.TransfersSafe := by
  have run := (State.stepRuns accepted).2.2
  cases event <;> simp only [State.run] at run
  case submit ticket submitted =>
    obtain ⟨operation, _, _, result⟩ := State.submitExtracts run
    split at result
    · cases result; exact safe
    · split at result
      · cases result; exact safe
      · split at result
        · cases result
          intro entry member
          rcases List.mem_cons.mp member with rfl | prior
          · exact Transfer.initialSafe operation
          · exact safe entry prior
        · cases result; exact safe
  case transfer ticket action =>
    obtain ⟨before, _, _, found, localStep, rfl, _⟩ := State.transferStepProjects run
    have prior := takeTicketPerm found
    intro entry member
    rcases List.mem_cons.mp member with rfl | other
    · exact Transfer.stepSafe (safe (ticket, before) (prior.mem_iff.mpr (List.mem_cons_self ..))) localStep
    · exact safe entry (prior.mem_iff.mpr (List.mem_cons_of_mem _ other))
  case reclaim =>
    obtain ⟨_, _, found, _, rfl, _⟩ := State.reclaimExtracts run
    exact fun entry member => safe entry ((takeTicketPerm found).mem_iff.mpr (List.mem_cons_of_mem _ member))
  all_goals
    split at run <;> try split at run
    all_goals first | contradiction | cases run; exact safe

structure State.Safe (state : State) : Prop where
  bounded : state.active.length ≤ state.depth
  unique : state.TicketsUnique
  fileRefs : state.HoldsFileRefs
  transfers : state.TransfersSafe
  drained : (state.phase = .disconnected ∨ state.phase = .released) → state.active = []
  released : state.phase = .released → state.files = [] ∧ state.pending = []

theorem State.initialSafe (depth : Nat) : (State.initial depth).Safe := by
  constructor <;> simp [State.initial, State.TicketsUnique, State.tickets,
    State.HoldsFileRefs, State.filesInUse, State.TransfersSafe]

theorem State.stepSafe (safe : state.Safe)
    (accepted : state.step context event = some (effect, next)) : next.Safe := by
  refine ⟨(State.stepPreservesCapacity safe.bounded accepted).2,
    State.stepPreservesTicketIdentity safe.unique accepted, State.stepPreservesFileRefs safe.fileRefs accepted,
    State.stepPreservesTransfers safe.transfers accepted, State.stepPreservesDrained safe.drained accepted, ?_⟩
  intro released
  have run := (State.stepRuns accepted).2.2
  have before := (State.stepRuns accepted).2.1
  cases event <;> simp only [State.run] at run
  case submit =>
    obtain ⟨_, _, _, result⟩ := State.submitExtracts run
    split at result
    · cases result; contradiction
    · split at result <;> try split at result
      all_goals cases result; contradiction
  case transfer =>
    obtain ⟨_, _, _, _, _, rfl, _⟩ := State.transferStepProjects run
    contradiction
  case reclaim =>
    obtain ⟨_, _, _, _, rfl, _⟩ := State.reclaimExtracts run
    contradiction
  case disconnect =>
    obtain ⟨_, removal, _, _⟩ := State.disconnectClosesAdmission accepted
    simp [removal] at released
  case drain =>
    obtain ⟨_, _, done, _, _⟩ := State.drainRequiresReturnedSlots accepted
    simp [done] at released
  case release =>
    obtain ⟨_, _, files, pending, _, _⟩ := State.releaseRequiresNoReferences accepted
    split at run
    · cases run; exact ⟨files, pending⟩
    · contradiction
  all_goals
    split at run <;> try split at run
    all_goals first | contradiction | cases run; contradiction

private theorem State.scheduleInvariant {events : List (Context × Event)} {effects : List Effect}
    {valid : State → Prop} {allowed : Effect → Prop}
    (preserved : ∀ {before after context event effect}, valid before →
      before.step context event = some (effect, after) → valid after ∧ allowed effect)
    (initial : valid state) (accepted : state.schedule events = some (effects, next)) :
    valid next ∧ ∀ effect ∈ effects, allowed effect := by
  induction events generalizing state effects with
  | nil =>
    simp [State.schedule] at accepted
    obtain ⟨rfl, rfl⟩ := accepted
    simp [initial]
  | cons head tail ih =>
    rcases head with ⟨context, event⟩
    rcases first : state.step context event with _ | ⟨effect, middle⟩
    · simp [State.schedule, first] at accepted
    · rcases rest : middle.schedule tail with _ | ⟨remaining, final⟩
      · simp [State.schedule, first, rest] at accepted
      · simp [State.schedule, first, rest] at accepted
        obtain ⟨rfl, rfl⟩ := accepted
        obtain ⟨middleValid, firstAllowed⟩ := preserved initial first
        obtain ⟨finalValid, restAllowed⟩ := ih middleValid rest
        refine ⟨finalValid, ?_⟩
        intro item member
        rcases List.mem_cons.mp member with rfl | later
        · exact firstAllowed
        · exact restAllowed item later

theorem State.scheduleSafe {events : List (Context × Event)} {effects : List Effect}
    (safe : state.Safe) (accepted : state.schedule events = some (effects, next)) : next.Safe :=
  (State.scheduleInvariant (allowed := fun _ => True)
    (fun valid step => ⟨State.stepSafe valid step, trivial⟩) safe accepted).1

theorem State.scheduleCapacity {events : List (Context × Event)} {effects : List Effect}
    (bounded : state.active.length ≤ state.depth)
    (accepted : state.schedule events = some (effects, next)) :
    next.depth = state.depth ∧ next.active.length ≤ state.depth :=
  (State.scheduleInvariant
    (valid := fun current => current.depth = state.depth ∧ current.active.length ≤ state.depth)
    (allowed := fun _ => True)
    (fun ⟨depth, count⟩ step => by
      obtain ⟨same, preserved⟩ := State.stepPreservesCapacity (depth.symm ▸ count) step
      exact ⟨⟨same.trans depth, (same.trans depth) ▸ preserved⟩, trivial⟩)
    ⟨rfl, bounded⟩ accepted).1

theorem State.scheduleWhileClosed {events : List (Context × Event)} {effects : List Effect}
    (closed : state.phase ≠ .live) (accepted : state.schedule events = some (effects, next)) :
    next.phase ≠ .live ∧ ∀ effect ∈ effects, effect.attemptsSubmission = false :=
  State.scheduleInvariant State.stepWhileClosed closed accepted

theorem State.scheduleKeepsRetiredTicket {ticket : Nat} {events : List (Context × Event)}
    {effects : List Effect} (retired : state.TicketRetired ticket)
    (accepted : state.schedule events = some (effects, next)) : next.TicketRetired ticket :=
  (State.scheduleInvariant (allowed := fun _ => True)
    (fun absent step => ⟨State.stepKeepsRetiredTicket absent step, trivial⟩) retired accepted).1

private theorem State.scheduleThen {first rest : List (Context × Event)}
    {effects later : List Effect} {middle : State}
    (started : state.schedule first = some (effects, middle))
    (continued : middle.schedule rest = some (later, next)) :
    state.schedule (first ++ rest) = some (effects ++ later, next) := by
  induction first generalizing state effects with
  | nil =>
    simp [State.schedule] at started
    obtain ⟨rfl, rfl⟩ := started
    exact continued
  | cons head tail ih =>
    rcases head with ⟨context, event⟩
    rcases firstStep : state.step context event with _ | ⟨effect, interim⟩
    · simp [State.schedule, firstStep] at started
    · rcases played : interim.schedule tail with _ | ⟨observed, final⟩
      · simp [State.schedule, firstStep, played] at started
      · simp [State.schedule, firstStep, played] at started
        obtain ⟨rfl, rfl⟩ := started
        simp [State.schedule, firstStep, ih played]

private def Transfer.schedule (transfer : Transfer) (phase : Phase) :
    List TransferEvent → Option Transfer
  | [] => some transfer
  | event :: rest => do
    let next ← transfer.step phase event
    next.schedule phase rest

private def Transfer.drainEvents (transfer : Transfer) : List TransferEvent :=
  let callbackEvents :=
    match transfer.stage with
    | .submitted => [.beginCompletion .disconnectKill, .wakeWaiter, .returnCallback]
    | .callback => [.wakeWaiter, .returnCallback]
    | .returning => [.returnCallback]
    | .retired | .quiesced => []
  if transfer.stage = .quiesced then []
  else callbackEvents ++
    (if transfer.waitResult.isSome then [] else [.endWait .completed]) ++ [.finishKill]

private theorem Transfer.drainEventsFinish (transfer : Transfer) :
    ∃ drained, transfer.schedule .removing transfer.drainEvents = some drained ∧
      drained.stage = .quiesced := by
  cases stage : transfer.stage <;> cases waited : transfer.waitResult <;>
    simp [Transfer.drainEvents, Transfer.schedule, Transfer.step, stage, waited,
      CompletionSource.allowed, Transfer.completionPublished]

private def ticketEvents (ticket : Nat) (events : List TransferEvent) : List (Context × Event) :=
  events.map (fun event => (event.context, .transfer ticket event))

private theorem State.projectHeadSchedule {ticket : Nat} {rest : List (Nat × Transfer)}
    {events : List TransferEvent}
    (alive : state.phase ≠ .released) (head : state.active = (ticket, transfer) :: rest)
    (accepted : transfer.schedule state.phase events = some updated) :
    ∃ effects, state.schedule (ticketEvents ticket events) =
      some (effects, { state with active := (ticket, updated) :: rest }) := by
  induction events generalizing state transfer with
  | nil =>
    simp only [Transfer.schedule, Option.some.injEq] at accepted
    subst updated
    refine ⟨[], ?_⟩
    simp [ticketEvents, State.schedule, ← head]
  | cons event remaining ih =>
    cases first : transfer.step state.phase event with
    | none => simp [Transfer.schedule, first] at accepted
    | some after =>
      simp only [Transfer.schedule, first, Option.bind_some] at accepted
      let middle := { state with active := (ticket, after) :: rest }
      obtain ⟨effects, played⟩ := ih (state := middle) alive rfl accepted
      let effect := if event = .wakeWaiter then Effect.notified ticket else .none
      refine ⟨effect :: effects, ?_⟩
      have transition : state.step event.context (.transfer ticket event) =
          some (effect, middle) := by
        simp [State.step, State.run, State.transferStep, Event.context, alive, head,
          takeTicket, first, effect, middle]
      simp only [ticketEvents] at played
      simp only [ticketEvents, List.map_cons, State.schedule, transition]
      change (do
        let (later, final) ← middle.schedule (remaining.map (fun (event : TransferEvent) => (event.context, .transfer ticket event)))
        pure (effect :: later, final)) = _
      rw [played]
      rfl

private theorem State.removalCanReturnEverySlot (removing : state.phase = .removing) :
    ∃ events effects, state.schedule events = some (effects, { state with active := [] }) := by
  generalize length : state.active.length = count
  induction count generalizing state with
  | zero =>
    have empty := List.length_eq_zero_iff.mp length
    exact ⟨[], [], by simp [State.schedule, ← empty]⟩
  | succ count ih =>
    cases head : state.active with
    | nil => simp [head] at length
    | cons entry rest =>
      rcases entry with ⟨ticket, transfer⟩
      obtain ⟨updated, transport, quiet⟩ := Transfer.drainEventsFinish transfer
      rw [← removing] at transport
      obtain ⟨effects, played⟩ := State.projectHeadSchedule (by simp [removing]) head transport
      let middle := { state with active := (ticket, updated) :: rest }
      let returned := { state with active := rest }
      have freed : middle.schedule [(.sleepable, .reclaim ticket)] =
          some ([.returnedSlot ticket], returned) := by
        simp [State.schedule, State.step, Event.context, State.run, State.reclaim, takeTicket,
          removing, quiet, middle, returned]
      have countRest : returned.active.length = count := by simpa [head, returned] using length
      obtain ⟨remaining, more, completed⟩ := ih (state := returned) removing countRest
      exact ⟨_, _, State.scheduleThen played (State.scheduleThen freed completed)⟩

/-- Once admission closes, a finite schedule can return every active slot and
drop the binding reference. This witness supplies the transport callbacks
and schedules the syscalls so they can finish their waits and reclaim slots. -/
theorem State.removalCanDrain (removing : state.phase = .removing) :
    ∃ events effects, state.schedule events =
      some (effects ++ [.bindingReleased], { state with phase := .disconnected, active := [] }) := by
  obtain ⟨events, effects, returned⟩ := State.removalCanReturnEverySlot removing
  have drained : ({ state with active := [] } : State).schedule [(.sleepable, .drain)] =
      some ([.bindingReleased], { state with phase := .disconnected, active := [] }) := by
    simp [State.schedule, State.step, State.run, Event.context, removing]
  exact ⟨_, _, State.scheduleThen returned drained⟩

theorem State.reclaimRetiresTicket {ticket : Nat} (unique : state.TicketsUnique)
    (accepted : state.step context (.reclaim ticket) = some (effect, next)) :
    next.TicketRetired ticket := by
  obtain ⟨_, remaining, found, _, rfl, _⟩ := State.reclaimExtracts (State.stepRuns accepted).2.2
  have perm : state.tickets.Perm
      (ticket :: ({ state with active := remaining } : State).tickets) :=
    (((takeTicketPerm found).map Prod.fst).append_left _).trans List.perm_middle
  exact ⟨unique.2 _ (perm.mem_iff.mpr (List.mem_cons_self ..)),
    (List.nodup_cons.mp (perm.nodup unique.1)).1⟩

private def replay (depth : Nat) (events : List Event) : Option (List Effect × State) :=
  (State.initial depth).schedule (events.map (fun event => (event.context, event)))

private def overlappingWaits : List Event :=
  [.openFile, .openFile, .prepare 0 .input, .prepare 1 .output,
    .submit 0 true, .submit 1 true, .transfer 1 (.beginCompletion .transport),
    .transfer 1 .wakeWaiter, .transfer 1 (.endWait .completed),
    .transfer 0 (.endWait .timedOut), .disconnect,
    .transfer 0 (.beginCompletion .disconnectKill), .transfer 0 .wakeWaiter]

-- Both callback tails are still running and both slots are still held.
#guard (replay 2 (overlappingWaits ++ [.transfer 1 .finishKill])).isNone
#guard (replay 2 (overlappingWaits ++ [.drain])).isNone

private def returnBothSlots : List Event :=
  [.transfer 1 .returnCallback, .transfer 1 .finishKill, .reclaim 1,
    .transfer 0 .returnCallback, .transfer 0 .finishKill, .reclaim 0]

-- The timed-out and notified syscalls can both finish during disconnect.
#guard (replay 2 (overlappingWaits ++ returnBothSlots ++ [.drain])).map
    (fun result => (result.2.phase, result.2.active.length, result.2.files)) ==
  some (.disconnected, 0, [1, 0])

#guard (replay 2 (overlappingWaits ++ returnBothSlots ++ [.drain, .release])).isNone

-- A retained descriptor cannot submit after the binding reference drops.
#guard (replay 2 (overlappingWaits ++ returnBothSlots ++
    [.drain, .prepare 1 .input, .closeFile 0, .closeFile 1, .release])).map
    (fun result => (result.1.drop (overlappingWaits.length + returnBothSlots.length), result.2.phase)) ==
  some ([.bindingReleased, .noDevice, .none, .none, .released], .released)

private def rollbackAndFill : List Event :=
  [.openFile, .prepare 0 .input, .submit 0 false,
    .prepare 0 .output, .submit 1 true, .prepare 0 .input, .submit 2 true]

#guard (replay 1 rollbackAndFill).map (fun result => (result.1, result.2.active.map Prod.fst)) ==
  some ([.opened 0, .prepared 0, .submitted 0 false, .prepared 1, .submitted 1 true,
    .prepared 2, .queueFull], [1])

#guard (replay 1 (rollbackAndFill ++ [.transfer 0 (.beginCompletion .transport)])).isNone

-- A prepared syscall retains its descriptor after the binding reference drops.
#guard (replay 1 [.openFile, .prepare 0 .output, .disconnect, .drain, .closeFile 0]).isNone
#guard (replay 1 [.openFile, .prepare 0 .output, .disconnect, .drain,
    .submit 0 true, .closeFile 0, .release]).map Prod.fst ==
  some [.opened 0, .prepared 0, .gateClosed, .bindingReleased, .noDevice, .none, .released]

end Driver.Usb.BulkQueue
