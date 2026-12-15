import Driver.Hardware.PollingSPI
import Driver.Subsystems.Spi

namespace Driver.Spi

open Hardware.PollingSPI

def spiAttempts : Nat := 16

def pollByte : Stmt :=
  .load 1 (.imm spiStatus) ;;
  .ite (.bin .bitAnd (.var 1) (.imm 1))
    (.load 2 (.imm spiData) ;; .ret (.bin .bitAnd (.var 2) (.imm byteMask))) .skip

def spiBody : SpiOp → Stmt
  | .transferByte =>
    .store (.imm spiData) (.bin .bitAnd (.var 0) (.imm byteMask)) ;;
    .repeatN spiAttempts pollByte ;;
    .fail .timedOut

end Driver.Spi
