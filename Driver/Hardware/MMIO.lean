namespace Driver

/-- Hardware transactions use byte offsets. `none` means the model has no transition. -/
structure MmioDevice (State : Type) where
  /-- Read a word and return the hardware state after any read side effects. -/
  read32 : State → Nat → Option (Nat × State)
  /-- Write a word and return the resulting hardware state. -/
  write32 : State → Nat → Nat → Option State

def observe (read : State → Nat → Option Nat) (s : State) (offset : Nat) :
    Option (Nat × State) :=
  (read s offset).map fun value => (value, s)

end Driver
