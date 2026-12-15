import Driver.Hardware.AsyncDma

namespace Driver.Hardware.Edu

/- The DMA portion of QEMU EDU. We observe only RUN in CMD and the
DMA bit in interrupt status. The controller clears RUN before raising IRQ. -/
open Driver.AsyncDma

def buffer : Nat := 0x40000

structure Registers where
  src : Nat := 0
  dst : Nat := 0
  count : Nat := 0
  receive : Bool := false
  phase : Phase := .idle
  card : Nat := 0

def device : MmioDevice Registers where
  read32 r offset :=
    if offset == 0x24 then some (if r.phase = .pending then 0x100 else 0, r)
    else if offset == 0x98 then some (if r.phase = .running then 1 else 0, r)
    else none
  write32 r offset value :=
    if offset == 0x80 then some { r with src := value }
    else if offset == 0x88 then some { r with dst := value }
    else if offset == 0x90 then some { r with count := value }
    else if offset == 0x98 && (value == 5 || value == 7) then
      some { r with phase := .running, receive := value == 7 }
    else if offset == 0x64 && value == 0x100 then some { r with phase := .idle }
    else none

/-- Only the mapped word and the first word of card RAM are modeled.
A malformed DMA request has no hardware transition. -/
def transfer (address : Nat) (m : Machine Registers) : Option (Machine Registers) :=
  let r := m.regs
  if r.phase != .running || r.count != 4 then none
  else if r.receive then
    if r.src == buffer && r.dst == address then
      some { m with regs.phase := .pending, dma.word := r.card }
    else none
  else
    if r.src == address && r.dst == buffer then
      some { m with regs.phase := .pending, regs.card := m.dma.word }
    else none

def spec : Device Registers := ⟨device, 0x9c, Registers.phase, transfer⟩

end Driver.Hardware.Edu
