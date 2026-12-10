import Driver.Core.Language

namespace Driver.Gpio

inductive GpioOp where
  | getDirection | directionInput | directionOutput | get | setLevel
  deriving BEq

def GpioOp.all : List GpioOp :=
  [.getDirection, .directionInput, .directionOutput, .get, .setLevel]

def GpioOp.index (op : GpioOp) : Nat := List.idxOf op GpioOp.all

/-- The first argument is the line offset. The second, where present, is 0 or 1. -/
def GpioOp.argc : GpioOp → Nat
  | .directionOutput | .setLevel => 2
  | .getDirection | .directionInput | .get => 1

/-- Observable GPIO state for the synchronous push-pull profile. -/
structure Lines where
  isOutput : Nat → Bool
  isHigh : Nat → Bool

def expectedStatus (before : Lines) (op : GpioOp) (pin : Nat) : Int :=
  match op with
  | .getDirection => if before.isOutput pin then 0 else 1
  | .get => if before.isHigh pin then 1 else 0
  | _ => 0

def expectedDirection (before : Lines) (op : GpioOp) (pin i : Nat) : Bool :=
  match op with
  | .directionInput => if pin == i then false else before.isOutput i
  | .directionOutput => if pin == i then true else before.isOutput i
  | _ => before.isOutput i

def expectedLevel (before : Lines) (op : GpioOp) (pin : Nat) (high : Bool) (i : Nat) : Bool :=
  match op with
  | .directionOutput => if pin == i then high else before.isHigh i
  | .setLevel => if (pin == i) && before.isOutput i then high else before.isHigh i
  | _ => before.isHigh i

/-- The result and line state at return, including rejection of an invalid offset. -/
def Satisfies (lineCount : Nat) (op : GpioOp) (pin : Nat) (high : Bool)
    (before : Lines) (result : Int) (after : Lines) : Prop :=
  if pin < lineCount then
    result = expectedStatus before op pin ∧
      ∀ i, i < lineCount →
        after.isOutput i = expectedDirection before op pin i ∧
        after.isHigh i = expectedLevel before op pin high i
  else
    result = errorCode .invalid ∧ after = before

end Driver.Gpio
