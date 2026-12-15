import Driver.Core.Language

namespace Driver.Rtc

inductive RtcOp where
  | readTime | setTime
  deriving BEq

def RtcOp.all : List RtcOp := [.readTime, .setTime]

def RtcOp.index (op : RtcOp) : Nat := List.idxOf op RtcOp.all

/-- Set-time receives an epoch timestamp in seconds. -/
def RtcOp.argc : RtcOp → Nat
  | .readTime => 0
  | .setTime => 1

/-- Counter behavior within one call, after the ABI has validated the set-time argument. -/
def Satisfies (op : RtcOp) (seconds before : Nat) (result : Int) (after : Nat) : Prop :=
  match op with
  | .readTime => result = Int.ofNat before ∧ after = before
  | .setTime => result = 0 ∧ after = seconds

end Driver.Rtc
