import Driver.Linux.Usb.Serial
import Driver.Proofs.UsbSerial

namespace Driver.Tests.UsbSerial

open Driver.Usb

/-- A second set of endpoint addresses and distinct IN and OUT packet sizes. -/
def device : Serial.Device where
  transport := {
    id := ⟨⟨0xfeed, 0x4321⟩, ⟨0xff, 2, 1⟩, 3⟩
    rxEndpoint := ⟨3, by decide⟩
    txEndpoint := ⟨4, by decide⟩
    rxPacketSize := ⟨8, by decide⟩
    txPacketSize := ⟨16, by decide⟩
    rxPackets := ⟨4, by decide⟩ }
  expected packet := match packet.val with
    | _ :: _ :: payload => payload
    | _ => []

def decoder : Serial.Decoder device where
  skip := ⟨2, by decide⟩
  correct := by
    intro ⟨bytes, _⟩
    cases bytes with
    | nil => rfl
    | cons _ rest => cases rest <;> rfl

private def inEndpoint : Interface.Endpoint := ⟨0x83, 2, 8, 0⟩
private def outEndpoint : Interface.Endpoint := ⟨0x04, 2, 16, 0⟩

#guard device.transport.acceptsEndpoints [inEndpoint, outEndpoint]
#guard device.transport.acceptsEndpoints [outEndpoint, inEndpoint]
#guard !(device.transport.acceptsEndpoints [{ inEndpoint with maxPacketSize := 0x0808 }, outEndpoint])
#guard decoder.receive 0 11 [240, 241, 1, 2, 3, 4, 5, 6, 242, 243, 7, 8] == [1, 2, 3, 4, 5, 6, 7]
#guard decoder.receive 0 2 [240, 241, 1] == []
#guard decoder.receive (-32) 3 [240, 241, 1] == []

private def byteArray (bytes : List UInt8) : String :=
  let initializers := ", ".intercalate ((if bytes.isEmpty then [0] else bytes).map (toString ∘ UInt8.toNat))
  "(const u8[]){ " ++ initializers ++ " }"

private def receiveCase (status : Int) (actual : Nat) (bytes : List UInt8) : String :=
  let payload := decoder.receive status actual bytes
  indented s!"check_receive({status}, {actual}, {byteArray bytes}, {bytes.length}, {byteArray payload}, {payload.length});"

private def endpointLiteral (ep : Interface.Endpoint) : String :=
  "{ " ++ ", ".intercalate (List.map toString [ep.address.toNat, ep.attributes.toNat,
    ep.maxPacketSize.toNat]) ++ " }"

private def probeCase (id : Bulk.Match) (endpoints : List Interface.Endpoint) : String :=
  let transport := device.transport
  let accepted := transport.id.interfaceMatch.accepts 0 id.device id.interface id.number &&
    transport.acceptsEndpoints endpoints
  let fields := ", ".intercalate (List.map toString [id.device.vendor.toNat, id.device.product.toNat,
    id.interface.interfaceClass.toNat, id.interface.interfaceSubClass.toNat,
    id.interface.interfaceProtocol.toNat, id.number.toNat])
  let descriptors := if endpoints.isEmpty then "NULL" else
    "(const struct usb_endpoint_descriptor[]){ " ++ ", ".intercalate (endpoints.map endpointLiteral) ++ " }"
  indented s!"check_probe({fields}, {descriptors}, {endpoints.length}, {accepted});"

def cases : String :=
  let id := device.transport.id
  let valid := [inEndpoint, outEndpoint]
  let payload := (List.range 33).map UInt8.ofNat
  Linux.Usb.emitSerialProbe device.transport ++ Linux.Usb.emitSerialReceive decoder ++
  lines ["static void run_cases(void)", "{"] ++
  String.join ((List.range 34).map (fun actual => receiveCase 0 actual payload)) ++
  receiveCase 0 9 (payload.take 8) ++ receiveCase (-32) 11 payload ++
  receiveCase (-108) 32 payload ++ receiveCase 0 0 [] ++
  String.join ([valid, valid.reverse, [], [inEndpoint], valid ++ [outEndpoint],
    [inEndpoint, inEndpoint], [outEndpoint, outEndpoint],
    [{ inEndpoint with address := 0x80 }, outEndpoint],
    [{ inEndpoint with address := 0x81 }, outEndpoint],
    [{ inEndpoint with address := 0x93 }, outEndpoint],
    [inEndpoint, { outEndpoint with address := 0 }],
    [inEndpoint, { outEndpoint with address := 0x84 }],
    [{ inEndpoint with attributes := 3 }, outEndpoint],
    [{ inEndpoint with attributes := 0x12 }, outEndpoint],
    [{ inEndpoint with maxPacketSize := 0 }, outEndpoint],
    [{ inEndpoint with maxPacketSize := 0x0808 }, outEndpoint],
    [inEndpoint, { outEndpoint with maxPacketSize := 8 }]].map (probeCase id)) ++
  String.join ([{ id with device.vendor := 7 }, { id with device.product := 7 },
    { id with interface.interfaceClass := 7 }, { id with interface.interfaceSubClass := 7 },
    { id with interface.interfaceProtocol := 7 }, { id with number := 7 }].map (probeCase · valid)) ++
  line "}"

end Driver.Tests.UsbSerial
