import Driver.Hardware.PL031
import Driver.Subsystems.Rtc

namespace Driver.Rtc

open Hardware.PL031

def rtcBody : RtcOp → Stmt
  | .readTime => .load 0 (.imm rtcData) ;; .ret (.var 0)
  | .setTime => .store (.imm rtcLoad) (.var 0) ;; .ret (.imm 0)

end Driver.Rtc
