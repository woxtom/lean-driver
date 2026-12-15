import Driver.Subsystems.AsyncRequest

namespace Driver.Usb.Interface

structure DeviceId where
  vendor : UInt16
  product : UInt16
  deriving DecidableEq, Repr

structure ClassCode where
  interfaceClass : UInt8
  interfaceSubClass : UInt8
  interfaceProtocol : UInt8
  deriving DecidableEq, Repr

/-- Match the active alternate setting's class triplet, optionally restricting
the device and the interface number within a composite device. -/
structure Match extends ClassCode where
  device : Option DeviceId := none
  number : Option UInt8 := none
  deriving DecidableEq, Repr

/-- Linux requires a vendor match before matching interfaces on a device with
    vendor-specific device class. -/
def Match.accepts (spec : Match) (deviceClass : UInt8) (id : DeviceId) (code : ClassCode)
    (number : UInt8) : Bool :=
  spec.toClassCode == code && (spec.number.all (· == number) &&
    match spec.device with
    | none => deviceClass != 0xff
    | some required => required == id)

theorem Match.acceptsClassCode {spec : Match} {deviceClass number : UInt8} {id : DeviceId} {code : ClassCode}
    (accepted : spec.accepts deviceClass id code number = true) : spec.toClassCode = code :=
  beq_iff_eq.mp (Bool.and_eq_true_iff.mp accepted).1

theorem Match.acceptsNumber {spec : Match} {deviceClass number required : UInt8} {id : DeviceId}
    {code : ClassCode} (selected : spec.number = some required)
    (accepted : spec.accepts deviceClass id code number = true) : required = number := by
  have ok := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp accepted).2).1
  simpa [selected] using ok

inductive Direction where
  | out | in
  deriving DecidableEq, Repr

def Direction.requestBit : Direction → UInt8
  | .out => 0x00
  | .in => 0x80

/-- Host-order fields from a descriptor on the current alternate setting. -/
structure Endpoint where
  address : UInt8
  attributes : UInt8
  maxPacketSize : UInt16
  interval : UInt8
  deriving DecidableEq, Repr

def Endpoint.number (ep : Endpoint) : UInt8 := ep.address &&& 0x0f
def Endpoint.transferType (ep : Endpoint) : UInt8 := ep.attributes &&& 0x03
def Endpoint.direction (ep : Endpoint) : Direction :=
  if ep.address &&& 0x80 = 0 then .out else .in

/-- Size of an individual packet. The additional high-speed transactions encoded
    in `wMaxPacketSize` do not increase the individual packet size. -/
def Endpoint.packetBytes (ep : Endpoint) : Nat := (ep.maxPacketSize &&& 0x07ff).toNat

abbrev EndpointNumber := { n : Nat // 1 ≤ n ∧ n ≤ 15 }

structure InterruptIn where
  minPacketBytes : { n : Nat // 0 < n ∧ n ≤ 2047 }
  number : Option EndpointNumber := none
  deriving DecidableEq, Repr

def InterruptIn.accepts (spec : InterruptIn) (ep : Endpoint) : Bool :=
  decide (ep.number ≠ 0 ∧ ep.transferType = 3 ∧ ep.direction = .in ∧ ep.interval ≠ 0 ∧
    spec.minPacketBytes.val ≤ ep.packetBytes) &&
    spec.number.all (fun n => n.val == ep.number.toNat)

def InterruptIn.select (spec : InterruptIn) (endpoints : List Endpoint) : Option Endpoint :=
  endpoints.find? spec.accepts

theorem InterruptIn.selectedEndpoint {spec : InterruptIn} {endpoints : List Endpoint} {ep : Endpoint}
    (selected : spec.select endpoints = some ep) :
    ep ∈ endpoints ∧ ep.number ≠ 0 ∧ ep.transferType = 3 ∧ ep.direction = .in ∧ ep.interval ≠ 0 ∧
      spec.minPacketBytes.val ≤ ep.packetBytes ∧
      (∀ n, spec.number = some n → n.val = ep.number.toNat) := by
  have accepted : spec.accepts ep = true := List.find?_some selected
  obtain ⟨basic, number⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨nz, kind, dir, interval, size⟩ := of_decide_eq_true basic
  refine ⟨List.mem_of_find?_eq_some selected, nz, kind, dir, interval, size, ?_⟩
  intro n h
  simpa [h] using number

/-- Milliseconds. The upper limit matches the Linux synchronous URB wait cap.
    This bounds the requested wait. Submission, timeout cleanup and scheduling
    have their own latency. -/
abbrev TimeoutMs := { n : Nat // 0 < n ∧ n ≤ 60000 }

inductive RequestKind where
  | standard | classSpecific | vendor
  deriving DecidableEq, Repr

def RequestKind.requestBits : RequestKind → UInt8
  | .standard => 0x00
  | .classSpecific => 0x20
  | .vendor => 0x40

inductive Recipient where
  | device | interface | endpoint | other
  deriving DecidableEq, Repr

def Recipient.requestBits : Recipient → UInt8
  | .device => 0
  | .interface => 1
  | .endpoint => 2
  | .other => 3

inductive ControlIndex where
  | fixed (index : UInt16)
  | interfaceNumber
  deriving DecidableEq, Repr

def ControlIndex.resolve (interfaceNumber : UInt8) : ControlIndex → UInt16
  | .fixed index => index
  | .interfaceNumber => interfaceNumber.toUInt16

/-- Endpoint-zero setup packet and a finite synchronous wait. `length` is the
    data-stage length and may be zero. -/
structure ControlRequest where
  direction : Direction
  requestKind : RequestKind
  recipient : Recipient
  request : UInt8
  value : UInt16
  index : ControlIndex
  length : UInt16
  timeout : TimeoutMs
  deriving DecidableEq, Repr

def ControlRequest.requestType (req : ControlRequest) : UInt8 :=
  req.direction.requestBit ||| req.requestKind.requestBits ||| req.recipient.requestBits

abbrev ControlOutNoData := { req : ControlRequest // req.direction = .out ∧ req.length = 0 }

def ControlRequest.interfaceOutNoData (kind : RequestKind) (request : UInt8) (value : UInt16)
    (timeout : TimeoutMs) : ControlOutNoData :=
  ⟨{ direction := .out, requestKind := kind, recipient := .interface, request, value,
     index := .interfaceNumber, length := 0, timeout }, rfl, rfl⟩

theorem ControlRequest.interfaceOutNoDataIndex (kind : RequestKind) (request : UInt8) (value : UInt16)
    (timeout : TimeoutMs) (number : UInt8) :
    (interfaceOutNoData kind request value timeout).val.index.resolve number = number.toUInt16 := rfl

/-- Both blocking data helpers use a signed int for the transfer length. -/
abbrev BulkLength := { n : Nat // n ≤ 2147483647 }

inductive MessageKind where
  | bulk | interrupt
  deriving DecidableEq, Repr

structure MessageRequest (kind : MessageKind) where
  direction : Direction
  length : BulkLength
  timeout : TimeoutMs
  deriving DecidableEq, Repr

abbrev BulkRequest := MessageRequest .bulk
abbrev InterruptRequest := MessageRequest .interrupt

/-- The interrupt command profile fits one request into one packet. The
    descriptor interval is interpreted by the Linux interrupt helper. -/
def MessageKind.accepts (kind : MessageKind) (width : Nat) (ep : Endpoint) : Bool :=
  match kind with
  | .bulk => decide (ep.transferType = 2)
  | .interrupt => decide (ep.transferType = 3 ∧ ep.interval ≠ 0 ∧
                            0 < ep.packetBytes ∧ width ≤ ep.packetBytes)

def MessageRequest.accepts {kind : MessageKind} (req : MessageRequest kind) (ep : Endpoint) : Bool :=
  decide (ep.number ≠ 0 ∧ ep.direction = req.direction) && kind.accepts req.length.val ep

/-- Blocking calls require task context. The caller keeps the interface and its
    current alternate setting stable and drains calls before disconnect teardown. -/
inductive SyncRequest : Driver.AsyncRequest.Context → Type where
  | control (req : ControlRequest) : SyncRequest .sleepable
  | bulk (req : BulkRequest) : SyncRequest .sleepable
  | interrupt (req : InterruptRequest) : SyncRequest .sleepable

theorem SyncRequest.excludesAtomic (req : SyncRequest .atomic) : False := nomatch req

def SyncRequest.length : SyncRequest context → Nat
  | .control req => req.length.toNat
  | .bulk req => req.length.val
  | .interrupt req => req.length.val

def SyncRequest.timeout : SyncRequest context → TimeoutMs
  | .control req => req.timeout
  | .bulk req => req.timeout
  | .interrupt req => req.timeout

/-- Zero reports success, including short success. Negative status preserves
    the Linux errno. Bulk and interrupt errors can carry a partial length. A control error
    from `usb_control_msg` exposes only the errno and reports zero bytes here. -/
structure Completion (requested : Nat) where
  status : Int
  actualLength : Nat
  statusValid : status ≤ 0
  lengthValid : actualLength ≤ requested
  deriving Repr

def Completion.short (result : Completion requested) : Bool :=
  decide (result.status = 0 ∧ result.actualLength < requested)

/-- `usb_control_msg` returns the actual length on success and errno on failure. -/
def Completion.ofControl (requested : Nat) (result : Int) : Completion requested :=
  if failure : result < 0 then ⟨result, 0, Int.le_of_lt failure, Nat.zero_le _⟩
  else if bounded : result.toNat ≤ requested then ⟨0, result.toNat, by decide, bounded⟩
  else ⟨-75, 0, by decide, Nat.zero_le _⟩ -- EOVERFLOW

/-- `usb_bulk_msg` and `usb_interrupt_msg` report the status and write the
    actual length separately. Both use the same Linux implementation. -/
def Completion.ofBulk (requested : Nat) (status actualLength : Int)
    (statusValid : status ≤ 0) : Completion requested :=
  if bounded : 0 ≤ actualLength ∧ actualLength.toNat ≤ requested then
    ⟨status, actualLength.toNat, statusValid, bounded.2⟩
  else ⟨-75, 0, by decide, Nat.zero_le _⟩ -- EOVERFLOW

theorem Completion.controlError {requested : Nat} {status : Int} (failed : status < 0) :
    (ofControl requested status).status = status ∧ (ofControl requested status).actualLength = 0 := by
  simp [ofControl, failed]

theorem Completion.shortSuccess {result : Completion requested} (short : result.short = true) :
    result.status = 0 ∧ result.actualLength < requested := of_decide_eq_true short

end Driver.Usb.Interface
