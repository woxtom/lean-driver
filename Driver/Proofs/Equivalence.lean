import Driver.Backend.Lowering

namespace Driver

theorem expressionEquivalence (vs : Locals) (e : Expr) :
    cEval vs (lowerExpr e) = some (eval vs e) := by
  induction e with
  | imm | var => rfl
  | complement a ih => simp [lowerExpr, cEval, eval, ih]
  | bin op a b iha ihb =>
    cases op with
    | arithmetic ar => cases ar <;> simp [lowerExpr, cEval, eval, iha, ihb, cBinary,
        wordOperator, lowerArithmetic, unsignedArithmetic]
    | bitAnd | bitOr | bitXor | equal | less =>
      simp [lowerExpr, cEval, eval, iha, ihb, cBinary, wordOperator]
    | shiftL | shiftR =>
      simp [lowerExpr, guardShift, cEval, eval, iha, ihb, cBinary, wordOperator,
        isTrueBit, show u32 32 = 32 from rfl, show u32 0 = 0 from rfl]
      split <;> rfl

theorem within32 (n : Nat) : n ≤ max32 ↔ n < modulus32 := by
  simp only [max32, modulus32]
  omega

theorem wideAddExact {a b : Nat} (ha : a < modulus32) (hb : b < modulus32) :
    u64 (a + b) = a + b := by
  apply Nat.mod_eq_of_lt
  unfold modulus32 at ha hb
  omega

theorem wideMulExact {a b : Nat} (ha : a < modulus32) (hb : b < modulus32) :
    u64 (a * b) = a * b := by
  apply Nat.mod_eq_of_lt
  change a * b < modulus32 * modulus32
  calc
    a * b ≤ modulus32 * b := Nat.mul_le_mul_right _ (Nat.le_of_lt ha)
    _ < modulus32 * modulus32 := Nat.mul_lt_mul_of_pos_left hb (by decide)

theorem truncatingSubExact {a b : Nat} (hba : b ≤ a) (ha : a < modulus32) :
    unsignedArithmetic .subtract a b = a - b := by
  unfold unsignedArithmetic u32
  rw [show a + modulus32 - b = a - b + modulus32 by omega, Nat.add_mod_right]
  exact Nat.mod_eq_of_lt (by omega)

theorem checkedAddTarget {a b : Nat} (ha : a < modulus32) (hb : b < modulus32) :
    (if max32 < u64 (a + b) then none else some (u32 (a + b))) = checkedValue .add a b := by
  rw [wideAddExact ha hb]
  by_cases h : a + b ≤ max32
  · simp [checkedValue, h, Nat.not_lt.mpr h, u32Small ((within32 _).mp h)]
  · simp [checkedValue, h, Nat.lt_of_not_ge h]

theorem checkedMulTarget {a b : Nat} (ha : a < modulus32) (hb : b < modulus32) :
    (if max32 < u64 (a * b) then none else some (u32 (a * b))) = checkedValue .multiply a b := by
  rw [wideMulExact ha hb]
  by_cases h : a * b ≤ max32
  · simp [checkedValue, h, Nat.not_lt.mpr h, u32Small ((within32 _).mp h)]
  · simp [checkedValue, h, Nat.lt_of_not_ge h]

theorem checkedSubTarget {a b : Nat} (ha : a < modulus32) :
    (if a < b then none else some (unsignedArithmetic .subtract a b)) =
      checkedValue .subtract a b := by
  by_cases h : b ≤ a
  · simp [checkedValue, h, Nat.not_lt.mpr h, truncatingSubExact h ha]
  · simp [checkedValue, h, Nat.lt_of_not_ge h]

theorem continuationsEquivalent (first : Option (Outcome State))
    (left right : KernelState State → Locals → Option (Outcome State))
    (h : ∀ s vs, left s vs = right s vs) : cContinue first left = thenRun first right := by
  cases first with
  | none => rfl
  | some x =>
    cases hf : x.flow with
    | returned => simp [cContinue, thenRun, hf]
    | next =>
      simp only [cContinue, thenRun, Option.bind_eq_bind, Option.some_bind, hf, h]
      cases right x.finalState x.localState <;> rfl

theorem loopsEquivalent (attempts : Nat)
    (left right : KernelState State → Locals → Option (Outcome State))
    (step : ∀ s vs, left s vs = right s vs) :
    ∀ s vs, cFor left attempts s vs = repeatRun right attempts s vs := by
  induction attempts with
  | zero => intros; rfl
  | succ n ih =>
    intro s vs
    simp only [cFor, repeatRun, step]
    exact continuationsEquivalent _ _ _ ih

theorem statementEquivalence (dev : MmioDevice State) (code : Stmt) :
    ∀ s vs, cRun dev (lower code) s vs = run dev code s vs := by
  induction code with
  | dmaComplete | dmaConsume | skip | fail => intros; rfl
  | seq first next ihFirst ihNext =>
    intro s vs
    simp only [lower, cRun, run, ihFirst]
    exact continuationsEquivalent _ _ _ ihNext
  | dmaPublish value | assign slot value | ret value =>
    intro s vs
    simp [lower, cRun, run, expressionEquivalence]
  | load slot offset =>
    intro s vs
    simp only [lower, cRun, run, expressionEquivalence, Option.bind_eq_bind, Option.some_bind]
    cases readl dev s (eval vs offset) with
    | none => rfl
    | some pair => cases pair; rfl
  | store offset value =>
    intro s vs
    simp only [lower, cRun, run, expressionEquivalence, Option.bind_eq_bind, Option.some_bind]
    cases writel dev s (eval vs offset) (eval vs value) <;> rfl
  | ite cond yes no ihYes ihNo =>
    intro s vs
    simp [lower, cRun, run, expressionEquivalence, ihYes, ihNo]
  | repeatN n loop ih =>
    intro s vs
    exact loopsEquivalent (u32 n) _ _ ih s vs
  | checked slot op a b err =>
    intro s vs
    have ha := evalRange vs a
    have hb := evalRange vs b
    cases op with
    | add =>
      simp only [lower, cRun, run, overflowTest, cEval, expressionEquivalence, Option.bind_eq_bind, Option.some_bind,
        cBinary, isTrueBit, decide_eq_true_eq, lowerArithmetic, show u32 max32 = max32 from rfl]
      rw [← checkedAddTarget ha hb]
      split <;> rfl
    | subtract =>
      simp only [lower, cRun, run, overflowTest, cEval, expressionEquivalence, Option.bind_eq_bind, Option.some_bind,
        cBinary, isTrueBit, decide_eq_true_eq, lowerArithmetic]
      rw [← checkedSubTarget (b := eval vs b) ha]
      split <;> rfl
    | multiply =>
      simp only [lower, cRun, run, overflowTest, cEval, expressionEquivalence, Option.bind_eq_bind, Option.some_bind,
        cBinary, isTrueBit, decide_eq_true_eq, lowerArithmetic, show u32 max32 = max32 from rfl]
      rw [← checkedMulTarget ha hb]
      split <;> rfl

theorem callbackEquivalence (dev : MmioDevice State) (cb : Callback) (args : List Nat)
    (s : KernelState State) : cCall dev (lowerCallback cb) args s = runCallback dev cb args s := by
  have locked (code : Stmt) (vs : Locals) :
      cRunLocked dev (lower code) s vs = runLocked dev code s vs := by
    simp only [cRunLocked, runLocked]
    cases acquire s with
    | none => rfl
    | some held =>
      simp only [Option.bind_eq_bind, Option.some_bind, statementEquivalence]
      cases run dev code held vs with
      | none => rfl
      | some out =>
        simp only [Option.bind_eq_bind, Option.some_bind, completeLocked]
        cases release out.finalState <;> cases out.flow <;> rfl
  cases hguard : cb.precondition with
  | none => simp [cCall, lowerCallback, runCallback, initialLocals, hguard, locked]
  | some guard =>
    cases guard
    simp [cCall, lowerCallback, runCallback, initialLocals, hguard, expressionEquivalence, locked]

theorem dispatchEquivalence (dev : MmioDevice State) (index : Nat) (args : List Nat)
    (s : KernelState State) : cDispatch dev index args s = dispatch dev index args s := by
  unfold cDispatch dispatch
  cases registered s with
  | none => rfl
  | some table =>
    simp only [Option.bind_eq_bind, Option.some_bind, List.getElem?_map]
    cases h : table[index]? <;> simp [h, callbackEquivalence]

theorem probeEquivalence (sub : PlatformDriver) (env : ProbeEnv) (steps : List ProbeStep) :
    ∀ s : KernelState State, cProbe sub env (steps.map lowerProbeStep) s = runProbe sub env steps s := by
  induction steps with
  | nil => intros; rfl
  | cons first rest ih =>
    intro s
    cases first <;>
      simp only [List.map_cons, lowerProbeStep, cProbe, runProbe, cPrimitive] <;>
      split <;> simp [*, releaseDevres]

theorem platformProbeEquivalence (sub : PlatformDriver) (env : ProbeEnv) (hw : State) :
    cProbe sub env platformPlan (detached hw) = dispatchProbe sub env hw :=
  probeEquivalence sub env defaultProbe (detached hw)

theorem removeEquivalence (s : KernelState State) : cRemove s = dispatchRemove s := by
  unfold cRemove dispatchRemove
  cases registered s <;> rfl

end Driver
