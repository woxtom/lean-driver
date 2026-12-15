import Driver.Core.Language
import Driver.Subsystems.Input
import Driver.Subsystems.Usb.Interface

namespace Driver.Usb.HidKeys

/-- HID core supplies a 32-bit extended usage, with a page in the high word
and an ID in the low word. Reserve zero and keyboard error usages. Avoid
digitizer and PID pages with special handling in the native event path. -/
abbrev Usage := { n : Nat // n < 4294967296 ∧ n % 65536 ≠ 0 ∧
  ((n / 65536 = 7 ∧ n % 65536 ≥ 4) ∨ n / 65536 = 9 ∨ n / 65536 = 12 ∨ 0xff00 ≤ n / 65536) }

/-- Construct the extended usage without wrapping either half. -/
def usage (page id : Nat)
    (pageOK : page = 7 ∨ page = 9 ∨ page = 12 ∨ (0xff00 ≤ page ∧ page ≤ 0xffff) := by decide)
    (idOK : 1 ≤ id ∧ id ≤ 0xffff ∧ (page = 7 → 4 ≤ id) := by decide) : Usage :=
  ⟨page * 65536 + id, by
    have hi : (page * 65536 + id) / 65536 = page := by omega
    have lo : (page * 65536 + id) % 65536 = id := by omega
    rw [hi, lo]
    omega⟩

structure Mapping where
  usage : Usage
  key : Input.Key
  deriving DecidableEq

/-- The model applies to one generic HID interface in a single-interface
configuration. Native HID parses the descriptor. The supplied function
assigns a Linux key or suppresses the usage. -/
structure Device where
  id : Interface.DeviceId
  number : UInt8 := 0
  expected : Nat → Option Input.Key

def lookup (usage : Nat) : List Mapping → Option Input.Key
  | [] => none
  | m :: ms => if usage = m.usage.val then some m.key else lookup usage ms

/-- The table is one-to-one, so no two declared usages compete for a
single Linux key bit. The binder checks that all keys were registered. -/
structure KeyDriver (model : Device) where
  mappings : List Mapping
  correct : ∀ usage, lookup usage mappings = model.expected usage
  bounded : 1 ≤ mappings.length ∧ mappings.length ≤ 7 := by decide
  uniqueUsages : (mappings.map Mapping.usage).Nodup := by decide
  uniqueKeys : (mappings.map Mapping.key).Nodup := by decide

/-- HID Input has already filtered constant and empty fields. For an
array, Linux turns selected values into individual key transitions.
A variable control must itself be binary. -/
structure Field where
  isInput : Bool := true
  relative : Bool := false
  variableValue : Bool := false
  logicalMin : Int := 0
  logicalMax : Int := 1

def Field.eligible (field : Field) : Bool :=
  field.isInput && !field.relative &&
    (!field.variableValue || (field.logicalMin == 0 && field.logicalMax == 1))

def KeyDriver.assign {model : Device} (driver : KeyDriver model) (usage : Nat)
    (field : Field) (reserved : List Input.Key) : Option Input.Key := do
  if field.eligible then
    let key ← lookup usage driver.mappings
    if key ∈ reserved then none else some key
  else none

def Mapping.test (m : Mapping) : Expr := .bin .equal (.var 0) (.imm m.usage.val)

end Driver.Usb.HidKeys
