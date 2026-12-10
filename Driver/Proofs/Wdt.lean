import Driver.Targets

namespace Driver.Wdt

open Hardware.SBSA

def wdtLive : Registers → Nat → KernelState Registers := live Targets.wdt.platformDriver.operations

theorem timeoutExecution (hw : Registers) (seconds halfRate : Nat)
    (hseconds : seconds < modulus32) (hrate : halfRate < modulus32) :
    dispatch wdtDevice 3 [seconds, halfRate] (wdtLive hw aperture) =
      if seconds == 0 then
        some (completed (wdtLive hw aperture) (errorCode .invalid) [.lock, .unlock])
      else if seconds * halfRate ≤ max32 then
        let ticks := seconds * halfRate
        let updated := { hw with interval := ticks }
        some (completed (wdtLive updated aperture) 0 [.lock, .writel wor ticks, .unlock])
      else some (completed (wdtLive hw aperture) (errorCode .range) [.lock, .unlock]) := by
  change (run wdtDevice (loadTimeout ;; .ret (.imm 0)) (withLock (wdtLive hw aperture) .held)
    (localsFrom [seconds, halfRate])).bind completeLocked = _
  have h0 : localsFrom [seconds, halfRate] 0 = seconds := rfl
  have h1 : localsFrom [seconds, halfRate] 1 = halfRate := rfl
  simp only [loadTimeout, run, eval, wordOperator, h0, h1, u32Small hseconds, u32Small hrate,
    show u32 0 = 0 from rfl, isTrueBit]
  split
  · rfl
  rename_i nonzero
  simp only [nonzero, if_false, thenRun, finish, checkedValue, h0, h1,
    u32Small hseconds, u32Small hrate]
  by_cases fits : seconds * halfRate ≤ max32
  · have hticks : u32 (seconds * halfRate) = seconds * halfRate := by
      apply u32Small
      unfold max32 at fits
      unfold modulus32
      omega
    simp only [if_pos fits, if_true, Option.map_some', prepend, run, eval, store, hticks, u32Twice,
      show u32 wor = wor from rfl, show (2 == 2 : Bool) = true from rfl]
    rfl
  · simp only [if_neg fits]; rfl

theorem timeoutOverflowSkipsMmio (hw : Registers) (seconds halfRate : Nat)
    (hpositive : 0 < seconds) (hseconds : seconds < modulus32) (hrate : halfRate < modulus32)
    (hoverflow : max32 < seconds * halfRate) :
    dispatch wdtDevice 3 [seconds, halfRate] (wdtLive hw aperture) =
    some (completed (wdtLive hw aperture) (errorCode .range) [.lock, .unlock]) := by
  rw [timeoutExecution hw seconds halfRate hseconds hrate]
  simp [show seconds ≠ 0 by omega, Nat.not_le.mpr hoverflow]

theorem timeoutAtMaximum :
    (dispatch wdtDevice 3 [max32, 1] (wdtLive ⟨false, 0, 0⟩ aperture)).map
      Execution.result = some 0 := rfl

end Driver.Wdt
