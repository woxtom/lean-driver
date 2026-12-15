import Driver.Hardware.PL011
import Driver.Subsystems.Uart

namespace Driver.Uart

open Hardware.PL011

def txAttempts : Nat := 16

def pollTx : Stmt :=
  .load 1 (.imm uartFlags) ;;
  .ite (.bin .bitAnd (.var 1) (.imm txFullFlag)) .skip
    (.store (.imm uartData) (.bin .bitAnd (.var 0) (.imm byteMask)) ;; .ret (.imm 0))

def uartBody : UartOp → Stmt
  | .transmit => .repeatN txAttempts pollTx ;; .fail .timedOut
  | .receive =>
    .load 0 (.imm uartFlags) ;;
    .ite (.bin .bitAnd (.var 0) (.imm rxEmptyFlag)) (.fail .again)
      (.load 1 (.imm uartData) ;; .ret (.bin .bitAnd (.var 1) (.imm byteMask)))
  | .txEmpty =>
    .load 0 (.imm uartFlags) ;;
    .ret (.bin .equal (.bin .bitAnd (.var 0) (.imm busyFlag)) (.imm 0))
  | .startup =>
    -- 24 MHz input clock, 115200 baud, 8N1 with internal loopback.
    .store (.imm uartControl) (.imm 0) ;;
    .store (.imm uartInterruptMask) (.imm 0) ;;
    .store (.imm uartIntegerBaud) (.imm 13) ;; .store (.imm uartFractionalBaud) (.imm 1) ;;
    .store (.imm uartLineControl) (.imm 112) ;;
    .store (.imm uartControl) (.imm 897) ;; .ret (.imm 0)
  | .shutdown => .store (.imm uartControl) (.imm 0) ;; .ret (.imm 0)

end Driver.Uart
