import Driver.Drivers.Edu
import Driver.Proofs.AsyncDma

namespace Driver.Edu

open Hardware.Edu AsyncDma

private theorem submitCpu (a v : Nat) (rx : Bool) (r : Registers) (w : Nat) :
    step spec program a ⟨r, ⟨.cpu, w⟩⟩ (.start rx v) =
    some (0, ⟨⟨if rx then buffer else u32 a, if rx then u32 a else buffer,
      4, rx, .running, r.card⟩, ⟨.device, u32 v⟩⟩) := by
  cases rx <;> dma_reduce [program, spec, device, buffer]

private theorem pendingIrq (a src dst count card w : Nat) (rx : Bool) :
    step spec program a ⟨⟨src, dst, count, rx, .pending, card⟩, ⟨.device, w⟩⟩ .interrupt =
    some (1, ⟨⟨src, dst, count, rx, .idle, card⟩, ⟨.done, w⟩⟩) := by
  dma_reduce [program, spec, device, buffer]

private theorem hardwareStep (a : Nat) (m : Machine Registers) :
    step spec program a m .hardware = (transfer (u32 a) m).map (0, ·) := rfl

def driver : LoopbackDriver spec where
  program := program
  valid := {
    start := by
      intro a v rx r w _
      exact ⟨_, rfl, submitCpu a v rx r w⟩
    hardware := by
      intro a m n h ht
      change transfer a m = some n at ht
      simp only [transfer] at ht
      split at ht
      · contradiction
      · rename_i running
        simp at running
        have owned : m.dma.owner = .device := Classical.byContradiction fun ne => by
          have idle : m.regs.phase = .idle := h.mpr ne
          simp [running.1] at idle
        split at ht <;> split at ht <;> simp at ht <;> subst n <;>
          exact ⟨running.1, rfl, owned⟩
    quiet := by
      rintro a ⟨⟨src, dst, count, rx, phase, card⟩, dma⟩ h
      cases phase <;> simp [spec] at h <;> dma_reduce [program, spec, device, buffer]
    interrupt := by
      rintro a ⟨src, dst, count, rx, phase, card⟩ w h
      change phase = _ at h
      subst phase
      exact ⟨_, rfl, pendingIrq a src dst count card w rx⟩
    stale := by
      rintro a ⟨src, dst, count, rx, phase, card⟩ w o ne h
      change phase = _ at h
      subst phase
      refine ⟨⟨src, dst, count, rx, .idle, card⟩, rfl, ?_⟩
      cases o <;> simp at ne <;> dma_reduce [program, spec, device, buffer]
    poll := by
      rintro a ⟨⟨src, dst, count, rx, phase, card⟩, dma⟩
      cases phase <;> dma_reduce [program, spec, device, buffer]
  }
  ready := ⟨{}, rfl⟩
  loopback := by
    intro a v poison r w _
    refine ⟨⟨buffer, u32 a, 4, true, .idle, u32 v⟩, rfl, ?_⟩
    simp [roundTrip, schedule, submitCpu, hardwareStep, transfer, pendingIrq, collectDone, u32Twice]

end Driver.Edu
