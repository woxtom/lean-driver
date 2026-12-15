import Driver.Subsystems.AsyncDma
import Driver.Proofs.Equivalence

namespace Driver.AsyncDma

/- Normalize the shared callback machinery with a device's definitions. -/
open Lean.Parser.Tactic in
macro "dma_reduce" "[" defs:dsimpArg,* "]" : tactic => do
  let defs : Lean.Syntax.TSepArray [``simpErase, ``simpLemma] "," := ⟨defs.elemsAndSeps⟩
  `(tactic| (dsimp [step, call, runCallback, runLocked, kernel, acquire, live, withLock,
    Program.callback, initialLocals, localsFrom, run, thenRun, eval, readl, writel, mmioAllowed,
    withHardware, completeLocked, release, finish, prepend, u32, modulus32, isTrue, wordOperator,
    store, publish, retire, completed, dmaBusy, $defs,*] <;> try simp))

variable {R : Type} {d : Device R} {p : Program}

/-- The Linux emitter lowers precisely these callbacks. Printing C and the
Linux primitives remain outside this equivalence. -/
theorem loweredCall (m : Machine R) (op : Op) (args : List Nat) :
    (cCall d.mmio (lowerCallback (p.callback op)) args (kernel d p m)).map
      (fun x => (x.result, Machine.mk x.after.hardware x.after.dma)) = call d p m op args := by
  rw [callbackEquivalence]
  unfold call
  cases runCallback d.mmio (p.callback op) args (kernel d p m) <;> rfl

theorem busyBlocksRemoval (m : Machine R) (h : Safe d m) (busy : d.phase m.regs ≠ .idle) :
    cRemove (kernel d p m) = none := by
  have owned : m.dma.owner = .device := Classical.byContradiction fun ne => busy (h.mpr ne)
  simp [cRemove, kernel, owned]

theorem startBusy (a v : Nat) (rx : Bool) (m : Machine R) (h : m.dma.owner ≠ .cpu) :
    step d p a m (.start rx v) = some (-11, m) := by
  rcases m with ⟨r, o, w⟩
  cases o <;> first | rfl | exact (h rfl).elim

theorem prematureRead (a : Nat) (m : Machine R) (h : m.dma.owner ≠ .done) :
    step d p a m .read = some (-11, m) := by
  rcases m with ⟨r, o, w⟩
  cases o <;> first | rfl | exact (h rfl).elim

theorem collectDone (a : Nat) (r : R) (w : Nat) :
    step d p a ⟨r, ⟨.done, w⟩⟩ .read =
    some (Int.ofNat (u32 w), ⟨r, ⟨.cpu, w⟩⟩) := by
  conv => rhs; rw [← u32Twice w]
  rfl

theorem Satisfies.irqOnce (ok : Satisfies d p) (a : Nat) (r : R) (w : Nat)
    (pending : d.phase r = .pending) :
    ∃ n, step d p a ⟨r, ⟨.device, w⟩⟩ .interrupt = some (1, n) ∧
      step d p a n .interrupt = some (0, n) := by
  obtain ⟨r', idle, h⟩ := ok.interrupt a r w pending
  exact ⟨_, h, ok.quiet _ _ (by simp [idle])⟩

theorem Satisfies.interleavingStep (ok : Satisfies d p) (a : Nat) (m n : Machine R)
    (op : Action) (ret : Int) (h : Safe d m) (exec : step d p a m op = some (ret, n)) :
    Safe d n := by
  cases op with
  | hardware =>
    cases ht : d.transfer (u32 a) m with
    | none => simp [step, ht] at exec
    | some next =>
      obtain ⟨_, pending, owned⟩ := ok.hardware _ m next h ht
      simp [step, ht] at exec
      obtain ⟨_, rfl⟩ := exec
      simp [Safe, pending, owned]
  | start dir value =>
    by_cases cpu : m.dma.owner = .cpu
    · rcases m with ⟨r, o, w⟩
      change o = _ at cpu
      subst o
      obtain ⟨_, running, start⟩ := ok.start a value dir r w (h.mpr (by simp))
      rw [start] at exec
      cases exec
      simp [Safe, running]
    · rw [startBusy a value dir m cpu] at exec
      cases exec
      exact h
  | interrupt =>
    by_cases pending : d.phase m.regs = .pending
    · have owned : m.dma.owner = .device :=
        Classical.byContradiction fun ne => (by simpa [pending] using h.mpr ne : False)
      rcases m with ⟨r, o, w⟩
      change o = _ at owned
      subst o
      obtain ⟨_, idle, irq⟩ := ok.interrupt a r w pending
      rw [irq] at exec
      cases exec
      simp [Safe, idle]
    · rw [ok.quiet a m pending] at exec
      cases exec
      exact h
  | poll =>
    rw [ok.poll] at exec
    cases exec
    exact h
  | read =>
    by_cases done : m.dma.owner = .done
    · rcases m with ⟨r, o, w⟩
      change o = _ at done
      subst o
      rw [collectDone] at exec
      cases exec
      simpa [Safe] using h
    · rw [prematureRead a m done] at exec
      cases exec
      exact h

theorem Satisfies.scheduleSafe (ok : Satisfies d p) (a : Nat) (ops : List Action)
    (m n : Machine R) (results : List Int) (h : Safe d m)
    (exec : schedule d p a m ops = some (results, n)) : Safe d n := by
  induction ops generalizing m results with
  | nil =>
    cases exec
    exact h
  | cons op rest ih =>
    cases hs : step d p a m op with
    | none => simp [schedule, hs] at exec
    | some pair =>
      obtain ⟨ret, next⟩ := pair
      cases ht : schedule d p a next rest with
      | none => simp [schedule, hs, ht] at exec
      | some pair =>
        obtain ⟨rs, final⟩ := pair
        simp [schedule, hs, ht] at exec
        obtain ⟨_, rfl⟩ := exec
        exact ih next rs (ok.interleavingStep a m next op ret h hs) ht

end Driver.AsyncDma
