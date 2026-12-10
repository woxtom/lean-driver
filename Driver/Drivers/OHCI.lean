import Driver.Hardware.OHCI
import Driver.Subsystems.Usb

namespace Driver.Ohci

def portStatusAddress : Expr :=
  .bin (.arithmetic .add) (.imm (Hardware.OHCI.firstPortStatus - 4))
    (.bin (.arithmetic .multiply) (.imm 4) (.var 0))

def rootPortBody : Usb.RootPortOp → Stmt
  | .getStatus => .load 2 portStatusAddress ;; .ret (.var 2)
  | .acknowledgeChange =>
    .store portStatusAddress (.bin .shiftL (.imm 1) (.var 2)) ;; .ret (.imm 0)

end Driver.Ohci
