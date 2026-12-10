import Driver.Hardware.MMIO

namespace Driver.Hardware.PL061

-- This hand-written model covers the PL061 data and direction registers on QEMU virt.
def lineCount : Nat := 8
def dataShift : Nat := 2
def directionOffset : Nat := 1024
def requiredBytes : Nat := directionOffset + 4
def gpioBits : Nat := 2 ^ lineCount - 1

structure Registers where
  directions : Nat
  levels : Nat

def reset : Registers := ⟨0, 0⟩

inductive Address where
  | direction
  | data (mask : Nat)

def decode (offset : Nat) : Option Address :=
  if offset == directionOffset then some .direction
  else if decide (offset < directionOffset) && (offset % 4 == 0) then some (.data (offset >>> dataShift))
  else none

def maskUpdate (old mask value : Nat) : Nat :=
  (old ^^^ (old &&& mask)) ||| (value &&& mask)

def readRegister (r : Registers) : Address → Nat
  | .direction => r.directions &&& gpioBits
  | .data mask => r.levels &&& mask

def writeRegister (r : Registers) (reg : Address) (value : Nat) : Registers :=
  match reg with
  | .direction => { r with directions := value &&& gpioBits }
  | .data mask => { r with levels := maskUpdate r.levels (mask &&& r.directions) value }

def read32 (r : Registers) (offset : Nat) : Option Nat :=
  (decode offset).map (readRegister r)

def write32 (r : Registers) (offset value : Nat) : Option Registers :=
  (decode offset).map fun reg => writeRegister r reg value

def device : MmioDevice Registers := ⟨observe read32, write32⟩

end Driver.Hardware.PL061
