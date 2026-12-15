import Driver.Proofs.UsbBulk
import Driver.Subsystems.Usb.Serial

namespace Driver.Usb.Serial

open Driver.Usb.Bulk

theorem Transport.capacityBounds (t : Transport) :
    t.rxPacketSize.val ≤ t.rxCapacity ∧ t.rxCapacity ≤ 8192 := by
  unfold Transport.rxCapacity
  exact ⟨Nat.le_mul_of_pos_right _ t.rxPackets.property.1,
    Nat.mul_le_mul t.rxPacketSize.bounded t.rxPackets.property.2⟩

/-- Each loop iteration consumes a positive packet bounded by the remaining
    initialized bytes. When the prefix is skipped, its payload ends at or
    before the completion boundary. -/
theorem packetWindow (width : PacketSize) (skip actual offset : Nat) (more : offset < actual) :
    let packet := min width.val (actual - offset)
    offset < offset + packet ∧ offset + packet ≤ actual ∧
    (skip < packet → offset + skip < actual ∧ offset + skip + (packet - skip) ≤ actual) := by
  dsimp
  have := width.positive
  omega

theorem decodePackets_congr (width : PacketSize) {f g : Packet width.val → List UInt8}
    (same : ∀ packet, f packet = g packet) (bytes : List UInt8) :
    decodePackets width f bytes = decodePackets width g bytes := by
  rw [decodePackets.eq_1 width f bytes, decodePackets.eq_1 width g bytes]
  split
  · rfl
  · rw [same, decodePackets_congr width same (bytes.drop width.val)]
termination_by bytes.length
decreasing_by
  rw [List.length_drop]
  have := width.positive
  have := List.length_pos_iff.mpr ‹bytes ≠ []›
  omega

theorem decodePackets_length (width : PacketSize) (decode : Packet width.val → List UInt8)
    (bounded : ∀ packet, (decode packet).length ≤ packet.val.length) (bytes : List UInt8) :
    (decodePackets width decode bytes).length ≤ bytes.length := by
  rw [decodePackets]
  split
  · exact Nat.zero_le _
  · rw [List.length_append]
    have packetBound := bounded ⟨bytes.take width.val, by rw [List.length_take]; exact Nat.min_le_left ..⟩
    have restBound := decodePackets_length width decode bounded (bytes.drop width.val)
    simp only [List.length_take, List.length_drop] at packetBound restBound
    omega
termination_by bytes.length
decreasing_by
  rw [List.length_drop]
  have := width.positive
  have := List.length_pos_iff.mpr ‹bytes ≠ []›
  omega

/-- The receive path proposes each packet's specified payload in order. -/
theorem Decoder.receive_correct {spec : Device} (decoder : Decoder spec)
    (buffer : List UInt8) (actual : Nat) (initialized : actual ≤ buffer.length)
    (bounded : actual ≤ spec.transport.rxCapacity) :
    decoder.receive 0 actual buffer =
      decodePackets spec.transport.rxPacketSize spec.expected (buffer.take actual) := by
  simp only [Decoder.receive, Decoder.decode, initialized, bounded, and_self, if_true]
  exact decodePackets_congr _ decoder.correct _

theorem Decoder.receive_length {spec : Device} (decoder : Decoder spec)
    (status : Int) (actual : Nat) (buffer : List UInt8) :
    (decoder.receive status actual buffer).length ≤ actual := by
  unfold Decoder.receive
  split
  · have bounded := decodePackets_length spec.transport.rxPacketSize
      (fun packet => packet.val.drop decoder.skip.val)
      (fun packet => by simp) (buffer.take actual)
    exact Nat.le_trans bounded (by rw [List.length_take]; exact Nat.min_le_left ..)
  · exact Nat.zero_le _

theorem Decoder.receive_reject {spec : Device} (decoder : Decoder spec)
    (status : Int) (actual : Nat) (buffer : List UInt8)
    (invalid : status ≠ 0 ∨ buffer.length < actual ∨ spec.transport.rxCapacity < actual) :
    decoder.receive status actual buffer = [] := by
  have rejected : ¬(status = 0 ∧ actual ≤ buffer.length ∧ actual ≤ spec.transport.rxCapacity) := by
    omega
  simp [Decoder.receive, rejected]

end Driver.Usb.Serial
