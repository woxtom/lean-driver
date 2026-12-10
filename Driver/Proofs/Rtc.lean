import Driver.Targets

namespace Driver.Rtc

open Hardware.PL031

def rtcLive : Nat → Nat → KernelState Nat := live Targets.rtc.platformDriver.operations

theorem rtcSetReadRoundtrip (old seconds : Nat) (hseconds : seconds < modulus32) :
    match dispatch rtcDevice 1 [seconds] (rtcLive old aperture) with
    | some set =>
      set.result = 0 ∧ dispatch rtcDevice 0 [] set.after =
        some (completed (rtcLive seconds aperture) (Int.ofNat seconds) [.lock, .readl 0, .unlock])
    | none => False := by
  have hset : dispatch rtcDevice 1 [seconds] (rtcLive old aperture) =
      some (completed (rtcLive seconds aperture) 0 [.lock, .writel rtcLoad seconds, .unlock]) := by
    change (run rtcDevice rtcSet.body (withLock (rtcLive old aperture) .held)
      (localsFrom [seconds])).bind completeLocked = _
    simp only [rtcSet, run, eval, show localsFrom [seconds] 0 = seconds from rfl, u32Small hseconds]
    rfl
  rw [hset]
  constructor
  · rfl
  · change some (completed (rtcLive seconds aperture) (Int.ofNat (u32 (u32 seconds)))
      [.lock, .readl 0, .unlock]) = _
    rw [u32Twice, u32Small hseconds]

end Driver.Rtc
