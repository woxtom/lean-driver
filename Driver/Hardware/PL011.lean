import Driver.Hardware.MMIO

namespace Driver.Hardware.PL011

def aperture : Nat := 60
def uartData : Nat := 0
def uartFlags : Nat := 24
def uartControl : Nat := 48
def uartInterruptMask : Nat := 56
def uartIntegerBaud : Nat := 36
def uartFractionalBaud : Nat := 40
def uartLineControl : Nat := 44

structure Registers where
  txFull : Bool
  rxFifo : List Nat
  txFifo : List Nat

def uartDevice : MmioDevice Registers where
  read32 hw offset :=
    if offset == uartFlags then
      some ((if hw.txFull then 32 else 0) + (if hw.rxFifo.isEmpty then 16 else 0), hw)
    else if offset == uartData then
      match hw.rxFifo with
      | [] => none
      | value :: rest => some (value, { hw with rxFifo := rest })
    else none
  write32 hw offset value :=
    if offset == uartData then some { hw with txFifo := hw.txFifo ++ [value] }
    else if [uartControl, uartInterruptMask, uartIntegerBaud, uartFractionalBaud, uartLineControl].contains offset then some hw
    else none

end Driver.Hardware.PL011
