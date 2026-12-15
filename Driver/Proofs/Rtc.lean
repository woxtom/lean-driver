import Driver.Targets

namespace Driver.Rtc

open Hardware.PL031

def rtcLive : Nat → Nat → KernelState Nat := live Targets.rtc.platformDriver.operations

theorem readExecution (old bytes : Nat) (hbytes : aperture ≤ bytes) :
    dispatch rtcDevice RtcOp.readTime.index [] (rtcLive old bytes) =
      some (completed (rtcLive old bytes) (Int.ofNat (u32 old)) [.lock, .readl rtcData, .unlock]) := by
  have mapped : rtcData + 4 ≤ bytes := Nat.le_trans (by decide : rtcData + 4 ≤ aperture) hbytes
  have read :
      readl rtcDevice (withLock (rtcLive old bytes) .held) rtcData =
        some (old, withLock (rtcLive old bytes) .held) := by
    simp [readl, mmioAllowed, rtcLive, live, withLock, rtcDevice, withHardware, rtcData,
      show 4 ≤ bytes from mapped]
  change (run rtcDevice (rtcBody .readTime) (withLock (rtcLive old bytes) .held)
    (localsFrom [])).bind completeLocked = _
  simp only [rtcBody, run, eval, show u32 rtcData = rtcData from rfl, read, Option.map_some',
    thenRun, finish, store, show (0 == 0 : Bool) = true from rfl, if_true, u32Twice]
  rfl

theorem setExecution (old seconds bytes : Nat) (hbytes : aperture ≤ bytes) (hseconds : seconds < modulus32) :
    dispatch rtcDevice RtcOp.setTime.index [seconds] (rtcLive old bytes) =
      some (completed (rtcLive seconds bytes) 0 [.lock, .writel rtcLoad seconds, .unlock]) := by
  have written :
      writel rtcDevice (withLock (rtcLive old bytes) .held) rtcLoad seconds =
        some (withLock (rtcLive seconds bytes) .held) := by
    simp [writel, mmioAllowed, rtcLive, live, withLock, rtcDevice, withHardware, rtcLoad,
      show 12 ≤ bytes from hbytes]
  change (run rtcDevice (rtcBody .setTime) (withLock (rtcLive old bytes) .held)
    (localsFrom [seconds])).bind completeLocked = _
  simp only [rtcBody, run, eval, show u32 rtcLoad = rtcLoad from rfl,
    show localsFrom [seconds] 0 = seconds from rfl, u32Small hseconds, written]
  rfl

theorem callbackFunctionality (old seconds bytes : Nat) (op : RtcOp)
    (hbytes : aperture ≤ bytes) (hseconds : seconds < modulus32) :
    ∃ out, dispatch rtcDevice op.index [seconds] (rtcLive old bytes) = some out ∧
      Satisfies op seconds (u32 old) out.result (u32 out.after.hardware) := by
  cases op with
  | readTime => exact ⟨_, readExecution old bytes hbytes, rfl, rfl⟩
  | setTime => exact ⟨_, setExecution old seconds bytes hbytes hseconds, rfl, u32Small hseconds⟩

theorem loweredCallbackFunctionality (old seconds bytes : Nat) (op : RtcOp)
    (hbytes : aperture ≤ bytes) (hseconds : seconds < modulus32) :
    ∃ out, cDispatch rtcDevice op.index [seconds] (rtcLive old bytes) = some out ∧
      Satisfies op seconds (u32 old) out.result (u32 out.after.hardware) := by
  rw [dispatchEquivalence]
  exact callbackFunctionality old seconds bytes op hbytes hseconds

theorem rtcSetReadRoundtrip (old seconds : Nat) (hseconds : seconds < modulus32) :
    match dispatch rtcDevice RtcOp.setTime.index [seconds] (rtcLive old aperture) with
    | some set =>
      set.result = 0 ∧ dispatch rtcDevice RtcOp.readTime.index [] set.after =
        some (completed (rtcLive seconds aperture) (Int.ofNat seconds) [.lock, .readl rtcData, .unlock])
    | none => False := by
  rw [setExecution old seconds aperture (Nat.le_refl _) hseconds]
  refine ⟨rfl, ?_⟩
  change dispatch rtcDevice RtcOp.readTime.index [] (rtcLive seconds aperture) = _
  rw [readExecution seconds aperture (Nat.le_refl _), u32Small hseconds]

end Driver.Rtc
