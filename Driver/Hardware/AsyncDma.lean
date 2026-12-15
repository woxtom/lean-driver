import Driver.Linux.Model

namespace Driver.AsyncDma

inductive Phase where
  | idle | running | pending
  deriving DecidableEq

structure Machine (R : Type) where
  regs : R
  dma : DmaSlot := {}

/-- One command engine with coherent memory and an independently delivered IRQ.
The device spec supplies the actual register semantics and DMA transition. -/
structure Device (R : Type) where
  mmio : MmioDevice R
  bytes : UInt32
  phase : R → Phase
  transfer : Nat → Machine R → Option (Machine R)

end Driver.AsyncDma
