import Driver.Hardware.PL061
import Driver.Subsystems.Gpio

namespace Driver.Gpio

open Hardware

def dirReg : Expr := .imm PL061.directionOffset
def pinExpr : Expr := .var 0
def valueExpr : Expr := .var 1
def mask : Expr := .var 2
def word : Expr := .var 3
def dataReg : Expr := .bin .shiftL mask (.imm PL061.dataShift)
def withMask : Stmt := .assign 2 (.bin .shiftL (.imm 1) pinExpr)
def writeLevel : Stmt := .ite valueExpr (.store dataReg mask) (.store dataReg (.imm 0))

/-- The register-level implementation selected by each GPIO operation. -/
def pl061Body (op : GpioOp) : Stmt := withMask ;; (match op with
  | .getDirection => .load 3 dirReg ;; .ret (.bin .equal (.bin .bitAnd word mask) (.imm 0))
  | .directionInput =>
    .load 3 dirReg ;; .store dirReg (.bin .bitAnd word (.complement mask)) ;; .ret (.imm 0)
  | .directionOutput =>
    -- Masked data writes only affect output lines.
    .load 3 dirReg ;; .store dirReg (.bin .bitOr word mask) ;; writeLevel ;; .ret (.imm 0)
  | .get => .load 3 dataReg ;; .ret (.bin .less (.imm 0) word)
  | .setLevel => writeLevel ;; .ret (.imm 0))

end Driver.Gpio
