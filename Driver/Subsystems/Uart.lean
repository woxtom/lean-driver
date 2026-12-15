import Driver.Core.Language

namespace Driver.Uart

inductive UartOp where
  | transmit | receive | txEmpty | startup | shutdown
  deriving BEq

def UartOp.all : List UartOp := [.transmit, .receive, .txEmpty, .startup, .shutdown]

def UartOp.index (op : UartOp) : Nat := List.idxOf op UartOp.all

/-- Transmit receives one byte. The other polled serial operations take no arguments. -/
def UartOp.argc : UartOp → Nat
  | .transmit => 1
  | .receive | .txEmpty | .startup | .shutdown => 0

def byteMask : Nat := 255

/-- Serial-port observations at a callback boundary. -/
structure Port where
  running : Bool
  txFull : Bool
  txBusy : Bool
  pendingRx : List Nat
  transmitted : List Nat

/-- Behavior of the polled 8-bit profile with stable TX capacity during the call. -/
def Satisfies (op : UartOp) (byte : Nat) (before : Port) (result : Int) (after : Port) : Prop :=
  match op with
  | .transmit =>
    if before.txFull then result = errorCode .timedOut ∧ after = before
    else result = 0 ∧ after =
      { before with txBusy := true, transmitted := before.transmitted ++ [byte &&& byteMask] }
  | .receive =>
    match before.pendingRx with
    | [] => result = errorCode .again ∧ after = before
    | word :: rest => result = Int.ofNat (word &&& byteMask) ∧ after = { before with pendingRx := rest }
  | .txEmpty => result = (if before.txBusy then 0 else 1) ∧ after = before
  | .startup => result = 0 ∧ after = { before with running := true }
  | .shutdown => result = 0 ∧ after = { before with running := false }

end Driver.Uart
