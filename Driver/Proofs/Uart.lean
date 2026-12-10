import Driver.Targets

namespace Driver.Uart

open Hardware.PL011

def uartLive : Registers → Nat → KernelState Registers := live Targets.uart.platformDriver.operations

theorem uartFullTxTimesOutWithoutAWrite :
    (dispatch uartDevice 0 [65] (uartLive ⟨true, [], []⟩ aperture)).map
      (fun x => (x.result, x.events)) =
    some (errorCode .timedOut, .lock :: List.replicate 16 (.readl uartFlags) ++ [.unlock]) := by
  rfl

theorem uartRxConsumesOneWord :
    (dispatch uartDevice 1 [] (uartLive ⟨false, [65, 66], []⟩ aperture)).map
      (fun x => (x.result, x.after.hardware.rxFifo)) = some (65, [66]) := by
  rfl

end Driver.Uart
