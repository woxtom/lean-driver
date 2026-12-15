import Driver.Linux.Usb.Commands
import Driver.Proofs.UsbCommands

namespace Driver.Tests.UsbCommands

open Driver.Usb
open Driver.Usb.Commands
open Driver.Usb.Interface

private def timeout : TimeoutMs := ⟨1000, by decide⟩

/-- QEMU's boot keyboard, driven through its interface using endpoint zero. -/
def descriptor : Device where
  id := { interfaceClass := 3, interfaceSubClass := 1, interfaceProtocol := 1,
          device := some ⟨0x0627, 0x0001⟩ }
  responseWidth := ⟨18, by decide⟩
  expectedTrace := [.control 0x80 0x06 0x0100 (.fixed 0) 18 1000 []]
  validResponse b := b 0 = 18 ∧ b 1 = 1

def descriptorDriver : CommandDriver descriptor where
  profile := { response := .control ⟨.device 0, 0x06, 0x0100, timeout⟩ }
  traceCorrect := by decide
  checks := ⟨[⟨⟨0, by decide⟩, 18⟩, ⟨⟨1, by decide⟩, 1⟩], by decide⟩
  responseCorrect := by
    intro b
    simp [checksPass, ByteCheck.accepts, descriptor]

def descriptorName : DriverName := ⟨"lean-usb-descriptor", by decide⟩

def descriptorFixture : String := Linux.Usb.emitCommands descriptorName descriptorDriver

private def bulkOut : BulkEndpoint .out := ⟨⟨2, by decide⟩⟩
private def bulkIn : BulkEndpoint .in := ⟨⟨3, by decide⟩⟩

/-- Compile-only fixture for both outbound control forms and both bulk directions. -/
def bulk : Device where
  id := { interfaceClass := 255, interfaceSubClass := 1, interfaceProtocol := 2,
          device := some ⟨0xfeed, 0x4321⟩ }
  responseWidth := ⟨3, by decide⟩
  expectedTrace := [
    .control 0x21 0x10 0x3412 .interfaceNumber 0 1000 [],
    .control 0x41 0x42 0x0123 .interfaceNumber 2 1000 [0x11, 0x22],
    .bulk 0x02 4 1000 [1, 2, 3, 4],
    .bulk 0x83 3 1000 []]
  validResponse b := b 0 = 0x7e

def bulkDriver : CommandDriver bulk where
  profile := {
    setup := ⟨[.control ⟨.interfaceClass, 0x10, 0x3412, timeout⟩ ⟨[], by decide⟩,
      .control ⟨.interfaceVendor, 0x42, 0x0123, timeout⟩ ⟨[0x11, 0x22], by decide⟩,
      .bulk bulkOut timeout ⟨[1, 2, 3, 4], by decide⟩], by decide⟩
    response := .bulk bulkIn timeout }
  traceCorrect := by decide
  checks := ⟨[⟨⟨0, by decide⟩, 0x7e⟩], by decide⟩
  responseCorrect := by
    intro b
    simp [checksPass, ByteCheck.accepts, bulk]

def bulkFixture : String := Linux.Usb.emitCommands ⟨"lean-usb-bulk-fixture", by decide⟩ bulkDriver

#guard bulkOut.accepts ⟨0x02, 2, 64, 0⟩
#guard bulkIn.accepts ⟨0x83, 2, 64, 0⟩
#guard !(bulkIn.accepts ⟨0x03, 2, 64, 0⟩)
#guard !(bulkIn.accepts ⟨0xf3, 2, 64, 0⟩)
#guard !(bulkIn.accepts ⟨0x83, 3, 64, 0⟩)
#guard admitRead descriptor.responseWidth 0 18 true true == .transact
#guard admitRead descriptor.responseWidth 0 0 true true == .endOfFile
#guard admitRead descriptor.responseWidth 1 18 true true == .endOfFile
#guard admitRead descriptor.responseWidth 0 17 true true == .error (-22)
#guard admitRead descriptor.responseWidth 0 18 false true == .error (-16)
#guard admitRead descriptor.responseWidth 0 18 true false == .error (-19)

private def repeated : Output := .bulk bulkOut timeout ⟨[1], by decide⟩
private def repeatedResults : Results := fun (op, index) =>
  if index = 1 then Interface.Completion.ofControl op.width (-110)
  else Interface.Completion.ofControl op.width op.width

#guard runSetup repeatedResults [repeated, repeated, repeated].zipIdx == -110
#guard setupTrace repeatedResults [repeated, repeated, repeated].zipIdx ==
  [repeated.submission, repeated.submission]

private structure Outcome where
  noData : Int := 0
  controlOut : Int := 2
  bulkOutStatus : Int := 0
  bulkOutLength : Int := 4
  bulkInStatus : Int := 0
  bulkInLength : Int := 3
  data : List UInt8 := [0x7e, 0x10, 0x20]

private def bulkCompletion (width : Nat) (status actual : Int) : Interface.Completion width :=
  if valid : status ≤ 0 then Interface.Completion.ofBulk width status actual valid
  else Interface.Completion.ofBulk width (-75) 0 (by decide)

private def Outcome.output (outcome : Outcome) : Results := fun step =>
  match step.1 with
  | .control _ payload =>
    Interface.Completion.ofControl _
      (if payload.val.isEmpty then outcome.noData else outcome.controlOut)
  | .bulk .. | .interrupt .. => bulkCompletion _ outcome.bulkOutStatus outcome.bulkOutLength

private def Outcome.input (outcome : Outcome) : Reply bulk.responseWidth.val :=
  let completion := bulkCompletion bulk.responseWidth.val outcome.bulkInStatus outcome.bulkInLength
  ⟨completion, List.ofFn (fun (i : Fin completion.actualLength) =>
    outcome.data[i.val]?.getD 0), List.length_ofFn⟩

private def byteLiterals (bytes : List UInt8) : String :=
  "{ " ++ ", ".intercalate (bytes.map (wordLiteral ∘ UInt8.toNat)) ++ " }"

private def hostCase (outcome : Outcome) : String :=
  let steps := (bulkDriver.attemptTrace outcome.output).length
  let (status, bytes) := match bulkDriver.execute outcome.output (fun () => outcome.input) with
    | .error status => (status, [0xa5, 0xa5, 0xa5])
    | .ok view => (Int.ofNat bulk.responseWidth.val, List.ofFn view)
  let raw := [outcome.noData, outcome.controlOut, outcome.bulkOutStatus, outcome.bulkOutLength,
    outcome.bulkInStatus, outcome.bulkInLength].map toString
  indented ("check((struct outcome){ " ++ ", ".intercalate raw ++ ", " ++
    byteLiterals outcome.data ++ " }, " ++ s!"{steps}, {status}, (const u8[])" ++
    byteLiterals bytes ++ ");")

def cases : String :=
  Linux.Usb.emitCommandTransaction bulkDriver ++
  lines ["static void run_cases(void)", "{"] ++
  String.join ([{}, { noData := -32 }, { noData := 1 }, { controlOut := 1 }, { controlOut := 3 },
    { controlOut := -110 }, { bulkOutStatus := -32, bulkOutLength := 2 }, { bulkOutLength := 3 },
    { bulkOutLength := -1 }, { bulkInStatus := -110, bulkInLength := 2 }, { bulkInLength := 2 },
    { bulkInLength := 4 }, { bulkInLength := 0 }, { data := [1, 2, 3] }].map hostCase) ++
  line "}"

end Driver.Tests.UsbCommands
