import Driver.Subsystems.Usb.Interface
import Driver.Subsystems.Input
import Driver.Subsystems.AsyncRequest

namespace Driver.Usb

/-- A setup request may configure this interface's protocol. Changing the
device configuration or alternate setting would invalidate the borrowed
endpoint selected by the transport. -/
def protocolSetup (r : Interface.ControlOutNoData) : Bool :=
  r.val.requestKind != .standard && r.val.recipient == .interface &&
    r.val.index == .interfaceNumber

/-- A USB interface with one interrupt-IN stream. Setup requests execute
before the first URB submission and replay after a device reset. -/
structure InterruptStream where
  id : Interface.Match
  endpoint : Interface.InterruptIn
  capacity : { n : Nat // endpoint.minPacketBytes.val ≤ n ∧ n ≤ 2047 }
  setup : List Interface.ControlOutNoData := []
  setupSafe : setup.all protocolSetup = true := by decide

def InterruptStream.width (s : InterruptStream) : Nat := s.endpoint.minPacketBytes.val

def InterruptStream.decision (s : InterruptStream) (status : Int) (actual : Nat) :=
  AsyncRequest.usbInterruptDecision status actual s.width s.capacity.val

/-- A USB transport and a client protocol. The input ABI must be able to
decode even the shortest accepted packet. -/
structure InputDevice where
  stream : InterruptStream
  expected : ByteView stream.width → List Input.Event

abbrev InputDriver (d : InputDevice) := Input.Decoder d.stream.width d.expected

def InputDriver.events {d : InputDevice} (driver : InputDriver d) (status : Int)
    (bytes : List UInt8) : List Input.Event :=
  if (d.stream.decision status bytes.length).delivers then
    match ByteView.fromList d.stream.width bytes with
    | some view => Input.frame driver.fields view
    | none => []
  else []

end Driver.Usb
