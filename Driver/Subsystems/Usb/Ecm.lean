import Driver.Core.Language
import Driver.Subsystems.Usb.Interface

namespace Driver.Usb.Ecm

/-- Ethernet frame size includes the 14-byte Ethernet header and excludes
the FCS. The default Ethernet MTU is 1500, the minimum IPv4 MTU is 68. -/
abbrev SegmentSize := { n : Nat // 82 ≤ n ∧ n ≤ 1514 }
abbrev EtherType := { n : Nat // 1536 ≤ n ∧ n ≤ 65535 }

/-- The active configuration must describe a two-interface CDC Ethernet
function. Only the selected data alternate setting may carry bulk traffic. -/
structure Transport where
  id : Interface.DeviceId
  control : UInt8
  data : UInt8
  distinct : control ≠ data := by decide
  activeAlt : { n : Nat // 1 ≤ n ∧ n ≤ 255 }
  rxEndpoint : Interface.EndpointNumber
  txEndpoint : Interface.EndpointNumber
  segment : SegmentSize

def Transport.matchControl (t : Transport) : Interface.Match where
  device := some t.id
  number := some t.control
  interfaceClass := 2
  interfaceSubClass := 6
  interfaceProtocol := 0

/-- Borrowed descriptors after parsing the CDC header, union and Ethernet
functional descriptors. The driver neither claims nor switches a sibling
itself. Both actions belong to the native CDC binder. -/
structure FunctionInfo where
  master : UInt8
  slave : UInt8
  segment : Nat
  macIndex : UInt8
  idleEndpoints : Nat
  activeAlt : Nat
  endpoints : List Interface.Endpoint

def Transport.endpointMatches (address : Nat) (ep : Interface.Endpoint) : Bool :=
  decide (ep.address.toNat = address ∧ ep.attributes = 2 ∧ ep.packetBytes > 0)

def Transport.pair (t : Transport) (rx tx : Interface.Endpoint) : Bool :=
  endpointMatches (128 + t.rxEndpoint.val) rx && endpointMatches t.txEndpoint.val tx

def Transport.accepts (t : Transport) (f : FunctionInfo) : Bool :=
  decide (f.master = t.control ∧ f.slave = t.data ∧ f.segment = t.segment.val ∧
    f.macIndex ≠ 0 ∧ f.idleEndpoints = 0 ∧ f.activeAlt = t.activeAlt.val) &&
    match f.endpoints with
    | [a, b] => t.pair a b || t.pair b a
    | _ => false

/-- The protocol field is the big-endian word at Ethernet offsets 12 and 13.
A policy sees only the header of a complete received or outgoing frame. -/
structure Device where
  transport : Transport
  expected : Nat → UInt16 → Bool

inductive Protocol where
  | any
  | only (tag : EtherType)

def Protocol.admits (protocol : UInt16) : Protocol → Bool
  | .any => true
  | .only tag => protocol.toNat == tag.val

/-- The expression has unsigned 32-bit locals 0 (length) and 1 (protocol).
The transport has already proved enough bytes for the header read. -/
def Protocol.expr (limit : SegmentSize) (policy : Protocol) : Expr :=
  let enough := Expr.bin .less (.imm 13) (.var 0)
  let fits := Expr.bin .less (.var 0) (.imm (limit.val + 1))
  let length := Expr.bin .bitAnd enough fits
  match policy with
  | .any => length
  | .only tag => .bin .bitAnd length (.bin .equal (.var 1) (.imm tag.val))

def Protocol.accepts (policy : Protocol) (limit : SegmentSize) (size : Nat)
    (protocol : UInt16) : Bool :=
  decide (14 ≤ size ∧ size ≤ limit.val) && policy.admits protocol

structure FrameDriver (spec : Device) where
  policy : Protocol
  correct : ∀ size protocol,
    policy.accepts spec.transport.segment size protocol = spec.expected size protocol

/-- Success preserves the complete original frame. Arbitrarily large and
short frames cannot reach a successful header parse. -/
def FrameDriver.forward {spec : Device} (driver : FrameDriver spec) (bytes : List UInt8) :
    Option (List UInt8) := do
  if bytes.length < 14 || bytes.length > spec.transport.segment.val then none
  else
    let hi ← bytes[12]?
    let lo ← bytes[13]?
    let tag := UInt16.ofNat (hi.toNat * 256 + lo.toNat)
    if driver.policy.accepts spec.transport.segment bytes.length tag then some bytes else none

end Driver.Usb.Ecm
