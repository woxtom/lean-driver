import Driver.Subsystems.Usb.BulkQueue
import Driver.Subsystems.Usb.Bulk
import Driver.Subsystems.Usb.Name

namespace Driver.Usb.Channel

/-- Linux 7.1.8 formats the class name plus a decimal minor in a 20-byte
array. Reserve three digits and the terminating NUL. -/
abbrev NodeStem := { s : String // validDriverName s = true ∧ s.length ≤ 16 }
abbrev Depth := { n : Nat // 1 ≤ n ∧ n ≤ 16 }
abbrev Timeout := { ms : Nat // 1 ≤ ms ∧ ms ≤ 60000 }

structure Device where
  transport : Bulk.Pair
  node : NodeStem
  depth : Depth
  timeout : Timeout
  expectedIn : Bulk.Packet transport.rxPacketSize.val → List UInt8
  expectedOut : List UInt8 → List UInt8

/-- Every open file on this binding shares the declared capacity. -/
def Device.initialQueue (spec : Device) : BulkQueue.State :=
  BulkQueue.State.initial spec.depth.val

/-- Each operation transfers at most one packet. IN drops a fixed number
of status bytes. OUT prepends a fixed header to a nonempty payload. -/
structure PacketDriver (spec : Device) where
  skip : { n : Nat // n < spec.transport.rxPacketSize.val }
  header : List UInt8 := []
  headerFits : header.length < spec.transport.txPacketSize.val := by decide
  receiveCorrect : ∀ packet, packet.val.drop skip.val = spec.expectedIn packet
  sendCorrect : ∀ bytes, header ++ bytes = spec.expectedOut bytes

def PacketDriver.rxLimit {spec : Device} (driver : PacketDriver spec) :=
  spec.transport.rxPacketSize.val - driver.skip.val

def PacketDriver.txLimit {spec : Device} (driver : PacketDriver spec) :=
  spec.transport.txPacketSize.val - driver.header.length

/-- A zero-byte write succeeds without submitting a request. -/
def PacketDriver.outgoing {spec : Device} (driver : PacketDriver spec) (bytes : List UInt8) :
    Option (List UInt8) :=
  if 0 < bytes.length ∧ bytes.length ≤ driver.txLimit then some (driver.header ++ bytes)
  else none

/-- Status and actual length are read after synchronously draining the URB.
Only a successful read with a nonempty payload may reach the user copy. -/
def PacketDriver.incoming {spec : Device} (driver : PacketDriver spec)
    (status : Int) (actual : Nat) (buffer : List UInt8) : Option (List UInt8) :=
  if status = 0 ∧ actual ≤ buffer.length ∧ actual ≤ spec.transport.rxPacketSize.val ∧
      driver.skip.val < actual
  then some ((buffer.take actual).drop driver.skip.val)
  else none

/-- Conditions common to both directions. A signal after submit is reported
as EINTR, so an interrupted non-idempotent write is never auto-restarted. -/
def transferResult (dead : Bool) (wait : Int) (status : Int) (actual requested : Nat)
    (write : Bool) : Int :=
  if dead then -19
  else if wait < 0 then -4
  else if wait = 0 then -110
  else if status < 0 then status
  else if 0 < status then -5
  else if requested < actual then -75
  else if write && actual != requested then -5
  else Int.ofNat actual

end Driver.Usb.Channel
