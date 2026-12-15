import Driver.Proofs.Equivalence
import Driver.Subsystems.Usb.Ecm

namespace Driver.Usb.Ecm

theorem Transport.separateInterfaces {t : Transport} {f : FunctionInfo}
    (ok : t.accepts f = true) :
    f.master ≠ f.slave ∧ f.macIndex ≠ 0 ∧ f.segment = t.segment.val ∧
    f.activeAlt ≠ 0 ∧ f.idleEndpoints = 0 := by
  obtain ⟨master, slave, segment, mac, idle, active⟩ :=
    of_decide_eq_true (Bool.and_eq_true_iff.mp ok).1
  rw [master, slave, active]
  exact ⟨t.distinct, mac, segment, Nat.ne_of_gt t.activeAlt.property.1, idle⟩

theorem Transport.bulkPair {t : Transport} {f : FunctionInfo} (ok : t.accepts f = true) :
    ∃ rx tx, (f.endpoints = [rx, tx] ∨ f.endpoints = [tx, rx]) ∧
      rx.address.toNat = 128 + t.rxEndpoint.val ∧ tx.address.toNat = t.txEndpoint.val ∧
      rx.attributes = 2 ∧ tx.attributes = 2 ∧ rx.packetBytes > 0 ∧ tx.packetBytes > 0 := by
  have pair := (Bool.and_eq_true_iff.mp ok).2
  split at pair
  · rename_i a b h
    rcases Bool.or_eq_true_iff.mp pair with ab | ba
    · have ⟨r, s⟩ := Bool.and_eq_true_iff.mp ab
      obtain ⟨ra, rk, rp⟩ := of_decide_eq_true r
      obtain ⟨sa, sk, sp⟩ := of_decide_eq_true s
      exact ⟨a, b, .inl h, ra, sa, rk, sk, rp, sp⟩
    · have ⟨r, s⟩ := Bool.and_eq_true_iff.mp ba
      obtain ⟨ra, rk, rp⟩ := of_decide_eq_true r
      obtain ⟨sa, sk, sp⟩ := of_decide_eq_true s
      exact ⟨b, a, .inr h, ra, sa, rk, sk, rp, sp⟩
  · contradiction

private theorem bitAnd (a b : Bool) : u32 (bit a &&& bit b) = bit (a && b) := by
  cases a <;> cases b <;> rfl

theorem FrameDriver.lowered {spec : Device} (driver : FrameDriver spec) (size : Nat)
    (protocol : UInt16) (fits : size < modulus32) :
    cEval (localsFrom [size, protocol.toNat])
      (lowerExpr (driver.policy.expr spec.transport.segment)) =
      some (bit (spec.expected size protocol)) := by
  have bound : spec.transport.segment.val + 1 < modulus32 :=
    Nat.lt_of_le_of_lt (Nat.succ_le_succ spec.transport.segment.property.2) (by decide)
  have wordBound : protocol.toNat < modulus32 := Nat.lt_trans protocol.toNat_lt (by decide)
  have lo : (13 < size) = (14 ≤ size) := rfl
  have hi : (size < spec.transport.segment.val + 1) = (size ≤ spec.transport.segment.val) :=
    propext Nat.lt_succ_iff
  rw [expressionEquivalence, ← driver.correct]
  cases p : driver.policy with
  | any =>
    simp only [Protocol.expr, Protocol.accepts, Protocol.admits, eval, wordOperator,
      show localsFrom [size, protocol.toNat] 0 = size from rfl, u32Small fits, u32Small bound,
      show u32 13 = 13 from rfl, bitAnd, Bool.and_true, lo, hi, Bool.decide_and]
  | only tag =>
    have tagBound : tag.val < modulus32 := Nat.lt_of_le_of_lt tag.property.2 (by decide)
    simp only [Protocol.expr, Protocol.accepts, Protocol.admits, eval, wordOperator,
      show localsFrom [size, protocol.toNat] 0 = size from rfl,
      show localsFrom [size, protocol.toNat] 1 = protocol.toNat from rfl,
      u32Small fits, u32Small bound, u32Small wordBound, u32Small tagBound,
      show u32 13 = 13 from rfl, bitAnd, lo, hi, Bool.decide_and]

theorem FrameDriver.forwarded {spec : Device} (driver : FrameDriver spec)
    {bytes out : List UInt8} (success : driver.forward bytes = some out) :
    out = bytes ∧ 14 ≤ bytes.length ∧ bytes.length ≤ spec.transport.segment.val ∧
      ∃ hi lo, bytes[12]? = some hi ∧ bytes[13]? = some lo ∧
        spec.expected bytes.length (UInt16.ofNat (hi.toNat * 256 + lo.toNat)) = true := by
  unfold forward at success
  split at success
  · contradiction
  · rename_i size
    simp only [Bool.or_eq_true, decide_eq_true_eq] at size
    cases high : bytes[12]? <;> simp [high] at success
    cases low : bytes[13]? <;> simp [low, driver.correct] at success
    rename_i hi lo
    exact ⟨success.2.symm, by omega, by omega, hi, lo, rfl, rfl, by simpa using success.1⟩

end Driver.Usb.Ecm
