import Driver.Hardware.MMIO

namespace Driver.Hardware.PollingSPI

-- The demo controller has one chip-select, an eight-bit TX/RX data port,
-- and a completion bit. Writing data starts one transfer.
def spiData : Nat := 0
def spiStatus : Nat := 4
def aperture : Nat := 8

structure Registers where
  delay : Nat
  rxWord : Nat

def spiDevice : MmioDevice Registers where
  read32 hw offset :=
    if offset == spiStatus then
      match hw.delay with
      | 0 => some (1, hw)
      | n + 1 => some (0, { hw with delay := n })
    else if offset == spiData then some (hw.rxWord, hw) else none
  write32 hw offset value :=
    if offset == spiData then some { hw with rxWord := value } else none

end Driver.Hardware.PollingSPI
