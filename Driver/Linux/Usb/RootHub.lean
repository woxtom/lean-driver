import Driver.Proofs.Equivalence
import Driver.Subsystems.Usb

namespace Driver.Linux.Usb

open Driver.Usb

def portGuard : Expr :=
  .bin .bitAnd (.bin .less (.imm 0) (.var 0))
    (.bin .equal (.bin .less (.var 1) (.var 0)) (.imm 0))

def changeGuard : Expr :=
  .bin .bitAnd (.bin .less (.imm (firstChangeFeature - 1)) (.var 2))
    (.bin .less (.var 2) (.imm (lastChangeFeature + 1)))

def requestGuard : RootPortOp → Expr
  | .getStatus => portGuard
  | .acknowledgeChange => .bin .bitAnd portGuard changeGuard

def rootPortCallback (op : RootPortOp) (body : Stmt) : Callback :=
  ⟨op.argc, some (requestGuard op, .pipe), body⟩

def requestLocals (op : RootPortOp) (port count feature : Nat) : Locals :=
  localsFrom ([port, count, feature].take op.argc)

def rootHubLive (body : RootPortOp → Stmt) (hw : State) (bytes : Nat) : KernelState State :=
  live [rootPortCallback .getStatus (body .getStatus),
    rootPortCallback .acknowledgeChange (body .acknowledgeChange)] hw bytes

private theorem bitAndBits (a b : Bool) : u32 (bit a &&& bit b) = bit (a && b) := by
  cases a <;> cases b <;> rfl

private theorem bitEqZero (a : Bool) : (bit a == 0) = !a := by
  cases a <;> rfl

private theorem portGuardEval (vs : Locals) (port count : Nat)
    (hport : port < modulus32) (hcount : count < modulus32)
    (h0 : vs 0 = port) (h1 : vs 1 = count) :
    eval vs portGuard = bit (decide (0 < port ∧ port ≤ count)) := by
  have hupper : (!(decide (count < port))) = decide (port ≤ count) := by
    simpa only [Nat.not_lt] using (decide_not (p := count < port)).symm
  simp only [portGuard, eval, wordOperator, h0, h1, u32Small hport, u32Small hcount,
    show u32 0 = 0 from rfl, bitEqZero, hupper, bitAndBits, Bool.decide_and]

private theorem changeGuardEval (vs : Locals) (feature : Nat)
    (hfeature : feature < modulus32) (h2 : vs 2 = feature) :
    eval vs changeGuard = bit (decide (firstChangeFeature ≤ feature ∧ feature ≤ lastChangeFeature)) := by
  have hfirst : firstChangeFeature - 1 < feature ↔ firstChangeFeature ≤ feature := by
    unfold firstChangeFeature
    omega
  simp only [changeGuard, eval, wordOperator, h2, u32Small hfeature,
    show u32 (firstChangeFeature - 1) = firstChangeFeature - 1 from rfl,
    show u32 (lastChangeFeature + 1) = lastChangeFeature + 1 from rfl,
    bitAndBits, hfirst, Nat.lt_succ_iff, Bool.decide_and]

private theorem requestGuardEval (op : RootPortOp) (port count feature : Nat)
    (hport : port < modulus32) (hcount : count < modulus32) (hfeature : feature < modulus32) :
    eval (requestLocals op port count feature) (requestGuard op) =
      bit (validRequest op count port feature) := by
  have h0 : requestLocals op port count feature 0 = port := by cases op <;> rfl
  have h1 : requestLocals op port count feature 1 = count := by cases op <;> rfl
  have hguard := portGuardEval _ port count hport hcount h0 h1
  cases op with
  | getStatus => simpa only [requestGuard, validRequest, Bool.and_true] using hguard
  | acknowledgeChange =>
    have hchange := changeGuardEval (requestLocals .acknowledgeChange port count feature) feature hfeature rfl
    change wordOperator .bitAnd (eval _ portGuard) (eval _ changeGuard) = _
    rw [hguard, hchange]
    exact bitAndBits _ _

/-- The common guard implements request validation before taking the lock or touching MMIO. -/
theorem runRootPortGuard (mmio : MmioDevice State) (op : RootPortOp) (body : Stmt)
    (state : KernelState State) (port count feature : Nat)
    (hport : port < modulus32) (hcount : count < modulus32) (hfeature : feature < modulus32) :
    runCallback mmio (rootPortCallback op body) [port, count, feature] state =
      if validRequest op count port feature then
        runLocked mmio body state (requestLocals op port count feature)
      else some (completed state (errorCode .pipe) []) := by
  change (if isTrue (eval (requestLocals op port count feature) (requestGuard op)) then
    _ else _) = _
  rw [requestGuardEval op port count feature hport hcount hfeature, isTrueBit] <;> rfl

/-- Device-specific proof obligation for the accepted requests. -/
def ValidRootPortBodies (model : RootHubModel State) (body : RootPortOp → Stmt) : Prop :=
  ∀ hw bytes op port feature,
    model.requiredBytes.toNat ≤ bytes →
    model.portCount hw ≤ model.maxPorts →
    validRequest op (model.portCount hw) port feature = true →
    ∃ out,
      runLocked model.mmio (body op) (rootHubLive body hw bytes)
        (requestLocals op port (model.portCount hw) feature) = some out ∧
      Satisfies op (model.portCount hw) port feature (model.portStatus hw) out.result
        (model.portStatus out.after.hardware)

/-- The generator consumes a program together with its device-specific proof. -/
structure RootHubDriver (model : RootHubModel State) where
  body : RootPortOp → Stmt
  valid : ValidRootPortBodies model body

def RootHubDriver.callback {model : RootHubModel State} (driver : RootHubDriver model)
    (op : RootPortOp) : Callback :=
  rootPortCallback op (driver.body op)

theorem RootHubDriver.correct {model : RootHubModel State} (driver : RootHubDriver model)
    (hw : State) (bytes : Nat) (op : RootPortOp) (port feature : Nat)
    (hbytes : model.requiredBytes.toNat ≤ bytes) (hcount : model.portCount hw ≤ model.maxPorts)
    (hport : port < modulus32) (hfeature : feature < modulus32) :
    ∃ out, runCallback model.mmio (driver.callback op) [port, model.portCount hw, feature]
      (rootHubLive driver.body hw bytes) = some out ∧
      Satisfies op (model.portCount hw) port feature (model.portStatus hw) out.result
        (model.portStatus out.after.hardware) := by
  rw [RootHubDriver.callback, runRootPortGuard _ _ _ _ _ _ _ hport
    (Nat.lt_of_le_of_lt hcount model.maxPortsFits) hfeature]
  by_cases h : validRequest op (model.portCount hw) port feature = true
  · simp only [if_pos h]
    exact driver.valid hw bytes op port feature hbytes hcount h
  · refine ⟨completed (rootHubLive driver.body hw bytes) (errorCode .pipe) [], ?_, ?_⟩
    · simp [h]
    · simp [Satisfies, h, completed, rootHubLive, live]

theorem RootHubDriver.loweredCorrect {model : RootHubModel State} (driver : RootHubDriver model)
    (hw : State) (bytes : Nat) (op : RootPortOp) (port feature : Nat)
    (hbytes : model.requiredBytes.toNat ≤ bytes) (hcount : model.portCount hw ≤ model.maxPorts)
    (hport : port < modulus32) (hfeature : feature < modulus32) :
    ∃ out, cCall model.mmio (lowerCallback (driver.callback op)) [port, model.portCount hw, feature]
      (rootHubLive driver.body hw bytes) = some out ∧
      Satisfies op (model.portCount hw) port feature (model.portStatus hw) out.result
        (model.portStatus out.after.hardware) := by
  rw [callbackEquivalence]
  exact driver.correct hw bytes op port feature hbytes hcount hport hfeature

end Driver.Linux.Usb
