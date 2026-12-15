import Driver.Linux.Usb.Ecm
import Driver.Proofs.UsbEcm

namespace Driver.Tests.UsbEcm

open Driver.Usb

/-- Different numbers from the QEMU function. Endpoint addresses need not
be consecutive or have the same low nibble in the two directions. -/
private def transport : Ecm.Transport where
  id := ⟨0xbeef, 0xdead⟩
  control := 3
  data := 5
  activeAlt := ⟨4, by decide⟩
  rxEndpoint := ⟨7, by decide⟩
  txEndpoint := ⟨1, by decide⟩
  segment := ⟨1514, by decide⟩

private def input : Interface.Endpoint := ⟨0x87, 2, 512, 0⟩
private def output : Interface.Endpoint := ⟨0x01, 2, 64, 0⟩
private def valid : Ecm.FunctionInfo := ⟨3, 5, 1514, 2, 0, 4, [input, output]⟩
private def spec : Ecm.Device := ⟨transport, fun size tag =>
  decide (14 ≤ size ∧ size ≤ 1514) && tag.toNat == 0x88b5⟩
private def driver : Ecm.FrameDriver spec := ⟨.only ⟨0x88b5, by decide⟩, by intros; rfl⟩

private def anySpec : Ecm.Device :=
  ⟨{ transport with segment := ⟨82, by decide⟩ }, fun size _ => decide (14 ≤ size ∧ size ≤ 82)⟩

private def anyDriver : Ecm.FrameDriver anySpec := ⟨.any, by
  intro size protocol
  exact Bool.and_true _⟩

#guard transport.accepts valid
#guard transport.accepts {valid with endpoints := [output, input]}
#guard !transport.accepts {valid with slave := valid.master}
#guard !transport.accepts {valid with endpoints := [input, input]}
#guard !transport.accepts {valid with idleEndpoints := 1}

private def functionCase (f : Ecm.FunctionInfo) : String :=
  let ep (i : Nat) :=
    let e := f.endpoints[i]?.getD ⟨0, 0, 0, 0⟩
    "{ " ++ s!"{e.address}, {e.attributes}, {e.maxPacketSize}" ++ " }"
  indented (s!"check_bind({f.master}, {f.slave}, {f.segment}, {f.macIndex}, {f.idleEndpoints}, " ++
    s!"{f.activeAlt}, {f.endpoints.length}, (struct ep_desc){ep 0}, (struct ep_desc){ep 1}, " ++
    s!"{transport.accepts f});")

private def frameCase (size : Nat) (protocol : UInt16) : String :=
  let frame := (List.replicate 12 0 ++ [UInt8.ofNat (protocol.toNat / 256), protocol.toUInt8] ++
    List.replicate size 42).take size
  indented s!"check_frame({size}, {protocol}, {(driver.forward frame).isSome}, {(anyDriver.forward frame).isSome});"

def cases : String :=
  Linux.Usb.emitEcmPolicy driver ++ Linux.Usb.emitEcmProbe transport ++
  lines ["#undef LEAN_ECM_SEGMENT", "#define lean_ecm_accept any_accept",
    "#define lean_ecm_frame any_frame", "#define lean_ecm_rx any_rx", "#define lean_ecm_tx any_tx"] ++
  Linux.Usb.emitEcmPolicy anyDriver ++
  lines ["#undef lean_ecm_accept", "#undef lean_ecm_frame", "#undef lean_ecm_rx", "#undef lean_ecm_tx",
    "static void run_cases(void)", "{"] ++
  String.join ([valid, {valid with master := 7}, {valid with slave := 3}, {valid with macIndex := 0},
    {valid with segment := 1500}, {valid with idleEndpoints := 1}, {valid with activeAlt := 2}].map functionCase) ++
  String.join ([[], [input], [output, input], [input, input], [input, output, input],
    [output, output], [{input with address := 7}, output], [input, {output with address := 0x81}],
    [{input with attributes := 3}, output], [input, {output with attributes := 0x12}],
    [{input with maxPacketSize := 0}, output], [input, {output with maxPacketSize := 0x800}]].map
    (fun eps => functionCase {valid with endpoints := eps})) ++
  String.join ([0, 1, 12, 13, 14, 15, 64, 82, 83, 1513, 1514, 1515].flatMap fun size =>
    [0, 1500, 0x0800, 0x88b5, 0xb588, 0xffff].map (frameCase size)) ++ line "}"

end Driver.Tests.UsbEcm
