import Driver.Hardware.MMIO

namespace Driver.Hardware.SBSA

def wcs : Nat := 0
def wor : Nat := 8
def aperture : Nat := 12

structure Registers where
  enabled : Bool
  interval : Nat
  refreshes : Nat

def wdtDevice : MmioDevice Registers where
  read32 hw ofs :=
    if ofs == wcs then some ((if hw.enabled then 1 else 0), hw)
    else if ofs == wor then some (hw.interval, hw) else none
  write32 hw ofs value :=
    if ofs == wcs then some { hw with enabled := value != 0, refreshes := hw.refreshes + 1 }
    else if ofs == wor then some { hw with interval := value } else none

end Driver.Hardware.SBSA
