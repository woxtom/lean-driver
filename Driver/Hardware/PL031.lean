import Driver.Hardware.MMIO

namespace Driver.Hardware.PL031

def rtcData : Nat := 0
def rtcLoad : Nat := 8
def aperture : Nat := 12

def rtcDevice : MmioDevice Nat where
  read32 seconds ofs := if ofs == rtcData then some (seconds, seconds) else none
  write32 _ ofs value := if ofs == rtcLoad then some value else none

end Driver.Hardware.PL031
