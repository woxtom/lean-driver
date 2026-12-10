import Driver.Linux.Usb
import Driver.Tests.UsbDevice

namespace Driver.Tests.UsbReuse

open Driver.Usb Driver.Linux.Usb Driver.Tests.UsbDevice

private def body : RootPortOp → Stmt
  | .getStatus => .seq (.load 2 (.imm statusOffset)) (.ret (.var 2))
  | .acknowledgeChange => .seq (.store (.imm acknowledgeOffset) (.var 2)) (.ret (.imm 0))

private theorem acknowledgeBit (status : BitVec 32) (feature index : Nat) :
    (acknowledge status feature).getLsbD index =
      if index = feature then false else status.getLsbD index := by
  by_cases hindex : index < 32
  · rw [acknowledge, BitVec.getLsbD_and, BitVec.getLsbD_not, BitVec.getLsbD_ofNat,
      Nat.testBit_two_pow]
    by_cases hselected : index = feature
    · simp [hindex, hselected]
    · simp [hindex, hselected, Ne.symm hselected]
  · simp [BitVec.getLsbD_ge _ _ (Nat.le_of_not_gt hindex)]

/-- The device reads a fixed status register and acknowledges by writing the feature selector. -/
def driver : RootHubDriver model where
  body := body
  valid := by
    intro status bytes op port feature hbytes _ hrequest
    have hport : port = 1 := by
      have hvalid : 0 < port ∧ port ≤ 1 :=
        of_decide_eq_true (Bool.and_eq_true_iff.mp hrequest).1
      omega
    subst port
    change acknowledgeOffset + 4 ≤ bytes at hbytes
    change validRequest op 1 1 feature = true at hrequest
    cases op with
    | getStatus =>
      have hstatusBytes : statusOffset + 4 ≤ bytes :=
        Nat.le_trans (by decide : statusOffset + 4 ≤ acknowledgeOffset + 4) hbytes
      have hword : u32 status.toNat = status.toNat := u32Small status.isLt
      refine ⟨completed (rootHubLive body status bytes) (Int.ofNat status.toNat)
        [.lock, .readl statusOffset, .unlock], ?_, ?_⟩
      · simp [model, body, runLocked, rootHubLive, live, acquire, withLock, run, thenRun,
          readl, mmioAllowed, mmio, withHardware, eval, store, finish, prepend, completeLocked,
          release, hstatusBytes, hword, show statusOffset % 4 = 0 by decide,
          show u32 statusOffset = statusOffset by decide]
      · simp [Satisfies, hrequest, model, completed, rootHubLive, live]
    | acknowledgeChange =>
      have hfeature : 16 ≤ feature ∧ feature ≤ 20 :=
        of_decide_eq_true (Bool.and_eq_true_iff.mp hrequest).2
      have hword : u32 feature = feature := u32Small (by unfold modulus32; omega)
      have hselector : requestLocals .acknowledgeChange 1 1 feature 2 = feature := rfl
      refine ⟨completed (withHardware (rootHubLive body status bytes) (acknowledge status feature))
        0 [.lock, .writel acknowledgeOffset feature, .unlock], ?_, ?_⟩
      · simp [model, body, runLocked, rootHubLive, live, acquire, withLock, run, thenRun,
          writel, mmioAllowed, mmio, withHardware, eval, finish, prepend, completeLocked,
          release, hbytes, hselector, hword, hfeature, show u32 0 = 0 by decide,
          show acknowledgeOffset % 4 = 0 by decide,
          show u32 acknowledgeOffset = acknowledgeOffset by decide]
      · simp only [Satisfies, hrequest, if_true, completed, withHardware, rootHubLive, live,
          model, true_and]
        intro port index
        by_cases hport : port = 1 <;> simp [hport, acknowledgeBit]

end Driver.Tests.UsbReuse
