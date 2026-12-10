import Driver.Core.Language
import Driver.Hardware.PL031

namespace Driver.Rtc

open Hardware.PL031

def rtcRead : Callback := ⟨0, none, .load 0 (.imm rtcData) ;; .ret (.var 0)⟩
def rtcSet : Callback := ⟨1, none, .store (.imm rtcLoad) (.var 0) ;; .ret (.imm 0)⟩

end Driver.Rtc
