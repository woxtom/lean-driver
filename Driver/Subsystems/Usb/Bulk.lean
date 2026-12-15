import Driver.Subsystems.Usb.Interface

namespace Driver.Usb.Bulk

/-- The exact device and active interface identity of a fixed bulk transport. -/
structure Match where
  device : Interface.DeviceId
  interface : Interface.ClassCode
  number : UInt8

def Match.interfaceMatch (id : Match) : Interface.Match :=
  { toClassCode := id.interface, device := some id.device, number := some id.number }

def validPacketSize (n : Nat) : Prop :=
  n = 8 ∨ n = 16 ∨ n = 32 ∨ n = 64 ∨ n = 512 ∨ n = 1024

instance (n : Nat) : Decidable (validPacketSize n) := by
  unfold validPacketSize
  infer_instance

abbrev PacketSize := { n : Nat // validPacketSize n }

theorem PacketSize.positive (size : PacketSize) : 0 < size.val := by
  have valid := size.property
  unfold validPacketSize at valid
  omega

theorem PacketSize.bounded (size : PacketSize) : size.val ≤ 1024 := by
  have valid := size.property
  unfold validPacketSize at valid
  omega

/-- Exact identity and bulk endpoint pair on the active alternate setting.
The two directions can use different addresses and maximum packet sizes. -/
structure Pair where
  id : Match
  rxEndpoint : Interface.EndpointNumber
  txEndpoint : Interface.EndpointNumber
  rxPacketSize : PacketSize
  txPacketSize : PacketSize

def Pair.rxAddress (t : Pair) : UInt8 := 0x80 + UInt8.ofNat t.rxEndpoint.val

def Pair.txAddress (t : Pair) : UInt8 := UInt8.ofNat t.txEndpoint.val

def acceptsEndpoint (address : UInt8) (size : PacketSize) (ep : Interface.Endpoint) : Bool :=
  decide (ep.address = address ∧ ep.attributes = 2 ∧ ep.maxPacketSize.toNat = size.val)

def Pair.acceptsPair (t : Pair) (rx tx : Interface.Endpoint) : Bool :=
  acceptsEndpoint t.rxAddress t.rxPacketSize rx && acceptsEndpoint t.txAddress t.txPacketSize tx

def Pair.acceptsEndpoints (t : Pair) : List Interface.Endpoint → Bool
  | [first, second] => t.acceptsPair first second || t.acceptsPair second first
  | _ => false

/-- One packet from a successful bulk-IN completion. The final packet may be short. -/
abbrev Packet (width : Nat) := { bytes : List UInt8 // bytes.length ≤ width }

end Driver.Usb.Bulk
