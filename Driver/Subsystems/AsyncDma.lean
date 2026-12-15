import Driver.Hardware.AsyncDma
import Driver.Core.Semantics

namespace Driver.AsyncDma

/-- Device-specific DSL fragments. The subsystem owns the callback ABI,
buffer publication, completion transition and collection. -/
structure Program where
  kick : Bool → Stmt
  /-- Return zero for other interrupts. Fall through only after acknowledging
  a retired transfer. -/
  acknowledge : Stmt
  /-- Return one while hardware may still access the DMA buffer. -/
  busy : Stmt

inductive Op where
  | submit (receive : Bool)
  | irq | collect | busy

def Program.callback (p : Program) : Op → Callback
  | .submit rx => ⟨2, none, .dmaPublish (.var 1) ;; p.kick rx⟩
  | .irq => ⟨0, none, p.acknowledge ;; .dmaComplete ;; .ret (.imm 1)⟩
  | .collect => ⟨0, none, .dmaConsume 0 ;; .ret (.var 0)⟩
  | .busy => ⟨0, none, p.busy⟩

variable {R : Type} (d : Device R) (p : Program)

def kernel (m : Machine R) : KernelState R :=
  let table := [.submit false, .submit true, .irq, .collect, .busy].map p.callback
  { live table m.regs d.bytes.toNat with dma := m.dma }

/-- Scheduling points are callback boundaries. Hardware can finish before
the waiter runs, and interrupt delivery can be delayed. -/
inductive Action where
  | start (receive : Bool) (value : Nat)
  | hardware | interrupt | read | poll

def call (m : Machine R) (op : Op) (args : List Nat) : Option (Int × Machine R) := do
  let x ← runCallback d.mmio (p.callback op) args (kernel d p m)
  return (x.result, ⟨x.after.hardware, x.after.dma⟩)

def step (address : Nat) (m : Machine R) : Action → Option (Int × Machine R)
  | .start rx value => call d p m (.submit rx) [address, value]
  | .hardware => (d.transfer (u32 address) m).map (0, ·)
  | .interrupt => call d p m .irq []
  | .read => call d p m .collect []
  | .poll => call d p m .busy []

def schedule (a : Nat) : Machine R → List Action → Option (List Int × Machine R)
  | m, [] => some ([], m)
  | m, op :: rest => do
    let (result, next) ← step d p a m op
    let (results, final) ← schedule a next rest
    return (result :: results, final)

def Safe (m : Machine R) : Prop :=
  d.phase m.regs = .idle ↔ m.dma.owner ≠ .device

def roundTrip (value poison : Nat) : List Action :=
  [.start false value, .hardware, .interrupt, .read,
   .start true poison, .hardware, .interrupt, .read]

/-- Engine obligations independent of the client protocol or PCI transport. -/
structure Satisfies : Prop where
  start : ∀ a v rx r w, d.phase r = .idle → ∃ r', d.phase r' = .running ∧
    step d p a ⟨r, ⟨.cpu, w⟩⟩ (.start rx v) = some (0, ⟨r', ⟨.device, u32 v⟩⟩)
  hardware : ∀ a m n, Safe d m → d.transfer a m = some n →
    d.phase m.regs = .running ∧ d.phase n.regs = .pending ∧ n.dma.owner = .device
  quiet : ∀ a m, d.phase m.regs ≠ .pending → step d p a m .interrupt = some (0, m)
  interrupt : ∀ a r w, d.phase r = .pending → ∃ r', d.phase r' = .idle ∧
    step d p a ⟨r, ⟨.device, w⟩⟩ .interrupt = some (1, ⟨r', ⟨.done, w⟩⟩)
  /-- Probe may encounter an old interrupt before the first submission. -/
  stale : ∀ a r w o, o ≠ .device → d.phase r = .pending → ∃ r', d.phase r' = .idle ∧
    step d p a ⟨r, ⟨o, w⟩⟩ .interrupt = some (errorCode .again, ⟨r', ⟨o, w⟩⟩)
  poll : ∀ a m, step d p a m .poll =
    some (if d.phase m.regs = .running then 1 else 0, m)

structure Certified where
  program : Program
  valid : Satisfies d program

/-- Additional data-integrity contract required by the roundtrip file. -/
structure LoopbackDriver extends Certified d where
  ready : ∃ r, d.phase r = .idle
  loopback : ∀ a v poison r w, d.phase r = .idle → ∃ r', d.phase r' = .idle ∧
    schedule d program a ⟨r, ⟨.cpu, w⟩⟩ (roundTrip v poison) =
      some ([0, 0, 1, Int.ofNat (u32 v), 0, 0, 1, Int.ofNat (u32 v)],
        ⟨r', ⟨.cpu, u32 v⟩⟩)

end Driver.AsyncDma
