import Driver.Core.Language

namespace Driver

/-- A read-only view of the first n initialized bytes returned by an I/O
operation. Indices in a device program must be valid for the shortest frame. -/
abbrev ByteView (n : Nat) := Fin n → UInt8

def ByteView.fromList (n : Nat) (bytes : List UInt8) : Option (ByteView n) :=
  if h : n ≤ bytes.length then
    some (fun index => bytes[index.val]'(Nat.lt_of_lt_of_le index.isLt h))
  else none

theorem ByteView.short (bytes : List UInt8) (h : bytes.length < n) :
    ByteView.fromList n bytes = none := by
  simp [ByteView.fromList, Nat.not_le.mpr h]

def ByteView.locals (bytes : ByteView n) : Locals :=
  fun i => if h : i < n then (bytes ⟨i, h⟩).toNat else 0

theorem ByteView.read (bytes : ByteView n) (i : Fin n) :
    eval (ByteView.locals bytes) (.var i.val) = (bytes i).toNat := by
  simp only [eval, ByteView.locals, dif_pos i.isLt]
  exact u32Small (Nat.lt_trans (bytes i).toNat_lt (by decide))

end Driver
