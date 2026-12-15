import Driver.Core.Buffer

namespace Driver.Input

inductive Key where
  | left | right | middle | side | extra | volumeUp | volumeDown
  deriving DecidableEq, Repr

inductive Axis where
  | x | y | wheel
  deriving DecidableEq, Repr

inductive AbsoluteAxis where
  | x | y | pressure
  deriving DecidableEq, Repr

abbrev AxisMaximum := { v : Nat // 0 < v ∧ v ≤ 65535 }

inductive Event where
  | key (code : Key) (pressed : Bool)
  | relative (axis : Axis) (delta : Int)
  | absolute (axis : AbsoluteAxis) (value : Nat)
  | sync
  deriving DecidableEq, Repr

def signedByte (v : Nat) : Int :=
  if v < 128 then Int.ofNat v else Int.ofNat v - 256

/-- A bounded report decoder. Capability registration and event emission
are both derived from this list, in the order supplied by the device. -/
inductive Field (n : Nat) where
  | key (code : Key) (byte : Fin n) (index : Fin 8)
  | relative (axis : Axis) (byte : Fin n)
  /-- Two independently bounded byte positions, low byte first. Clamp corrupt
  coordinates to the same range the Input client advertises. -/
  | absolute16 (axis : AbsoluteAxis) (low high : Fin n) (maximum : AxisMaximum)

/-- Linux advertises one maximum per absolute axis. Repeated fields for the
same axis must use that maximum for each event. -/
def Field.compatibleAbsoluteMaximum : Field n → Field n → Prop
  | .absolute16 axis _ _ limit, .absolute16 other _ _ otherLimit =>
    axis = other → limit.val = otherLimit.val
  | _, _ => True

instance : DecidableRel (@Field.compatibleAbsoluteMaximum n) := fun first second => by
  cases first <;> cases second <;> unfold Field.compatibleAbsoluteMaximum <;> infer_instance

def Field.meaning (bytes : ByteView n) : Field n → Event
  | .key code byte index => .key code ((bytes byte).toNat.testBit index.val)
  | .relative axis byte => .relative axis (signedByte (bytes byte).toNat)
  | .absolute16 axis low high limit =>
    .absolute axis (min ((bytes low).toNat + (bytes high).toNat * 256) limit.val)

def Field.expr : Field n → Expr
  | .key _ byte index =>
    .bin .bitAnd (.bin .shiftR (.var byte.val) (.imm index.val)) (.imm 1)
  | .relative _ byte => .var byte.val
  | .absolute16 _ low high _ =>
    .bin (.arithmetic .add) (.var low.val)
      (.bin (.arithmetic .multiply) (.var high.val) (.imm 256))

def Field.event : Field n → Nat → Event
  | .key code _ _, v => .key code (decide (v = 1))
  | .relative axis _, v => .relative axis (signedByte v)
  | .absolute16 axis _ _ limit, v => .absolute axis (min v limit.val)

def frame (fields : List (Field n)) (bytes : ByteView n) : List Event :=
  fields.map (Field.meaning bytes) ++ [.sync]

/-- The expected event stream is supplied by the device spec, independently
of the choice of decoder fields. -/
structure Decoder (n : Nat) (expected : ByteView n → List Event) where
  fields : List (Field n)
  correct : ∀ bytes, frame fields bytes = expected bytes
  absoluteMaximumConsistent : fields.Pairwise Field.compatibleAbsoluteMaximum := by decide

end Driver.Input
