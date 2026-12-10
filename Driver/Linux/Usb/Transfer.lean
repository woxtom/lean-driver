import Std

namespace Driver.Linux.Usb

/-- An URB can be resubmitted from its completion callback. Each submission of
    the same URB gets a fresh incarnation. -/
structure UrbSubmission where
  urb : Nat
  incarnation : Nat
  deriving DecidableEq, Repr

abbrev UrbError := { code : Int // code < 0 }

inductive HcdPhase where
  | offline | running | draining | stopped | removed
  deriving DecidableEq, Repr

inductive UrbOwnership where
  /-- Usbcore is preparing the enqueue and may hold per-URB DMA mappings. -/
  | preparing
  /-- A successful enqueue transferred ownership to the HCD. Unlinking from
      the endpoint and retiring hardware references are separate effects. -/
  | owned (linked hardwareMayAccess : Bool) (cancelStatus : Option UrbError)
  /-- The HCD issued giveback. Usbcore may still need to unmap and deliver it. -/
  | completionPending (status : Int)
  | rejected (error : UrbError)
  /-- Usbcore has finished unmapping and delivering the client completion. -/
  | returned (status : Int)
  deriving Repr

structure UrbCompletion where
  status : Int
  actualLength : Nat
  transferLength : Nat
  shortNotOk : Bool
  deriving Repr

/-- The accepted unlink status takes precedence. Usbcore also checks for a
    short successful transfer when `URB_SHORT_NOT_OK` is set. -/
def UrbCompletion.clientStatus (report : UrbCompletion) (cancelStatus : Option UrbError) : Int :=
  match cancelStatus with
  | some error => error.val
  | none =>
    if report.shortNotOk && decide (report.actualLength < report.transferLength) && report.status == 0 then
      -121  -- EREMOTEIO
    else
      report.status

structure HcdLifecycleState where
  phase : HcdPhase
  requests : UrbSubmission → Option UrbOwnership

def HcdLifecycleState.initial : HcdLifecycleState := ⟨.offline, fun _ => none⟩

def HcdLifecycleState.setRequest (s : HcdLifecycleState) (submission : UrbSubmission)
    (ownership : UrbOwnership) : HcdLifecycleState :=
  { s with requests := fun i => if i = submission then some ownership else s.requests i }

def UrbOwnership.returnedToClient : UrbOwnership → Prop
  | .rejected _ | .returned _ => True
  | _ => False

/-- Pending usbcore completions count as outstanding during teardown. -/
def HcdLifecycleState.drained (s : HcdLifecycleState) : Prop :=
  ∀ submission ownership, s.requests submission = some ownership → ownership.returnedToClient

def HcdPhase.canFinish (phase : HcdPhase) : Prop := phase = .running ∨ phase = .draining

/-- `usb_hcd_check_unlink_urb` accepts only the first cancellation of a linked
    URB. These are the helper's results. `usb_hcd_unlink_urb` translates an
    accepted HCD dequeue to `-EINPROGRESS` for its caller. -/
def HcdLifecycleState.checkUnlink (s : HcdLifecycleState) (submission : UrbSubmission)
    (reason : UrbError) : Int × HcdLifecycleState :=
  match s.requests submission with
  | some (.owned true busy none) => (0, s.setRequest submission (.owned true busy (some reason)))
  | some (.owned true _ (some _)) => (-16, s)  -- EBUSY
  | _ => (-43, s)  -- EIDRM

inductive HcdLifecycleEvent where
  | start
  | beginDrain
  | prepareEnqueue (submission : UrbSubmission)
  | commitEnqueue (submission : UrbSubmission)
  | rejectEnqueue (submission : UrbSubmission) (error : UrbError)
  | dequeue (submission : UrbSubmission) (reason : UrbError) (result : Int)
  | retireHardware (submission : UrbSubmission)
  | unlinkEndpoint (submission : UrbSubmission)
  | giveback (submission : UrbSubmission) (report : UrbCompletion)
  | deliverCompletion (submission : UrbSubmission) (status : Int)
  | finishStop
  | releaseController
  deriving Repr

/-- Sequential ownership contract for non-root-hub URBs. A refinement must
    justify `retireHardware` by observing that the schedule can no longer
    access the URB's descriptors or buffers. `finishStop` represents a returned
    stop with controller-wide I/O and DMA quiescent, including shared schedule
    memory. A real implementation must also obey the Linux lock/context rules
    when linking, checking unlink, unlinking and giving back an URB.

    Enqueue preparation includes the core's DMA map (including map failure).
    A failed enqueue has already undone any partial endpoint link and has no
    hardware references by the time the core rolls back its mappings. The
    commit event linearizes successful ownership transfer, so a synchronous
    giveback can follow it before the enqueue callback returns. Drain permits
    completion and failed submission attempts. Commits require the running
    phase. -/
inductive HcdLifecycleStep : HcdLifecycleState → HcdLifecycleEvent → HcdLifecycleState → Prop where
  | start (offline : s.phase = .offline) :
      HcdLifecycleStep s .start { s with phase := .running }
  | beginDrain (running : s.phase = .running) :
      HcdLifecycleStep s .beginDrain { s with phase := .draining }
  | prepareEnqueue (live : s.phase.canFinish) (fresh : s.requests submission = none) :
      HcdLifecycleStep s (.prepareEnqueue submission) (s.setRequest submission .preparing)
  | commitEnqueue (running : s.phase = .running) (prepared : s.requests submission = some .preparing) :
      HcdLifecycleStep s (.commitEnqueue submission) (s.setRequest submission (.owned true true none))
  | rejectEnqueue (prepared : s.requests submission = some .preparing) :
      HcdLifecycleStep s (.rejectEnqueue submission error) (s.setRequest submission (.rejected error))
  | dequeue (live : s.phase.canFinish) :
      HcdLifecycleStep s (.dequeue submission reason (s.checkUnlink submission reason).1) (s.checkUnlink submission reason).2
  | retireHardware (owned : s.requests submission = some (.owned linked true cancel)) :
      HcdLifecycleStep s (.retireHardware submission) (s.setRequest submission (.owned linked false cancel))
  | unlinkEndpoint (owned : s.requests submission = some (.owned true busy cancel)) :
      HcdLifecycleStep s (.unlinkEndpoint submission) (s.setRequest submission (.owned false busy cancel))
  | giveback (quiesced : s.requests submission = some (.owned false false cancel)) (status : report.status ≤ 0) :
      HcdLifecycleStep s (.giveback submission report) (s.setRequest submission (.completionPending (report.clientStatus cancel)))
  | deliverCompletion (pending : s.requests submission = some (.completionPending status)) :
      HcdLifecycleStep s (.deliverCompletion submission status) (s.setRequest submission (.returned status))
  | finishStop (draining : s.phase = .draining) (drained : s.drained) :
      HcdLifecycleStep s .finishStop { s with phase := .stopped }
  | releaseController (stopped : s.phase = .stopped) (drained : s.drained) :
      HcdLifecycleStep s .releaseController { s with phase := .removed }

inductive HcdLifecycleTrace : HcdLifecycleState → List HcdLifecycleEvent → HcdLifecycleState → Prop where
  | nil : HcdLifecycleTrace s [] s
  | cons : HcdLifecycleStep s event next → HcdLifecycleTrace next tail last →
      HcdLifecycleTrace s (event :: tail) last

/-- Ownership can leave the HCD only after endpoint unlink and DMA retirement. -/
theorem HcdLifecycleStep.givebackRequiresRetirement (step : HcdLifecycleStep s (.giveback submission report) next) :
    ∃ cancel, s.requests submission = some (.owned false false cancel) := by
  cases step with
  | giveback quiesced => exact ⟨_, quiesced⟩

theorem HcdLifecycleStep.completionReleaseRequiresGiveback
    (step : HcdLifecycleStep s (.deliverCompletion submission status) next) :
    s.requests submission = some (.completionPending status) := by
  cases step with
  | deliverCompletion pending => exact pending

theorem HcdLifecycleStep.rejectionRollsBackBeforeCommit
    (step : HcdLifecycleStep s (.rejectEnqueue submission error) next) :
    s.requests submission = some .preparing ∧ next.requests submission = some (.rejected error) := by
  cases step with
  | rejectEnqueue prepared => exact ⟨prepared, by simp [HcdLifecycleState.setRequest]⟩

theorem HcdLifecycleStep.commitRequiresRunning
    (step : HcdLifecycleStep s (.commitEnqueue submission) next) : s.phase = .running := by
  cases step with
  | commitEnqueue running => exact running

theorem HcdLifecycleStep.cancelStatusWins (step : HcdLifecycleStep s (.giveback submission report) next)
    (cancelled : s.requests submission = some (.owned false false (some reason))) :
    next.requests submission = some (.completionPending reason.val) := by
  cases step with
  | giveback quiesced =>
    rw [quiesced] at cancelled
    cases cancelled
    simp [HcdLifecycleState.setRequest, UrbCompletion.clientStatus]

/-- Controller memory release follows a quiescent stop and a drained set of URBs. -/
theorem HcdLifecycleStep.releaseRequiresDrain (step : HcdLifecycleStep s .releaseController next) :
    s.phase = .stopped ∧ s.drained := by
  cases step with
  | releaseController stopped drained => exact ⟨stopped, drained⟩

theorem HcdLifecycleStep.releaseExcludesHardwareAccess (step : HcdLifecycleStep s .releaseController next)
    (submission : UrbSubmission) (linked : Bool) (cancel : Option UrbError) :
    s.requests submission ≠ some (.owned linked true cancel) := by
  intro access
  exact step.releaseRequiresDrain.2 submission _ access

private theorem checkUnlinkPhase (s : HcdLifecycleState) (submission : UrbSubmission) (reason : UrbError) :
    (s.checkUnlink submission reason).2.phase = s.phase := by
  unfold HcdLifecycleState.checkUnlink
  split <;> rfl

private theorem HcdLifecycleStep.newStoppedNeedsStop (step : HcdLifecycleStep s event next)
    (before : s.phase ≠ .stopped) (after : next.phase = .stopped) : event = .finishStop := by
  cases step <;> simp_all [HcdLifecycleState.setRequest, checkUnlinkPhase]

private theorem HcdLifecycleTrace.stoppedHasStop (trace : HcdLifecycleTrace s events next)
    (before : s.phase ≠ .stopped) (after : next.phase = .stopped) : .finishStop ∈ events := by
  induction trace with
  | nil => exact False.elim (before after)
  | @cons _ event middle _ _ step _ ih =>
    by_cases middleStopped : middle.phase = .stopped
    · exact List.mem_cons.mpr (Or.inl (step.newStoppedNeedsStop before middleStopped).symm)
    · exact List.mem_cons.mpr (Or.inr (ih middleStopped after))

/-- A trace from an offline controller must pass through a quiescent stop
    before releasing controller memory. -/
theorem HcdLifecycleTrace.stopPrecedesRelease (trace : HcdLifecycleTrace HcdLifecycleState.initial events s)
    (release : HcdLifecycleStep s .releaseController next) : .finishStop ∈ events :=
  trace.stoppedHasStop (by decide) release.releaseRequiresDrain.1

/-- A rejected or given-back incarnation cannot enter the HCD queue again. -/
def HcdLifecycleState.closedToHcd (s : HcdLifecycleState) (submission : UrbSubmission) : Prop :=
  match s.requests submission with
  | some (.completionPending _) | some (.rejected _) | some (.returned _) => True
  | _ => False

private theorem setRequestKeepsClosed (s : HcdLifecycleState) (submission updated : UrbSubmission)
    (ownership : UrbOwnership) (closed : s.closedToHcd submission)
    (preserves : s.closedToHcd updated → (s.setRequest updated ownership).closedToHcd updated) :
    (s.setRequest updated ownership).closedToHcd submission := by
  by_cases same : submission = updated
  · subst submission
    exact preserves closed
  · simpa [HcdLifecycleState.closedToHcd, HcdLifecycleState.setRequest, same] using closed

theorem HcdLifecycleStep.preservesClosed (step : HcdLifecycleStep s event next)
    (closed : s.closedToHcd submission) : next.closedToHcd submission := by
  cases step with
  | start | beginDrain | finishStop | releaseController => exact closed
  | prepareEnqueue _ fresh =>
    apply setRequestKeepsClosed _ _ _ _ closed
    simp [HcdLifecycleState.closedToHcd, fresh]
  | commitEnqueue _ prepared =>
    apply setRequestKeepsClosed _ _ _ _ closed
    simp [HcdLifecycleState.closedToHcd, prepared]
  | rejectEnqueue | giveback | deliverCompletion =>
    apply setRequestKeepsClosed _ _ _ _ closed
    simp [HcdLifecycleState.closedToHcd, HcdLifecycleState.setRequest]
  | retireHardware owned | unlinkEndpoint owned =>
    apply setRequestKeepsClosed _ _ _ _ closed
    simp [HcdLifecycleState.closedToHcd, owned]
  | dequeue =>
    unfold HcdLifecycleState.checkUnlink
    split
    · rename_i found
      apply setRequestKeepsClosed _ _ _ _ closed
      simp [HcdLifecycleState.closedToHcd, found]
    · exact closed
    · exact closed

theorem HcdLifecycleTrace.preservesClosed (trace : HcdLifecycleTrace s events next)
    (closed : s.closedToHcd submission) : next.closedToHcd submission := by
  induction trace with
  | nil => exact closed
  | cons step _ inductionHypothesis => exact inductionHypothesis (step.preservesClosed closed)

theorem HcdLifecycleTrace.closedCannotGiveBack (trace : HcdLifecycleTrace s events next)
    (closed : s.closedToHcd submission) : ¬ HcdLifecycleStep next (.giveback submission report) last := by
  intro step
  obtain ⟨cancel, owned⟩ := step.givebackRequiresRetirement
  simpa [HcdLifecycleState.closedToHcd, owned] using trace.preservesClosed closed

/-- After a giveback, every future trace excludes another giveback of the same
    incarnation. The URB pointer may be reused with a fresh incarnation. -/
theorem HcdLifecycleStep.atMostOneGiveback (giveback : HcdLifecycleStep s (.giveback submission first) next)
    (trace : HcdLifecycleTrace next events after) : ¬ HcdLifecycleStep after (.giveback submission second) last := by
  apply trace.closedCannotGiveBack
  cases giveback
  simp [HcdLifecycleState.closedToHcd, HcdLifecycleState.setRequest]

theorem HcdLifecycleStep.failedEnqueueCannotGiveBack (reject : HcdLifecycleStep s (.rejectEnqueue submission error) next)
    (trace : HcdLifecycleTrace next events after) : ¬ HcdLifecycleStep after (.giveback submission report) last := by
  apply trace.closedCannotGiveBack
  simp [HcdLifecycleState.closedToHcd, reject.rejectionRollsBackBeforeCommit.2]

end Driver.Linux.Usb
