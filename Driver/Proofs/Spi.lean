import Driver.Targets

namespace Driver.Spi

open Hardware.PollingSPI

def spiLive : Registers → Nat → KernelState Registers := live Targets.spi.platformDriver.operations

def spiCall (delay byte : Nat) : Option (Execution Registers) :=
  dispatch spiDevice 0 [byte] (spiLive ⟨delay, 0⟩ aperture)

theorem spiReadyOnLastPoll : (spiCall 15 165).map Execution.result = some 165 := by
  rfl

theorem spiBudgetExhaustion : (spiCall 16 165).map (fun x => (x.result, x.events)) =
    some (errorCode .timedOut, .lock :: .writel 0 165 :: List.replicate 16 (.readl 4) ++ [.unlock]) := by
  rfl

end Driver.Spi
