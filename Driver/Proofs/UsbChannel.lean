import Driver.Proofs.UsbBulkQueue
import Driver.Subsystems.Usb.Channel
import Driver.Proofs.UsbBulk

namespace Driver.Usb.Channel

theorem Device.queueSafe (spec : Device) {schedule effects} {final : BulkQueue.State}
    (ok : spec.initialQueue.schedule schedule = some (effects, final)) : final.Safe :=
  BulkQueue.State.scheduleSafe (BulkQueue.State.initialSafe spec.depth.val) ok

theorem Device.queueBounded (spec : Device) {schedule effects} {final : BulkQueue.State}
    (ok : spec.initialQueue.schedule schedule = some (effects, final)) :
    final.depth = spec.depth.val ∧ final.active.length ≤ spec.depth.val :=
  BulkQueue.State.scheduleCapacity (BulkQueue.State.initialSafe spec.depth.val).bounded ok

theorem PacketDriver.limits {spec : Device} (driver : PacketDriver spec) :
    0 < driver.rxLimit ∧ driver.rxLimit ≤ 1024 ∧
    0 < driver.txLimit ∧ driver.txLimit ≤ 1024 := by
  unfold rxLimit txLimit
  have := driver.skip.property
  have := driver.headerFits
  have := spec.transport.rxPacketSize.bounded
  have := spec.transport.txPacketSize.bounded
  omega

theorem PacketDriver.writePacket {spec : Device} (driver : PacketDriver spec)
    {bytes wire : List UInt8} (ok : driver.outgoing bytes = some wire) :
    wire = spec.expectedOut bytes ∧ wire.length ≤ spec.transport.txPacketSize.val ∧
      0 < bytes.length ∧ wire.drop driver.header.length = bytes := by
  unfold outgoing at ok
  split at ok
  · rename_i valid
    have := driver.headerFits
    unfold txLimit at valid
    cases ok
    refine ⟨driver.sendCorrect bytes, ?_, valid.1, List.drop_left⟩
    rw [List.length_append]
    omega
  · contradiction

theorem PacketDriver.readPacket {spec : Device} (driver : PacketDriver spec)
    {status : Int} {actual : Nat} {buffer bytes : List UInt8}
    (ok : driver.incoming status actual buffer = some bytes) :
    status = 0 ∧ actual ≤ buffer.length ∧ 0 < bytes.length ∧ bytes.length ≤ driver.rxLimit ∧
      ∃ packet : Bulk.Packet spec.transport.rxPacketSize.val,
        packet.val = buffer.take actual ∧ bytes = spec.expectedIn packet := by
  unfold incoming at ok
  split at ok
  · rename_i valid
    obtain ⟨statusOK, initialized, fits, enough⟩ := valid
    have count : (buffer.take actual).length = actual := by
      rw [List.length_take, Nat.min_eq_left initialized]
    let packet : Bulk.Packet spec.transport.rxPacketSize.val := ⟨buffer.take actual, by rw [count]; exact fits⟩
    cases ok
    refine ⟨statusOK, initialized, ?_, ?_, packet, rfl, driver.receiveCorrect packet⟩
    · rw [List.length_drop, count]
      omega
    · rw [List.length_drop, count]
      unfold rxLimit
      omega
  · contradiction

/-- Device removal dominates even a simultaneous successful completion.
Positive results require a signaled waiter and bounded, successful I/O. -/
theorem transferSuccess {dead write : Bool} {wait status : Int} {actual requested : Nat}
    (ok : 0 ≤ transferResult dead wait status actual requested write) :
    dead = false ∧ 0 < wait ∧ status = 0 ∧ actual ≤ requested ∧
    (write = true → actual = requested) ∧
    transferResult dead wait status actual requested write = Int.ofNat actual := by
  unfold transferResult at *
  repeat
    split at ok <;> try omega
  rename_i live uninterrupted signaled noError nonpos bounded good
  refine ⟨by simp_all, by omega, by omega, by omega, by simpa using good, ?_⟩
  rw [if_neg live, if_neg uninterrupted, if_neg signaled, if_neg noError, if_neg nonpos,
      if_neg bounded, if_neg good]

end Driver.Usb.Channel
