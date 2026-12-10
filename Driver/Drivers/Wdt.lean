import Driver.Core.Language
import Driver.Hardware.SBSA

namespace Driver.Wdt

open Hardware.SBSA

def wdtCallback (args : Nat) (code : Stmt) : Callback := ⟨args, none, code⟩

def loadTimeout : Stmt :=
  .ite (.bin .equal (.var 0) (.imm 0)) (.fail .invalid) .skip ;;
  .checked 2 .multiply (.var 0) (.var 1) .range ;;
  .store (.imm wor) (.var 2)

def wdtStart : Callback :=
  wdtCallback 2 (loadTimeout ;; .store (.imm wcs) (.imm 1) ;; .ret (.imm 0))
def wdtStop : Callback := wdtCallback 0 (.store (.imm wcs) (.imm 0) ;; .ret (.imm 0))
def wdtPing : Callback := wdtCallback 0 (.store (.imm wcs) (.imm 1) ;; .ret (.imm 0))
def wdtTimeout : Callback := wdtCallback 2 (loadTimeout ;; .ret (.imm 0))

end Driver.Wdt
