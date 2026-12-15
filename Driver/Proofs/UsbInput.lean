import Driver.Proofs.AsyncRequest
import Driver.Proofs.Input
import Driver.Subsystems.Usb.Interrupt

namespace Driver.Usb

open AsyncRequest

/-- Link the client-visible delivery effect of a completion to the actual
bytes used by the decoder. The initialized prefix is long enough for every
field and the lowered expressions produce exactly the specified events. -/
theorem InputDriver.delivered {d : InputDevice} (driver : InputDriver d)
    (bytes : List UInt8) (status : Int) {s next : State} {submitted : Bool}
    {resubmit : Option Bool}
    (pending : s.request = .completing (d.stream.decision status bytes.length))
    (finish : s.step .atomic (.finishCompletion submitted) =
      some (.completion true resubmit, next)) :
    s.phase = .opened ∧ status = 0 ∧ bytes.length ≤ d.stream.capacity.val ∧
    ∃ view, ByteView.fromList d.stream.width bytes = some view ∧
      (driver.fields.mapM (Input.loweredEvent view)).map (· ++ [.sync]) =
        some (d.expected view) ∧
      InputDriver.events (d := d) driver status bytes = d.expected view := by
  obtain ⟨opened, ok, fits, bounded⟩ := State.finishUsbPacket pending finish
  have deliver : (d.stream.decision status bytes.length).delivers = true :=
    (usbInterruptDelivers _ _ _ _).mpr ⟨ok, fits, bounded⟩
  let view : ByteView d.stream.width :=
    fun i => bytes[i.val]'(Nat.lt_of_lt_of_le i.isLt fits)
  have read : ByteView.fromList d.stream.width bytes = some view := by
    simp [ByteView.fromList, fits, view]
  exact ⟨opened, ok, bounded, view, read, Input.loweredFrame driver view,
    by simp [InputDriver.events, deliver, read, driver.correct]⟩

theorem InputDriver.reject {d : InputDevice} (driver : InputDriver d)
    (status : Int) (bytes : List UInt8)
    (bad : status ≠ 0 ∨ bytes.length < d.stream.width ∨ d.stream.capacity.val < bytes.length) :
    InputDriver.events (d := d) driver status bytes = [] := by
  have drop : (d.stream.decision status bytes.length).delivers ≠ true := by
    rw [ne_eq, InterruptStream.decision, usbInterruptDelivers]
    omega
  simp [InputDriver.events, drop]

end Driver.Usb
