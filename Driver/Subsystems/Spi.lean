import Driver.Core.Language

namespace Driver.Spi

inductive SpiOp where
  | transferByte
  deriving BEq

def SpiOp.all : List SpiOp := [.transferByte]

def SpiOp.index (op : SpiOp) : Nat := List.idxOf op SpiOp.all

/-- The byte to transmit, or zero for receive-only transfers. -/
def SpiOp.argc : SpiOp → Nat
  | .transferByte => 1

def byteMask : Nat := 255

/-- Full-duplex byte result for a device response with a given number of busy polls. -/
def Satisfies (op : SpiOp) (pollBudget busyPolls reply : Nat) (result : Int) : Prop :=
  match op with
  | .transferByte =>
    if busyPolls < pollBudget then result = Int.ofNat (reply &&& byteMask)
    else result = errorCode .timedOut

end Driver.Spi
