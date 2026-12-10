import Driver.Core.Language
import Driver.Hardware.PL011

namespace Driver.Uart

open Hardware.PL011

def uartCb (args : Nat) (code : Stmt) : Callback := ⟨args, none, code⟩

def uartTx : Callback := uartCb 1
  (.repeatN 16 (.load 1 (.imm uartFlags) ;;
    .ite (.bin .bitAnd (.var 1) (.imm 32)) .skip
      (.store (.imm uartData) (.bin .bitAnd (.var 0) (.imm 255)) ;; .ret (.imm 0))) ;;
   .fail .timedOut)

def uartRx : Callback := uartCb 0
  (.load 0 (.imm uartFlags) ;;
   .ite (.bin .bitAnd (.var 0) (.imm 16)) (.fail .again)
      (.load 1 (.imm uartData) ;; .ret (.bin .bitAnd (.var 1) (.imm 255))))

def uartEmpty : Callback := uartCb 0
  (.load 0 (.imm uartFlags) ;;
   .ret (.bin .equal (.bin .bitAnd (.var 0) (.imm 8)) (.imm 0)))

-- 24 MHz input clock, 115200 baud, 8N1. The QEMU binding enables internal loopback.
def uartStart : Callback := uartCb 0
  (.store (.imm uartControl) (.imm 0) ;;
   .store (.imm uartInterruptMask) (.imm 0) ;;
   .store (.imm uartIntegerBaud) (.imm 13) ;; .store (.imm uartFractionalBaud) (.imm 1) ;;
   .store (.imm uartLineControl) (.imm 112) ;;
   .store (.imm uartControl) (.imm 897) ;; .ret (.imm 0))

def uartStop : Callback := uartCb 0 (.store (.imm uartControl) (.imm 0) ;; .ret (.imm 0))

end Driver.Uart
