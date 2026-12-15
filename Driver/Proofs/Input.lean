import Driver.Subsystems.Input
import Driver.Proofs.Equivalence

namespace Driver.Input

def loweredEvent (bytes : ByteView n) (field : Field n) : Option Event :=
  (cEval (ByteView.locals bytes) (lowerExpr field.expr)).map field.event

theorem fieldCorrect (bytes : ByteView n) (field : Field n) :
    loweredEvent bytes field = some (field.meaning bytes) := by
  rw [loweredEvent, expressionEquivalence]
  cases field with
  | relative axis byte =>
    simp only [Field.expr, ByteView.read, Option.map_some', Field.event, Field.meaning]
  | absolute16 axis low high limit =>
    have hlo := (bytes low).toNat_lt
    have hhi := (bytes high).toNat_lt
    have mulBound : (bytes high).toNat * 256 < modulus32 := by unfold modulus32; omega
    have sumBound : (bytes low).toNat + (bytes high).toNat * 256 < modulus32 := by
      unfold modulus32
      omega
    simp only [Field.expr, eval, wordOperator, unsignedArithmetic,
      show u32 (ByteView.locals bytes low.val) = _ from ByteView.read bytes low,
      show u32 (ByteView.locals bytes high.val) = _ from ByteView.read bytes high,
      show u32 256 = 256 from rfl, u32Small mulBound, u32Small sumBound, Option.map_some',
      Field.event, Field.meaning]
  | key code byte idx =>
    have hi : idx.val < 32 := Nat.lt_trans idx.isLt (by decide)
    have hu : u32 idx.val = idx.val := u32Small (Nat.lt_trans hi (by decide))
    have hs : (bytes byte).toNat >>> idx.val < modulus32 :=
      Nat.lt_of_le_of_lt (Nat.shiftRight_le _ _) (Nat.lt_trans (bytes byte).toNat_lt (by decide))
    have hb : ((bytes byte).toNat >>> idx.val) % 2 < modulus32 :=
      Nat.lt_trans (Nat.mod_lt _ (by decide)) (by decide)
    have bitEq := Nat.testBit_shiftRight (i := idx.val) (j := 0) (bytes byte).toNat
    simp only [Nat.testBit_zero, Nat.add_zero] at bitEq
    simp only [Field.expr, eval, wordOperator, hu, if_pos hi, show u32 1 = 1 from rfl,
      show u32 (ByteView.locals bytes byte.val) = _ from ByteView.read bytes byte,
      u32Small hs, Nat.and_one_is_mod, u32Small hb, Option.map_some', Field.event, Field.meaning]
    rw [bitEq]

theorem absoluteBounded (bytes : ByteView n) (axis : AbsoluteAxis) (lo hi : Fin n)
    (limit : AxisMaximum) :
    ∃ v, v ≤ limit.val ∧
      loweredEvent bytes (.absolute16 axis lo hi limit) = some (.absolute axis v) := by
  rw [fieldCorrect]
  exact ⟨_, Nat.min_le_right _ _, rfl⟩

/-- Any two fields on the same axis clamp against the same registered maximum,
regardless of field order or which bytes they read. -/
theorem Decoder.absoluteMaximumAgrees (decoder : Decoder n expected) (axis : AbsoluteAxis)
    {lo hi otherLo otherHi : Fin n} {limit otherLimit : AxisMaximum}
    (first : Field.absolute16 axis lo hi limit ∈ decoder.fields)
    (second : Field.absolute16 axis otherLo otherHi otherLimit ∈ decoder.fields) :
    limit.val = otherLimit.val := by
  have reflexive (field : Field n) : field.compatibleAbsoluteMaximum field := by
    cases field <;> simp [Field.compatibleAbsoluteMaximum]
  have symmetric {a b : Field n} (compatible : a.compatibleAbsoluteMaximum b) :
      b.compatibleAbsoluteMaximum a := by
    cases a <;> cases b <;> simp only [Field.compatibleAbsoluteMaximum] at compatible ⊢ <;> try trivial
    exact fun sameAxis => (compatible sameAxis.symm).symm
  exact (List.Pairwise.forall_of_forall_of_flip (fun field _ => reflexive field)
    decoder.absoluteMaximumConsistent (decoder.absoluteMaximumConsistent.imp symmetric) first second) rfl

theorem loweredFrame (decoder : Decoder n expected) (bytes : ByteView n) :
    (decoder.fields.mapM (loweredEvent bytes)).map (· ++ [.sync]) = some (expected bytes) := by
  rw [← decoder.correct]
  unfold frame
  suffices h : ∀ fs : List (Field n), fs.mapM (loweredEvent bytes) =
      some (fs.map (Field.meaning bytes)) by rw [h]; rfl
  intro fs
  induction fs with
  | nil => rfl
  | cons f fs ih => simp [List.mapM_cons, fieldCorrect, ih]

end Driver.Input
