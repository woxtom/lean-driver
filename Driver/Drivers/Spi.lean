import Driver.Core.Language
import Driver.Hardware.PollingSPI

namespace Driver.Spi

open Hardware.PollingSPI

def spiAttempts : Nat := 16

def spiByte : Callback :=
  ⟨1, none,
    .store (.imm spiData) (.bin .bitAnd (.var 0) (.imm 255)) ;;
    .repeatN spiAttempts (.load 1 (.imm spiStatus) ;;
      .ite (.bin .bitAnd (.var 1) (.imm 1))
        (.load 2 (.imm spiData) ;; .ret (.bin .bitAnd (.var 2) (.imm 255))) .skip) ;;
    .fail .timedOut⟩

end Driver.Spi
