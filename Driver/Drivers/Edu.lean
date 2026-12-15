import Driver.Hardware.Edu
import Driver.Subsystems.AsyncDma

namespace Driver.Edu

open Hardware.Edu

def program : AsyncDma.Program where
  kick receive :=
    let host := Expr.var 0
    let card := Expr.imm buffer
    .store (.imm 0x80) (if receive then card else host) ;;
    .store (.imm 0x88) (if receive then host else card) ;;
    .store (.imm 0x90) (.imm 4) ;;
    .store (.imm 0x98) (.imm (if receive then 7 else 5))
  acknowledge :=
    .load 0 (.imm 0x24) ;;
    .ite (.bin .bitAnd (.var 0) (.imm 0x100))
      (.load 1 (.imm 0x98) ;;
       .ite (.bin .bitAnd (.var 1) (.imm 1)) (.ret (.imm 0)) .skip ;;
       .store (.imm 0x64) (.imm 0x100))
      (.ret (.imm 0))
  busy := .load 0 (.imm 0x98) ;; .ret (.bin .bitAnd (.var 0) (.imm 1))

end Driver.Edu
