import Driver.Linux.Usb.Commands

namespace Driver.Tests.UsbInterruptCommands

open Driver.Usb
open Driver.Usb.Commands
open Driver.Usb.Interface

private def bulkOut : BulkEndpoint .out := ⟨⟨2, by decide⟩⟩
private def interruptOut : InterruptEndpoint .out := ⟨⟨4, by decide⟩⟩
private def interruptIn : InterruptEndpoint .in := ⟨⟨5, by decide⟩⟩

private def device : Device where
  id := { interfaceClass := 255, interfaceSubClass := 1, interfaceProtocol := 3,
          device := some ⟨0xfeed, 0x1234⟩ }
  responseWidth := ⟨3, by decide⟩
  expectedTrace := [
    .control 0x41 0x42 0x0123 .interfaceNumber 2 19 [0x11, 0x22],
    .bulk 0x02 4 280 [1, 2, 3, 4],
    .interrupt 0x04 1 1 [0x35],
    .interrupt 0x04 5 60000 [0x51, 0x52, 0x53, 0x54, 0x55],
    .interrupt 0x85 3 97 []]
  validResponse b := b 0 = 0x7e ∧ b 2 = 0x20

private def driver : CommandDriver device where
  profile := {
    setup := ⟨[
      .control ⟨.interfaceVendor, 0x42, 0x0123, ⟨19, by decide⟩⟩ ⟨[0x11, 0x22], by decide⟩,
      .bulk bulkOut ⟨280, by decide⟩ ⟨[1, 2, 3, 4], by decide⟩,
      .interrupt interruptOut ⟨1, by decide⟩ ⟨[0x35], by decide⟩,
      .interrupt interruptOut ⟨60000, by decide⟩ ⟨[0x51, 0x52, 0x53, 0x54, 0x55], by decide⟩
    ], by decide⟩
    response := .interrupt interruptIn ⟨97, by decide⟩ }
  traceCorrect := by decide
  checks := ⟨[⟨⟨0, by decide⟩, 0x7e⟩, ⟨⟨2, by decide⟩, 0x20⟩], by decide⟩
  responseCorrect := by
    intro b
    simp [checksPass, ByteCheck.accepts, device]

#guard driver.profile.capacity == 5
#guard driver.profile.consistentEndpoints
-- Opposite directions use independent addresses even with the same number.
#guard ({ driver.profile with response := .interrupt ⟨⟨2, by decide⟩⟩ ⟨97, by decide⟩ }
    : Commands.Profile device.responseWidth).consistentEndpoints
#guard interruptOut.accepts 5 ⟨0x04, 3, 5, 1⟩
#guard interruptOut.accepts 1 ⟨0x04, 3, 4, 1⟩
#guard interruptIn.accepts 3 ⟨0x85, 3, 3, 2⟩
#guard !(interruptOut.accepts 5 ⟨0x04, 3, 0x1804, 1⟩)
#guard !(interruptOut.accepts 0 ⟨0x04, 3, 0x1800, 1⟩)
#guard !(interruptOut.accepts 1 ⟨0x04, 3, 5, 0⟩)
#guard !(interruptIn.accepts 3 ⟨0x85, 2, 3, 1⟩)
#guard !(interruptIn.accepts 3 ⟨0x05, 3, 3, 1⟩)
#guard !(interruptIn.accepts 3 ⟨0x95, 3, 3, 1⟩)

private structure Transfer where
  status : { code : Int // code ≤ 0 }
  actual : Int

private def Transfer.complete (transfer : Transfer) (width : Nat) : Interface.Completion width :=
  Interface.Completion.ofBulk width transfer.status.val transfer.actual transfer.status.property

private structure Outcome where
  controlOut : Int := 2
  bulkOut : Transfer := ⟨⟨0, by decide⟩, 4⟩
  firstInterrupt : Transfer := ⟨⟨0, by decide⟩, 1⟩
  laterInterrupt : Transfer := ⟨⟨0, by decide⟩, 5⟩
  interruptIn : Transfer := ⟨⟨0, by decide⟩, 3⟩
  bytes : List UInt8 := [0x7e, 0x10, 0x20]

private def Outcome.output (outcome : Outcome) : Results := fun step =>
  match step.1 with
  | .control .. => Interface.Completion.ofControl _ outcome.controlOut
  | .bulk .. => outcome.bulkOut.complete _
  | .interrupt .. =>
    (if step.2 = 2 then outcome.firstInterrupt else outcome.laterInterrupt).complete _

private def Outcome.input (outcome : Outcome) : Reply device.responseWidth.val :=
  let completion := outcome.interruptIn.complete device.responseWidth.val
  ⟨completion, List.ofFn (fun (i : Fin completion.actualLength) =>
    outcome.bytes[i.val]?.getD 0), List.length_ofFn⟩

private def initializer (fields : List String) : String :=
  "{ " ++ ", ".intercalate fields ++ " }"

private def byteLiterals (bytes : List UInt8) : String :=
  initializer (bytes.map (wordLiteral ∘ UInt8.toNat))

private def Transfer.cLiteral (transfer : Transfer) : String :=
  initializer [toString transfer.status.val, toString transfer.actual]

private def hostCase (outcome : Outcome) : String :=
  let steps := (driver.attemptTrace outcome.output).length
  let (status, bytes) := match driver.execute outcome.output (fun () => outcome.input) with
    | .error status => (status, [0xa5, 0xa5, 0xa5])
    | .ok view => (Int.ofNat device.responseWidth.val, List.ofFn view)
  let raw := initializer [toString outcome.controlOut, outcome.bulkOut.cLiteral,
    outcome.firstInterrupt.cLiteral, outcome.laterInterrupt.cLiteral,
    outcome.interruptIn.cLiteral, byteLiterals outcome.bytes]
  indented s!"check((struct outcome){raw}, {steps}, {status}, (const u8[]){byteLiterals bytes});"

private def outcomes : List Outcome := [
  {},
  { controlOut := -32 },
  { controlOut := 1 },
  { controlOut := 3 },
  { bulkOut := ⟨⟨-110, by decide⟩, 2⟩ },
  { bulkOut := ⟨⟨0, by decide⟩, 3⟩ },
  { firstInterrupt := ⟨⟨-32, by decide⟩, 1⟩ },
  { firstInterrupt := ⟨⟨0, by decide⟩, 0⟩ },
  { firstInterrupt := ⟨⟨0, by decide⟩, -1⟩ },
  { firstInterrupt := ⟨⟨0, by decide⟩, 2⟩ },
  { laterInterrupt := ⟨⟨-110, by decide⟩, 3⟩ },
  { laterInterrupt := ⟨⟨0, by decide⟩, 4⟩ },
  { laterInterrupt := ⟨⟨-32, by decide⟩, 6⟩ },
  { interruptIn := ⟨⟨-110, by decide⟩, 2⟩ },
  { interruptIn := ⟨⟨0, by decide⟩, 0⟩ },
  { interruptIn := ⟨⟨0, by decide⟩, 2⟩ },
  { interruptIn := ⟨⟨0, by decide⟩, -1⟩ },
  { interruptIn := ⟨⟨0, by decide⟩, 4⟩ },
  { bytes := [1, 0x10, 0x20] },
  { bytes := [0x7e, 0x10, 1] },
  { bytes := [0x7e, 0x99, 0x20] }]

def cases : String :=
  Linux.Usb.emitCommandTransaction driver ++
  lines ["static void run_cases(void)", "{"] ++
  String.join (outcomes.map hostCase) ++
  line "}"

end Driver.Tests.UsbInterruptCommands
