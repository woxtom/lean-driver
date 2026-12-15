import Driver.Proofs.Equivalence

namespace Driver

theorem probeContract (sub : PlatformDriver) (env : ProbeEnv) (hw : State) :
    dispatchProbe sub env hw =
      match env.memory with
      | none => .error einval (detached hw) []
      | some r =>
        if validResource sub.aperture r then
          if env.allocationSucceeds then
            match env.mappingErrno with
            | some e => .error e (detached hw) [.privateState]
            | none =>
              match env.registrationErrno with
              | some e => .error e (detached hw) [.mmioMapping r.bytes, .privateState]
              | none => .ok (live sub.operations hw r.bytes)
          else .error enomem (detached hw) []
        else .error einval (detached hw) [] := by
  rcases env with ⟨memory, alloc, mapError, registerError⟩
  cases memory with
  | none => rfl
  | some r =>
    cases h : validResource sub.aperture r <;> cases alloc <;> cases mapError <;> cases registerError <;>
      simp [dispatchProbe, defaultProbe, runProbe, probePrimitive, h, detached,
        live, push, withLock, releaseDevres]

theorem probeInitializes (sub : PlatformDriver) (env : ProbeEnv) (hw : State) (s : KernelState State) :
    dispatchProbe sub env hw = .ok s →
    ∃ r, env.memory = some r ∧ validResource sub.aperture r = true ∧
      s = live sub.operations hw r.bytes := by
  rw [probeContract]
  cases env.memory with
  | none => simp
  | some r =>
    cases h : validResource sub.aperture r <;> cases env.allocationSucceeds <;>
      cases env.mappingErrno <;> cases env.registrationErrno <;> simp [h] <;> exact Eq.symm

theorem probeRollsBack (sub : PlatformDriver) (env : ProbeEnv) (hw : State) (e : Positive)
    (s : KernelState State) (released : List ManagedResource) :
    dispatchProbe sub env hw = .error e s released → s = detached hw := by
  rw [probeContract]
  cases env.memory with
  | none =>
    intro h
    exact (ProbeResult.error.inj h).2.1.symm
  | some r =>
    cases h : validResource sub.aperture r <;> cases env.allocationSucceeds <;>
      cases env.mappingErrno <;> cases env.registrationErrno <;>
      simp [h, show detached hw = s ↔ s = detached hw from eq_comm] <;> intros <;> assumption

theorem removeReleasesInOrder (table : List Callback) (hw : State) (bytes : Nat) :
    dispatchRemove (live table hw bytes) =
      some (detached hw, [.registeredOps table, .mmioMapping bytes, .privateState]) := rfl

theorem detachedCannotDispatch (dev : MmioDevice State) (hw : State) (index : Nat)
    (args : List Nat) : dispatch dev index args (detached hw) = none := rfl

def mmioBound : Stmt → Nat
  | .dmaPublish _ | .dmaConsume _ => 2
  | .load _ _ | .store _ _ => 1
  | .seq a b => mmioBound a + mmioBound b
  | .ite _ a b => max (mmioBound a) (mmioBound b)
  | .repeatN count loop => u32 count * mmioBound loop
  | _ => 0

def accessEvent : Event → Prop
  | .dmaWrite _ | .dmaRead _ | .dmaWmb | .dmaRmb => True
  | .readl _ | .writel _ _ => True
  | _ => False

def BodyInvariant (s : KernelState State) (bound : Nat) (out : Option (Outcome State)) : Prop :=
  ∀ x, out = some x →
    x.finalState.resources = s.resources ∧ x.finalState.lock = s.lock ∧
    (∀ e ∈ x.trace, accessEvent e) ∧ x.trace.length ≤ bound

theorem sequenceInvariant (s : KernelState State) (first : Option (Outcome State))
    (next : KernelState State → Locals → Option (Outcome State)) (a b : Nat)
    (hFirst : BodyInvariant s a first) (hNext : ∀ s' vs, BodyInvariant s' b (next s' vs)) :
    BodyInvariant s (a + b) (thenRun first next) := by
  intro x hx
  cases first with
  | none => simp [thenRun] at hx
  | some before =>
    obtain ⟨hr, hl, htrace, hlen⟩ := hFirst before rfl
    cases hflow : before.flow with
    | next =>
      cases hLater : next before.finalState before.localState with
      | none => simp [thenRun, hflow, hLater] at hx
      | some later =>
        obtain ⟨hr', hl', htrace', hlen'⟩ := hNext _ _ later hLater
        simp only [thenRun, hflow, hLater, Option.map_some', Option.some.injEq] at hx
        subst x
        refine ⟨hr'.trans hr, hl'.trans hl, ?_, ?_⟩
        · intro e he
          rcases List.mem_append.mp he with hb | hlater
          · exact htrace e hb
          · exact htrace' e hlater
        · simpa only [prepend, List.length_append] using Nat.add_le_add hlen hlen'
    | returned =>
      simp only [thenRun, hflow, Option.some.injEq] at hx
      subst x
      exact ⟨hr, hl, htrace, by omega⟩

theorem bodyInvariantMonotone (s : KernelState State) (a b : Nat) (out : Option (Outcome State))
    (hbound : a ≤ b) (h : BodyInvariant s a out) : BodyInvariant s b out := by
  intro x hx
  obtain ⟨hr, hl, htrace, hlen⟩ := h x hx
  exact ⟨hr, hl, htrace, Nat.le_trans hlen hbound⟩

theorem repeatInvariant (budget actions : Nat)
    (step : KernelState State → Locals → Option (Outcome State))
    (h : ∀ s vs, BodyInvariant s actions (step s vs)) :
    ∀ s vs, BodyInvariant s (budget * actions) (repeatRun step budget s vs) := by
  induction budget with
  | zero =>
    intro s vs
    simp [repeatRun, BodyInvariant, finish]
  | succ n ih =>
    intro s vs
    rw [repeatRun, Nat.succ_mul, Nat.add_comm (n * actions)]
    exact sequenceInvariant s _ _ _ _ (h s vs) ih

theorem statementInvariants (dev : MmioDevice State) (code : Stmt) :
    ∀ s vs, BodyInvariant s (mmioBound code) (run dev code s vs) := by
  induction code with
  | dmaPublish | dmaComplete | dmaConsume =>
    intro s vs
    cases h : s.dma.owner <;>
      simp [run, mmioBound, publish, retire, consume, h, dmaBusy, BodyInvariant, finish, accessEvent]
  | skip | assign | ret | fail =>
    intro s vs
    simp [run, mmioBound, BodyInvariant, finish]
  | seq first next ihFirst ihNext =>
    intro s vs
    exact sequenceInvariant s _ _ _ _ (ihFirst s vs) ihNext
  | load slot offset =>
    intro s vs
    by_cases allowed : mmioAllowed s (eval vs offset) = true
    · cases hr : dev.read32 s.hardware (eval vs offset) <;>
        simp [run, mmioBound, BodyInvariant, readl, allowed, hr, finish, withHardware, accessEvent]
    · simp [run, BodyInvariant, readl, allowed]
  | store offset value =>
    intro s vs
    by_cases allowed : mmioAllowed s (eval vs offset) = true
    · cases hw : dev.write32 s.hardware (eval vs offset) (eval vs value) <;>
        simp [run, mmioBound, BodyInvariant, writel, allowed, hw, finish, withHardware, accessEvent]
    · simp [run, BodyInvariant, writel, allowed]
  | ite cond yes no ihYes ihNo =>
    intro s vs
    simp only [run, mmioBound]
    split
    · exact bodyInvariantMonotone s _ _ _ (Nat.le_max_left _ _) (ihYes s vs)
    · exact bodyInvariantMonotone s _ _ _ (Nat.le_max_right _ _) (ihNo s vs)
  | repeatN budget loop ih =>
    intro s vs
    exact repeatInvariant (u32 budget) (mmioBound loop) (run dev loop) ih s vs
  | checked slot op a b failure =>
    intro s vs
    cases h : checkedValue op (eval vs a) (eval vs b) <;>
      simp [run, mmioBound, h, BodyInvariant, finish]

theorem completedLockedTrace (dev : MmioDevice State) (code : Stmt) (s : KernelState State)
    (vs : Locals) (out : Execution State) (hidle : s.lock = .idle) (hrun : runLocked dev code s vs = some out) :
    out.after.resources = s.resources ∧ out.after.lock = .idle ∧
    ∃ accesses, out.events = .lock :: accesses ++ [.unlock] ∧
      (∀ e ∈ accesses, accessEvent e) ∧ accesses.length ≤ mmioBound code := by
  simp only [runLocked, acquire, hidle, Option.bind_eq_bind, Option.some_bind] at hrun
  cases hbody : run dev code (withLock s .held) vs with
  | none => simp [hbody] at hrun
  | some x =>
    obtain ⟨hr, hl, htrace, hbound⟩ := statementInvariants dev code _ _ x hbody
    change x.finalState.lock = .held at hl
    simp only [hbody, Option.some_bind, completeLocked, release, hl,
      Option.map_some', Option.some.injEq] at hrun
    subst out
    exact ⟨hr, rfl, x.trace, rfl, htrace, hbound⟩

theorem emittedCallbackLockScope (dev : MmioDevice State) (cb : Callback) (args : List Nat)
    (s : KernelState State) (out : Execution State) (hidle : s.lock = .idle)
    (hrun : cCall dev (lowerCallback cb) args s = some out) :
    out.after.resources = s.resources ∧ out.after.lock = .idle ∧
    (out.events = [] ∨ ∃ accesses, out.events = .lock :: accesses ++ [.unlock] ∧
      (∀ e ∈ accesses, accessEvent e) ∧ accesses.length ≤ mmioBound cb.body) := by
  rw [callbackEquivalence] at hrun
  have locked (h : runLocked dev cb.body s (initialLocals cb args) = some out) :=
    completedLockedTrace dev cb.body s (initialLocals cb args) out hidle h
  cases hguard : cb.precondition with
  | none =>
    obtain ⟨hr, hl, htrace⟩ := locked (by simpa [runCallback, hguard] using hrun)
    exact ⟨hr, hl, Or.inr htrace⟩
  | some guard =>
    obtain ⟨test, err⟩ := guard
    by_cases htest : isTrue (eval (initialLocals cb args) test) = true
    · obtain ⟨hr, hl, htrace⟩ := locked (by simpa [runCallback, hguard, htest] using hrun)
      exact ⟨hr, hl, Or.inr htrace⟩
    · simp [runCallback, hguard, htest] at hrun
      subst out
      exact ⟨rfl, hidle, Or.inl rfl⟩

end Driver
