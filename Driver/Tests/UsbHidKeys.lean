import Driver.Linux.Usb.HidKeys
import Driver.Proofs.UsbHidKeys

namespace Driver.Tests.UsbHidKeys

open Driver.Usb

/-- The same low word on unrelated usage pages must not collide. Also
exercise high unsigned page values and the top of the 32-bit range. -/
private def exampleDevice : HidKeys.Device where
  id := ⟨0xfeed, 0x9876⟩
  expected u :=
    if u = 0x00070004 then some .left
    else if u = 0x00090004 then some .right
    else if u = 0x000c00ea then some .volumeDown
    else if u = 0xffff0004 then some .side
    else if u = 0xffffffff then some .extra
    else none

private def driver : HidKeys.KeyDriver exampleDevice where
  mappings := [⟨⟨0x00070004, by decide⟩, .left⟩,
               ⟨⟨0x00090004, by decide⟩, .right⟩,
               ⟨⟨0x000c00ea, by decide⟩, .volumeDown⟩,
               ⟨HidKeys.usage 0xffff 4, .side⟩,
               ⟨⟨0xffffffff, by decide⟩, .extra⟩]
  correct := by intro usage; rfl

#guard driver.assign 0x00090004 {} [] == some .right
#guard driver.assign 0xffff0004 { variableValue := true } [.right] == some .side
#guard driver.assign 0xffffffff { variableValue := true, logicalMin := -1 } [] == none
#guard driver.assign 0xffffffff { isInput := false } [] == none
#guard driver.assign 0xffffffff {} [.extra] == none

private def checkCase (usage : Nat) (field : HidKeys.Field) (reserved : Option Input.Key) : String :=
  let key := fun (k : Option Input.Key) => k.map Linux.Input.keyName |>.getD "-1"
  let result := driver.assign usage field reserved.toList
  indented (s!"check_usage({wordLiteral usage}, {field.isInput}, {field.relative}, " ++
    s!"{field.variableValue}, {field.logicalMin}, {field.logicalMax}, {key reserved}, {key result});")

def cases : String :=
  let fields : List HidKeys.Field :=
    [{}, {isInput := false}, {relative := true}, {variableValue := true},
     {variableValue := true, logicalMin := -1}, {variableValue := true, logicalMax := 2},
     {logicalMax := 101}]
  Linux.Usb.emitHidKeyPolicy driver ++ lines ["static void run_cases(void)", "{"] ++
  String.join ([0, 4, 0x00070003, 0x00070004, 0x00090004, 0x000c0004, 0x000c00ea,
                0x000d003c, 0x000f0083, 0xffff0004, 0xffffffff].flatMap fun usage =>
    fields.flatMap fun f => [none, some .left, some .side, some .extra].map (checkCase usage f)) ++
  line "}"

end Driver.Tests.UsbHidKeys
