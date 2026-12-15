import Driver.Linux.AsyncDma
import Driver.Proofs.AsyncDma

namespace Driver.Tests.DmaReuse

open Driver.AsyncDma

/-- A second, synthetic device. Writing the host address to one of two
doorbells selects direction. One shared status register uses bits 0 and 1. -/
structure Regs where
  address : Nat
  receive : Bool
  phase : Phase
  data : Nat

def mmio : MmioDevice Regs where
  read32 r off :=
    if off == 8 then some (match r.phase with
      | .idle => 0 | .running => 1 | .pending => 2, r)
    else none
  write32 r off v :=
    if off == 0 || off == 4 then some ⟨v, off == 4, .running, r.data⟩
    else if off == 8 && v == 2 then some { r with phase := .idle }
    else none

def transfer (a : Nat) (m : Machine Regs) : Option (Machine Regs) :=
  if m.regs.phase = .running ∧ m.regs.address = a then
    let v := if m.regs.receive then m.regs.data else m.dma.word
    some ⟨{ m.regs with phase := .pending, data := v }, ⟨m.dma.owner, v⟩⟩
  else none

def spec : Device Regs := ⟨mmio, 12, Regs.phase, transfer⟩

def program : Program where
  kick rx := .store (.imm (if rx then 4 else 0)) (.var 0)
  acknowledge := .load 0 (.imm 8) ;;
    .ite (.bin .bitAnd (.var 0) (.imm 2)) (.store (.imm 8) (.imm 2)) (.ret (.imm 0))
  busy := .load 0 (.imm 8) ;; .ret (.bin .bitAnd (.var 0) (.imm 1))

private theorem launch (a v : Nat) (rx : Bool) (r : Regs) (w : Nat) :
    step spec program a ⟨r, ⟨.cpu, w⟩⟩ (.start rx v) =
    some (0, ⟨⟨u32 a, rx, .running, r.data⟩, ⟨.device, u32 v⟩⟩) := by
  cases rx <;> dma_reduce [program, spec, mmio]

private theorem ack (a addr data w : Nat) (rx : Bool) :
    step spec program a ⟨⟨addr, rx, .pending, data⟩, ⟨.device, w⟩⟩ .interrupt =
    some (1, ⟨⟨addr, rx, .idle, data⟩, ⟨.done, w⟩⟩) := by
  dma_reduce [program, spec, mmio]

private theorem tick (a : Nat) (m : Machine Regs) :
    step spec program a m .hardware = (transfer (u32 a) m).map (0, ·) := rfl

def driver : LoopbackDriver spec where
  program := program
  valid := {
    start := fun a v rx r w _ => ⟨_, rfl, launch a v rx r w⟩
    hardware := by
      intro a m n h ht
      change transfer a m = some n at ht
      simp only [transfer] at ht
      split at ht
      · rename_i running
        cases ht
        refine ⟨running.1, rfl, Classical.byContradiction fun ne => ?_⟩
        have idle : m.regs.phase = .idle := h.mpr ne
        simp [running.1] at idle
      · contradiction
    quiet := by
      rintro a ⟨⟨addr, rx, phase, data⟩, dma⟩ h
      cases phase <;> simp [spec] at h <;> dma_reduce [program, spec, mmio]
    interrupt := by
      rintro a ⟨addr, rx, phase, data⟩ w h
      change phase = _ at h
      subst phase
      exact ⟨_, rfl, ack a addr data w rx⟩
    stale := by
      rintro a ⟨addr, rx, phase, data⟩ w o ne h
      change phase = _ at h
      subst phase
      refine ⟨⟨addr, rx, .idle, data⟩, rfl, ?_⟩
      cases o <;> simp at ne <;> dma_reduce [program, spec, mmio]
    poll := by
      rintro a ⟨⟨addr, rx, phase, data⟩, dma⟩
      cases phase <;> dma_reduce [program, spec, mmio]
  }
  ready := ⟨⟨0, false, .idle, 0⟩, rfl⟩
  loopback := by
    intro a v poison r w _
    refine ⟨⟨u32 a, true, .idle, u32 v⟩, rfl, ?_⟩
    simp [roundTrip, schedule, launch, tick, transfer, ack, collectDone, u32Twice]

def binding : Linux.AsyncDma.PciBinding spec := ⟨"lean-fixture", 0xfeed, 0x1234, driver⟩

end Driver.Tests.DmaReuse
