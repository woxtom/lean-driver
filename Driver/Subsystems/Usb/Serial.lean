import Driver.Subsystems.Usb.Bulk

namespace Driver.Usb.Serial

open Driver.Usb.Bulk

/-- The serial receive buffer holds an integral number of IN packets. -/
structure Transport extends Pair where
  rxPackets : { n : Nat // 0 < n ∧ n ≤ 8 }

def Transport.rxCapacity (t : Transport) : Nat := t.rxPacketSize.val * t.rxPackets.val

/-- A device supplies its receive payload semantics independently of the decoder. -/
structure Device where
  transport : Transport
  expected : Packet transport.rxPacketSize.val → List UInt8

/-- The only programmable transformation drops a fixed number of bytes from
    each packet. A packet ending at or inside the prefix delivers no bytes. -/
structure Decoder (spec : Device) where
  skip : { n : Nat // n < spec.transport.rxPacketSize.val }
  correct : ∀ packet, packet.val.drop skip.val = spec.expected packet

/-- Run a packet decoder over the packet boundaries in one completion. USB
    packs full packets consecutively, with at most one final short packet. -/
def decodePackets (width : PacketSize) (decode : Packet width.val → List UInt8)
    (bytes : List UInt8) : List UInt8 :=
  if empty : bytes = [] then []
  else
    decode ⟨bytes.take width.val, by rw [List.length_take]; exact Nat.min_le_left ..⟩ ++
      decodePackets width decode (bytes.drop width.val)
termination_by bytes.length
decreasing_by
  rw [List.length_drop]
  have := width.positive
  have := List.length_pos_iff.mpr empty
  omega

def Decoder.decode {spec : Device} (driver : Decoder spec) (bytes : List UInt8) : List UInt8 :=
  decodePackets spec.transport.rxPacketSize (fun packet => packet.val.drop driver.skip.val) bytes

/-- Bytes proposed to the TTY, before any flip-buffer capacity loss. Bytes beyond
    the USB completion's actual length are outside this receive operation. -/
def Decoder.receive {spec : Device} (driver : Decoder spec) (status : Int) (actual : Nat)
    (buffer : List UInt8) : List UInt8 :=
  if status = 0 ∧ actual ≤ buffer.length ∧ actual ≤ spec.transport.rxCapacity then
    driver.decode (buffer.take actual)
  else []

end Driver.Usb.Serial
