import Driver.Hardware.SBSA
import Driver.Subsystems.Wdt

namespace Driver.Wdt

open Hardware.SBSA

def loadTimeout : Stmt :=
  .ite (.bin .equal (.var 0) (.imm 0)) (.fail .invalid) .skip ;;
  .checked 2 .multiply (.var 0) (.var 1) .range ;;
  .store (.imm wor) (.var 2)

def wdtBody : WdtOp → Stmt
  | .start => loadTimeout ;; .store (.imm wcs) (.imm 1) ;; .ret (.imm 0)
  | .stop => .store (.imm wcs) (.imm 0) ;; .ret (.imm 0)
  | .ping => .store (.imm wcs) (.imm 1) ;; .ret (.imm 0)
  | .setTimeout => loadTimeout ;; .ret (.imm 0)

end Driver.Wdt
