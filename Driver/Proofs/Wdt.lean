import Driver.Targets

namespace Driver.Wdt

open Hardware.SBSA

def wdtLive : Registers → Nat → KernelState Registers := live Targets.wdt.platformDriver.operations

private def complete (hw : Registers) (bytes : Nat) (result : Int) (accesses : List Event) :
    Execution Registers :=
  completed (wdtLive hw bytes) result (.lock :: accesses ++ [.unlock])

private def operationEffect (hw : Registers) (bytes : Nat) (op : WdtOp) (seconds halfRate : Nat) :
    Execution Registers :=
  match op with
  | .stop => complete { hw with enabled := false, refreshes := hw.refreshes + 1 } bytes 0 [.writel wcs 0]
  | .ping => complete { hw with enabled := true, refreshes := hw.refreshes + 1 } bytes 0 [.writel wcs 1]
  | .start | .setTimeout =>
    match timeoutTicks max32 seconds halfRate with
    | .error errno => complete hw bytes (errorCode errno) []
    | .ok ticks =>
      match op with
      | .start =>
        complete { hw with enabled := true, interval := ticks, refreshes := hw.refreshes + 1 }
          bytes 0 [.writel wor ticks, .writel wcs 1]
      | _ => complete { hw with interval := ticks } bytes 0 [.writel wor ticks]

private theorem loadTimeoutExecution (hw : Registers) (bytes seconds halfRate : Nat)
    (hbytes : aperture ≤ bytes) (hseconds : seconds < modulus32) (hrate : halfRate < modulus32) :
    let held := withLock (wdtLive hw bytes) .held
    let args := localsFrom [seconds, halfRate]
    run wdtDevice loadTimeout held args =
      some (match timeoutTicks max32 seconds halfRate with
        | .error errno => finish held args (.returned (errorCode errno)) []
        | .ok ticks =>
          finish (withLock (wdtLive { hw with interval := ticks } bytes) .held) (store args 2 ticks)
            .next [.writel wor ticks]) := by
  dsimp only
  have h0 : localsFrom [seconds, halfRate] 0 = seconds := rfl
  have h1 : localsFrom [seconds, halfRate] 1 = halfRate := rfl
  simp only [loadTimeout, run, eval, wordOperator, h0, h1, u32Small hseconds, u32Small hrate,
    show u32 0 = 0 from rfl, isTrueBit, beq_iff_eq]
  by_cases hz : seconds = 0
  · simp [timeoutTicks, hz, thenRun, finish]
  simp only [timeoutTicks, hz, if_false, thenRun, finish, checkedValue, h0, h1,
    u32Small hseconds, u32Small hrate]
  by_cases fits : seconds * halfRate ≤ max32
  · have hticks := u32Small ((within32 _).mp fits)
    have written : writel wdtDevice (withLock (wdtLive hw bytes) .held) wor (seconds * halfRate) =
        some (withLock (wdtLive { hw with interval := seconds * halfRate } bytes) .held) := by
      simp [writel, mmioAllowed, wdtLive, live, withLock, wdtDevice, withHardware, wor, wcs,
        show 12 ≤ bytes from hbytes]
    simp only [if_pos fits, Option.map_some', prepend, run, eval, store, hticks, u32Twice,
      show u32 wor = wor from rfl, show (2 == 2 : Bool) = true from rfl, if_true, written]
    rfl
  · simp [fits, prepend]

private theorem writeControl (hw : Registers) (bytes value : Nat) (hbytes : aperture ≤ bytes) :
    writel wdtDevice (withLock (wdtLive hw bytes) .held) wcs value =
      some (withLock (wdtLive { hw with enabled := value != 0, refreshes := hw.refreshes + 1 } bytes) .held) := by
  have mapped : 4 ≤ bytes := Nat.le_trans (by decide : 4 ≤ aperture) hbytes
  simp [writel, mmioAllowed, wdtLive, live, withLock, wdtDevice, withHardware, wcs, mapped]

private theorem callbackExecution (hw : Registers) (bytes seconds halfRate : Nat) (op : WdtOp)
    (hbytes : aperture ≤ bytes) (hseconds : seconds < modulus32) (hrate : halfRate < modulus32) :
    dispatch wdtDevice op.index [seconds, halfRate] (wdtLive hw bytes) =
      some (operationEffect hw bytes op seconds halfRate) := by
  have control (value : Nat) (hvalue : value < modulus32) :
      (run wdtDevice (.store (.imm wcs) (.imm value) ;; .ret (.imm 0))
        (withLock (wdtLive hw bytes) .held) (localsFrom [])).bind completeLocked =
        some (complete { hw with enabled := value != 0, refreshes := hw.refreshes + 1 }
          bytes 0 [.writel wcs value]) := by
    simp only [run, eval, show u32 wcs = wcs from rfl, u32Small hvalue, writeControl _ _ _ hbytes]
    rfl
  cases op with
  | stop => exact control 0 (by decide)
  | ping => exact control 1 (by decide)
  | start | setTimeout =>
    change (thenRun (run wdtDevice loadTimeout (withLock (wdtLive hw bytes) .held)
      (localsFrom [seconds, halfRate])) _).bind completeLocked = _
    rw [loadTimeoutExecution _ _ _ _ hbytes hseconds hrate]
    cases h : timeoutTicks max32 seconds halfRate with
    | error errno =>
      simp only [h, operationEffect, thenRun, finish]
      rfl
    | ok ticks =>
      simp only [h, operationEffect, thenRun, finish, run, eval, show u32 wcs = wcs from rfl,
        show u32 1 = 1 from rfl, writeControl _ _ _ hbytes]
      rfl

def status (hw : Registers) : Status := ⟨hw.enabled, hw.interval, hw.refreshes⟩

theorem callbackFunctionality (hw : Registers) (bytes seconds halfRate : Nat) (op : WdtOp)
    (hbytes : aperture ≤ bytes) (hseconds : seconds < modulus32) (hrate : halfRate < modulus32) :
    ∃ out, dispatch wdtDevice op.index [seconds, halfRate] (wdtLive hw bytes) = some out ∧
      Satisfies op max32 seconds halfRate (status hw) out.result (status out.after.hardware) := by
  refine ⟨_, callbackExecution hw bytes seconds halfRate op hbytes hseconds hrate, ?_⟩
  cases op with
  | stop => exact ⟨rfl, rfl, rfl⟩
  | ping => exact ⟨rfl, rfl⟩
  | start | setTimeout =>
    cases h : timeoutTicks max32 seconds halfRate <;>
      simp [Satisfies, operationEffect, h, complete, completed, status, wdtLive, live]

theorem loweredCallbackFunctionality (hw : Registers) (bytes seconds halfRate : Nat) (op : WdtOp)
    (hbytes : aperture ≤ bytes) (hseconds : seconds < modulus32) (hrate : halfRate < modulus32) :
    ∃ out, cDispatch wdtDevice op.index [seconds, halfRate] (wdtLive hw bytes) = some out ∧
      Satisfies op max32 seconds halfRate (status hw) out.result (status out.after.hardware) := by
  rw [dispatchEquivalence]
  exact callbackFunctionality hw bytes seconds halfRate op hbytes hseconds hrate

theorem timeoutExecution (hw : Registers) (seconds halfRate : Nat)
    (hseconds : seconds < modulus32) (hrate : halfRate < modulus32) :
    dispatch wdtDevice WdtOp.setTimeout.index [seconds, halfRate] (wdtLive hw aperture) =
      if seconds == 0 then
        some (completed (wdtLive hw aperture) (errorCode .invalid) [.lock, .unlock])
      else if seconds * halfRate ≤ max32 then
        let ticks := seconds * halfRate
        let updated := { hw with interval := ticks }
        some (completed (wdtLive updated aperture) 0 [.lock, .writel wor ticks, .unlock])
      else some (completed (wdtLive hw aperture) (errorCode .range) [.lock, .unlock]) := by
  rw [callbackExecution _ _ _ _ _ (Nat.le_refl _) hseconds hrate]
  by_cases hz : seconds = 0 <;> by_cases fits : seconds * halfRate ≤ max32 <;>
    simp [operationEffect, timeoutTicks, complete, hz, fits]

theorem timeoutOverflowSkipsMmio (hw : Registers) (seconds halfRate : Nat)
    (hpositive : 0 < seconds) (hseconds : seconds < modulus32) (hrate : halfRate < modulus32)
    (hoverflow : max32 < seconds * halfRate) :
    dispatch wdtDevice WdtOp.setTimeout.index [seconds, halfRate] (wdtLive hw aperture) =
    some (completed (wdtLive hw aperture) (errorCode .range) [.lock, .unlock]) := by
  rw [timeoutExecution hw seconds halfRate hseconds hrate]
  simp [show seconds ≠ 0 by omega, Nat.not_le.mpr hoverflow]

theorem timeoutAtMaximum :
    (dispatch wdtDevice WdtOp.setTimeout.index [max32, 1] (wdtLive ⟨false, 0, 0⟩ aperture)).map
      Execution.result = some 0 := rfl

end Driver.Wdt
