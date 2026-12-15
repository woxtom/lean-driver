import Driver.Linux.Usb.Input
import Driver.Proofs.UsbMouse
import Driver.Proofs.AsyncRequest

namespace Driver.Tests.UsbInput

open Driver.Usb

/-- A different client with a single vendor-specific byte, no setup
transactions and a restricted VID/PID match. Compile only, never registered. -/
def buttons : InputDevice where
  stream := {
    id := { interfaceClass := 255, interfaceSubClass := 0, interfaceProtocol := 1,
            device := some ⟨0xfeed, 0x4567⟩, number := some 2 }
    endpoint := { minPacketBytes := ⟨1, by decide⟩, number := some ⟨3, by decide⟩ }
    capacity := ⟨1, by decide⟩ }
  expected b := [.key .volumeUp ((b (0 : Fin 1)).toNat.testBit 7),
                 .key .volumeDown ((b (0 : Fin 1)).toNat.testBit 3), .sync]

def decoder : InputDriver buttons where
  fields := [.key .volumeUp (0 : Fin 1) 7, .key .volumeDown (0 : Fin 1) 3]
  correct := by intro b; rfl

private def repeatedAxis : List (Input.Field 2) :=
  [.absolute16 .x 0 1 ⟨100, by decide⟩, .absolute16 .x 1 0 ⟨100, by decide⟩]

example : Input.Decoder 2 (Input.frame repeatedAxis) where
  fields := repeatedAxis
  correct _ := rfl

#guard !(decide ([Input.Field.absolute16 .x (0 : Fin 2) 1 ⟨100, by decide⟩,
  .absolute16 .x 1 0 ⟨1000, by decide⟩].Pairwise Input.Field.compatibleAbsoluteMaximum))

def fixture : String :=
  Linux.Usb.emitInput "lean-volume-buttons" decoder ++
  Linux.Usb.emitSynchronous "lean_read_register"
    (.control ⟨.in, .vendor, .interface, 1, 0, .interfaceNumber, 4, ⟨500, by decide⟩⟩) ++
  Linux.Usb.emitSynchronous "lean_bulk_in" (.bulk ⟨.in, ⟨64, by decide⟩, ⟨1000, by decide⟩⟩) ++
  Linux.Usb.emitSynchronous "lean_bulk_out" (.bulk ⟨.out, ⟨64, by decide⟩, ⟨1000, by decide⟩⟩)

private def mouse := Hardware.UsbMouse.stream

-- Endpoint selection skips zero, OUT, bulk, malformed and undersized descriptors.
#guard mouse.endpoint.select [⟨0x80, 3, 8, 1⟩, ⟨1, 3, 8, 1⟩, ⟨0x81, 2, 8, 1⟩,
    ⟨0x82, 3, 8, 0⟩, ⟨0x83, 3, 2, 1⟩] == none
#guard mouse.endpoint.select [⟨0x81, 2, 8, 1⟩, ⟨0x82, 3, 3, 1⟩] == some ⟨0x82, 3, 3, 1⟩
#guard !(buttons.stream.id.accepts 0 ⟨0xfeed, 0x4568⟩ ⟨255, 0, 1⟩ 2)
#guard !(buttons.stream.id.accepts 0 ⟨0xfeed, 0x4567⟩ ⟨255, 0, 1⟩ 1)
#guard buttons.stream.id.accepts 255 ⟨0xfeed, 0x4567⟩ ⟨255, 0, 1⟩ 2
#guard !(mouse.id.accepts 255 ⟨1, 2⟩ ⟨3, 1, 2⟩ 0)
#guard buttons.stream.endpoint.select [⟨0x81, 3, 8, 1⟩, ⟨0x83, 3, 8, 1⟩] ==
  some ⟨0x83, 3, 8, 1⟩
#guard (Interface.Completion.ofControl 8 3).short
#guard (Interface.Completion.ofBulk 8 (-32) 4 (by decide)).actualLength == 4
#guard (Interface.Completion.ofBulk 8 0 9 (by decide)).status == -75

-- Disconnect wins while an interrupt callback is waiting for the gate.
open AsyncRequest in
#guard (State.initial.schedule [
  (.sleepable, .openRequest true), (.atomic, .beginCompletion .deliverAndResubmit),
  (.sleepable, .disconnect), (.atomic, .finishCompletion true),
  (.atomic, .returnCallback), (.sleepable, .drain), (.sleepable, .release)]) ==
  some ([.initialSubmit true, .none, .none, .completion false none, .none, .drained, .released],
        { phase := .released })
open AsyncRequest in
#guard (State.initial.schedule [
  (.sleepable, .openRequest true), (.atomic, .beginCompletion .stop),
  (.atomic, .finishCompletion false), (.sleepable, .disconnect), (.sleepable, .drain)]).isNone

private def eventLiteral : Input.Event → String
  | .key key down => "{ EV_KEY, " ++ Linux.Input.keyName key ++ ", " ++ toString (bit down) ++ " }"
  | .relative axis value => "{ EV_REL, " ++ Linux.Input.axisName axis ++ ", " ++ toString value ++ " }"
  | .absolute axis value => "{ EV_ABS, " ++ Linux.Input.absoluteName axis ++ ", " ++ toString value ++ " }"
  | .sync => "{ EV_SYN, SYN_REPORT, 0 }"

private def test (status : Int) (data : List UInt8) : String :=
  let expected := InputDriver.events (d := Hardware.UsbMouse.spec) UsbMouse.driver status data
  let retry := (mouse.decision status data.length).resubmits
  let payload := ", ".intercalate ((if data.isEmpty then [0] else data).map (toString ∘ UInt8.toNat))
  let events := ", ".intercalate ((if expected.isEmpty then [Input.Event.sync] else expected).map eventLiteral)
  indented ("check(" ++ toString status ++ ", (const u8[]){ " ++ payload ++ " }, " ++
    toString data.length ++ ", " ++ toString retry ++ ", (const struct observed[]){ " ++
    events ++ " }, " ++ toString expected.length ++ ");")

def cases : String :=
  Linux.Usb.emitPolicy mouse ++ Linux.Input.emitReport UsbMouse.driver ++
  lines ["static void run_cases(void)", "{"] ++
  String.join ([[], [7], [7, 1], [0, 0, 0], [5, 128, 127], [2, 255, 1],
    [255, 42, 129, 1, 2, 3, 4, 5], List.replicate 9 7].map (test 0)) ++
  String.join ([-2, -104, -108, -32, -71, -110].map (fun status => test status [7, 99, 111])) ++
  line "}"

end Driver.Tests.UsbInput
