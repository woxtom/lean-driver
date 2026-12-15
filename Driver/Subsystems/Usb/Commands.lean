import Driver.Core.Buffer
import Driver.Subsystems.Usb.Interface

namespace Driver.Usb.Commands

open Interface

abbrev Payload := { bytes : List UInt8 // bytes.length ≤ 512 }
abbrev ResponseWidth := { n : Nat // 0 < n ∧ n ≤ 512 }

/-- The number identifies a nonzero endpoint. Direction is supplied by the
operation's type and cannot be overridden by the caller. -/
structure BulkEndpoint (direction : Direction) where
  number : { n : Nat // 0 < n ∧ n ≤ 15 }
  deriving DecidableEq, Repr

def BulkEndpoint.address {direction : Direction} (ep : BulkEndpoint direction) : Nat :=
  ep.number.val + direction.requestBit.toNat

def BulkEndpoint.accepts {direction : Direction} (ep : BulkEndpoint direction)
    (descriptor : Endpoint) : Bool :=
  decide (descriptor.address.toNat = ep.address ∧ descriptor.transferType = 2 ∧
    descriptor.direction = direction ∧ descriptor.number ≠ 0)

structure InterruptEndpoint (direction : Direction) where
  number : EndpointNumber
  deriving DecidableEq, Repr

def InterruptEndpoint.address {direction : Direction} (ep : InterruptEndpoint direction) : Nat :=
  ep.number.val + direction.requestBit.toNat

def InterruptEndpoint.accepts {direction : Direction} (ep : InterruptEndpoint direction)
    (width : Nat) (descriptor : Endpoint) : Bool :=
  decide (descriptor.address.toNat = ep.address ∧ descriptor.direction = direction ∧
    descriptor.number ≠ 0) && MessageKind.interrupt.accepts width descriptor

/-- Interface requests always use the bound interface's number. Standard OUT
configuration and alternate-setting commands are outside this protocol. -/
inductive ControlTarget : Direction → Type where
  | device (index : UInt16) : ControlTarget .in
  | interface (kind : RequestKind) : ControlTarget .in
  | interfaceClass : ControlTarget .out
  | interfaceVendor : ControlTarget .out

def ControlTarget.fields {direction : Direction} :
    ControlTarget direction → RequestKind × Recipient × ControlIndex
  | .device index => (.standard, .device, .fixed index)
  | .interface kind => (kind, .interface, .interfaceNumber)
  | .interfaceClass => (.classSpecific, .interface, .interfaceNumber)
  | .interfaceVendor => (.vendor, .interface, .interfaceNumber)

structure ControlSetup (direction : Direction) where
  target : ControlTarget direction
  request : UInt8
  value : UInt16
  timeout : TimeoutMs

def ControlSetup.requestFor {direction : Direction} (setup : ControlSetup direction)
    (length : Nat) (_bounded : length ≤ 512) : ControlRequest :=
  let (requestKind, recipient, index) := setup.target.fields
  { direction, requestKind, recipient, request := setup.request, value := setup.value,
    index, length := UInt16.ofNat length, timeout := setup.timeout }

inductive Output where
  | control (setup : ControlSetup .out) (payload : Payload)
  | bulk (endpoint : BulkEndpoint .out) (timeout : TimeoutMs) (payload : Payload)
  | interrupt (endpoint : InterruptEndpoint .out) (timeout : TimeoutMs) (payload : Payload)

inductive Input where
  | control (setup : ControlSetup .in)
  | bulk (endpoint : BulkEndpoint .in) (timeout : TimeoutMs)
  | interrupt (endpoint : InterruptEndpoint .in) (timeout : TimeoutMs)

def Output.bytes : Output → List UInt8
  | .control _ payload | .bulk _ _ payload | .interrupt _ _ payload => payload.val

def Output.width (output : Output) : Nat := output.bytes.length

theorem Output.bounded (output : Output) : output.width ≤ 512 := by
  cases output with
  | control _ payload | bulk _ _ payload | interrupt _ _ payload => exact payload.property

def messageRequest (kind : MessageKind) (direction : Direction) (length : Nat) (bounded : length ≤ 512)
    (timeout : TimeoutMs) : MessageRequest kind :=
  ⟨direction, ⟨length, Nat.le_trans bounded (by decide)⟩, timeout⟩

abbrev bulkRequest := messageRequest .bulk

/-- The submitted setup fields, data, and timeout as observed at the transport
boundary. The interface number is symbolic until Linux binds the interface. -/
inductive Submission where
  | control (requestType request : UInt8) (value : UInt16) (index : ControlIndex)
      (length timeout : Nat) (data : List UInt8)
  | bulk (address length timeout : Nat) (data : List UInt8)
  | interrupt (address length timeout : Nat) (data : List UInt8)
  deriving DecidableEq, Repr

def Submission.ofControl (request : ControlRequest) (data : List UInt8) : Submission :=
  .control request.requestType request.request request.value request.index request.length.toNat
    request.timeout.val data

def Output.submission : Output → Submission
  | .control setup payload => .ofControl (setup.requestFor payload.val.length payload.property) payload.val
  | .bulk endpoint timeout payload =>
    .bulk endpoint.address payload.val.length timeout.val payload.val
  | .interrupt endpoint timeout payload =>
    .interrupt endpoint.address payload.val.length timeout.val payload.val

def Input.submission (width : ResponseWidth) : Input → Submission
  | .control setup => .ofControl (setup.requestFor width.val width.property.2) []
  | .bulk endpoint timeout => .bulk endpoint.address width.val timeout.val []
  | .interrupt endpoint timeout => .interrupt endpoint.address width.val timeout.val []

abbrev Setup := { ops : List Output // ops.length ≤ 4 }

structure Profile (width : ResponseWidth) where
  setup : Setup := ⟨[], by decide⟩
  response : Input

/-- A preflight check includes the width of each individual interrupt
    operation, even when a later operation reuses the same address. -/
inductive Requirement where
  | bulk {direction : Direction} (endpoint : BulkEndpoint direction)
  | interrupt {direction : Direction} (endpoint : InterruptEndpoint direction) (width : Nat)
  deriving DecidableEq, Repr

def Requirement.kind : Requirement → MessageKind
  | .bulk .. => .bulk
  | .interrupt .. => .interrupt

def Requirement.address : Requirement → Nat
  | .bulk ep | .interrupt ep _ => ep.address

def Requirement.accepts : Requirement → Endpoint → Bool
  | .bulk ep => ep.accepts
  | .interrupt ep width => ep.accepts width

def Output.requirement : Output → Option Requirement
  | .control .. => none
  | .bulk ep .. => some (.bulk ep)
  | .interrupt ep _ bytes => some (.interrupt ep bytes.val.length)

def Input.requirement (width : ResponseWidth) : Input → Option Requirement
  | .control .. => none
  | .bulk ep .. => some (.bulk ep)
  | .interrupt ep .. => some (.interrupt ep width.val)

def Profile.requirements {width : ResponseWidth} (profile : Profile width) : List Requirement :=
  profile.setup.val.filterMap Output.requirement ++ (profile.response.requirement width).toList

/-- The transaction keeps one alternate setting. A repeated full endpoint
    address must therefore retain its transfer type, even for zero-byte OUT.
    Equal endpoint numbers in opposite directions have distinct addresses. -/
def Profile.consistentEndpoints {width : ResponseWidth} (profile : Profile width) : Bool :=
  profile.requirements.all fun a =>
    profile.requirements.all fun b => decide (a.address = b.address → a.kind = b.kind)

/-- The binding supplies the descriptors of enabled endpoints on the active
    interface whose Linux pipe resolves to the same endpoint object. -/
def Profile.preflight {width : ResponseWidth} (profile : Profile width)
    (routed : List Endpoint) : Bool :=
  profile.requirements.all fun requirement => routed.any requirement.accepts

/-- A response is associated with an occurrence, so repeated identical
commands can independently succeed, fail or complete short. -/
abbrev Step := Output × Nat
abbrev Results := (step : Step) → Interface.Completion step.1.width

def Profile.steps (profile : Profile width) : List Step := profile.setup.val.zipIdx

def Profile.trace {width : ResponseWidth} (profile : Profile width) : List Submission :=
  profile.steps.map (·.1.submission) ++ [profile.response.submission width]

def Profile.capacity {width : ResponseWidth} (profile : Profile width) : Nat :=
  profile.setup.val.foldr (fun output n => max output.width n) width.val

structure Device where
  id : Match
  responseWidth : ResponseWidth
  expectedTrace : List Submission
  validResponse : ByteView responseWidth.val → Prop

structure ByteCheck (width : Nat) where
  index : Fin width
  value : UInt8
  deriving DecidableEq, Repr

def ByteCheck.accepts (check : ByteCheck width) (view : ByteView width) : Bool :=
  view check.index == check.value

def checksPass (checks : List (ByteCheck width)) (view : ByteView width) : Bool :=
  checks.all (·.accepts view)

/-- A concrete view for checking that a finite set of byte tests is
consistent. Unconstrained bytes are zero. -/
def sample (checks : List (ByteCheck width)) : ByteView width := fun index =>
  ((checks.find? (·.index == index)).map (·.value)).getD 0

structure CommandDriver (device : Device) where
  profile : Profile device.responseWidth
  traceCorrect : profile.trace = device.expectedTrace
  checks : { rules : List (ByteCheck device.responseWidth.val) // rules.length ≤ 16 }
  responseCorrect : ∀ view, checksPass checks.val view = true ↔ device.validResponse view
  feasible : checksPass checks.val (sample checks.val) = true := by decide
  compatible : profile.consistentEndpoints = true := by decide

/-- The reusable interface layer has already bounded the length and normalized
the Linux result. This ABI only accepts full transfers. -/
def Completion.exact (completion : Interface.Completion requested) : Int :=
  if completion.status ≠ 0 then completion.status
  else if completion.actualLength = requested then 0 else -121

def runSetup (execute : Results) :
    List Step → Int
  | [] => 0
  | output :: rest =>
    let status := Completion.exact (execute output)
    if status = 0 then runSetup execute rest else status

def setupTrace (execute : Results) :
    List Step → List Submission
  | [] => []
  | output :: rest => output.1.submission ::
    if Completion.exact (execute output) = 0 then setupTrace execute rest else []

/-- Transport calls attempted after admission and endpoint validation. An
attempt can fail before the USB core submits an URB. -/
def CommandDriver.attemptTrace {device : Device} (driver : CommandDriver device)
    (execute : Results) : List Submission :=
  setupTrace execute driver.profile.steps ++
    if runSetup execute driver.profile.steps = 0 then
      [driver.profile.response.submission device.responseWidth]
    else []

/-- Only the initialized prefix from the transfer is available to the model. -/
structure Reply (width : Nat) where
  completion : Interface.Completion width
  bytes : List UInt8
  initialized : bytes.length = completion.actualLength

def Reply.publish {device : Device} (driver : CommandDriver device)
    (reply : Reply device.responseWidth.val) : Except Int (ByteView device.responseWidth.val) :=
  let status := Completion.exact reply.completion
  if status ≠ 0 then .error status
  else
    match ByteView.fromList device.responseWidth.val reply.bytes with
    | none => .error (-121)
    | some view =>
      if checksPass driver.checks.val view then .ok view else .error (-74)

def CommandDriver.execute {device : Device} (driver : CommandDriver device)
    (output : Results)
    (input : Unit → Reply device.responseWidth.val) : Except Int (ByteView device.responseWidth.val) :=
  let status := runSetup output driver.profile.steps
  if status ≠ 0 then .error status else (input ()).publish driver

/-- After acquiring the USB device lock, validate the complete set of
    endpoint requirements before attempting even the first control OUT. -/
def CommandDriver.transact {device : Device} (driver : CommandDriver device)
    (routed : List Endpoint) (output : Results) (input : Unit → Reply device.responseWidth.val) :
    List Submission × Except Int (ByteView device.responseWidth.val) :=
  if driver.profile.preflight routed then
    (driver.attemptTrace output, driver.execute output input)
  else ([], .error (-19))

inductive ReadAdmission where
  | endOfFile | error (status : Int) | transact
  deriving DecidableEq, Repr

/-- The admission logic modeled at the binary sysfs callback boundary. -/
def admitRead (width : ResponseWidth) (offset : Int) (count : Nat)
    (locked configured : Bool) : ReadAdmission :=
  if offset < 0 then .error (-22)
  else if offset ≠ 0 ∨ count = 0 then .endOfFile
  else if count < width.val then .error (-22)
  else if !locked then .error (-16)
  else if !configured then .error (-19)
  else .transact

end Driver.Usb.Commands
