import Driver.Hardware.MMIO
import Driver.Core.Language

namespace Driver

inductive LockState where
  | uninitialized | idle | held

inductive ManagedResource where
  | privateState
  | mmioMapping (bytes : Nat)
  | registeredOps (table : List Callback)

inductive DmaOwner where
  | cpu | device | done
  deriving DecidableEq

structure DmaSlot where
  owner : DmaOwner := .cpu
  word : Nat := 0

structure KernelState (State : Type) where
  hardware : State
  resources : List ManagedResource
  lock : LockState
  dma : DmaSlot := {}

def detached (hw : State) : KernelState State := ⟨hw, [], .uninitialized, {}⟩

def live (table : List Callback) (hw : State) (bytes : Nat) : KernelState State :=
  ⟨hw, [.registeredOps table, .mmioMapping bytes, .privateState], .idle, {}⟩

def withHardware (s : KernelState State) (hw : State) : KernelState State :=
  { s with hardware := hw }

def withLock (s : KernelState State) (lock : LockState) : KernelState State :=
  { s with lock }

def push (s : KernelState State) (r : ManagedResource) : KernelState State :=
  { s with resources := r :: s.resources }

def registered (s : KernelState State) : Option (List Callback) :=
  match s.resources, s.lock with
  | [.registeredOps table, .mmioMapping _, .privateState], .idle => some table
  | _, _ => none

/-- The resource window and callback table installed by the platform wrapper. -/
structure PlatformDriver where
  aperture : Nat
  operations : List Callback

structure MemResource where
  start : Nat
  bytes : Nat

abbrev Positive := { n : Nat // 0 < n }

structure ProbeEnv where
  memory : Option MemResource
  allocationSucceeds : Bool
  mappingErrno : Option Positive
  registrationErrno : Option Positive

def einval : Positive := ⟨22, by decide⟩
def enomem : Positive := ⟨12, by decide⟩

def validResource (bytes : Nat) (r : MemResource) : Bool :=
  decide (bytes ≤ r.bytes) && (r.start % 4 == 0)

inductive ProbeStep where
  | checkResource | allocate | mapResource | initLock | registerOps

def defaultProbe : List ProbeStep :=
  [.checkResource, .allocate, .mapResource, .initLock, .registerOps]

def probePrimitive (sub : PlatformDriver) (env : ProbeEnv) (step : ProbeStep)
    (s : KernelState State) : Except Positive (KernelState State) :=
  match step with
  | .checkResource =>
    match env.memory with
    | some r => if validResource sub.aperture r then .ok s else .error einval
    | none => .error einval
  | .allocate =>
    if env.allocationSucceeds then .ok (push s .privateState) else .error enomem
  | .mapResource =>
    match env.memory, env.mappingErrno with
    | some r, none => .ok (push s (.mmioMapping r.bytes))
    | _, some e => .error e
    | none, none => .error einval
  | .initLock => .ok (withLock s .idle)
  | .registerOps =>
    match s.resources, s.lock with
    | [.mmioMapping _, .privateState], .idle =>
      match env.registrationErrno with
      | none => .ok (push s (.registeredOps sub.operations))
      | some e => .error e
    | _, _ => .error einval

def releaseDevres (s : KernelState State) : KernelState State × List ManagedResource :=
  (detached s.hardware, s.resources)

inductive ProbeResult (State : Type) where
  | ok (s : KernelState State)
  | error (code : Positive) (s : KernelState State) (released : List ManagedResource)

def runProbe (sub : PlatformDriver) (env : ProbeEnv) :
    List ProbeStep → KernelState State → ProbeResult State
  | [], s => .ok s
  | step :: rest, s =>
    match probePrimitive sub env step s with
    | .ok s' => runProbe sub env rest s'
    | .error e =>
      let (s', released) := releaseDevres s
      .error e s' released

def dispatchProbe (sub : PlatformDriver) (env : ProbeEnv) (hw : State) : ProbeResult State :=
  runProbe sub env defaultProbe (detached hw)

def dispatchRemove (s : KernelState State) : Option (KernelState State × List ManagedResource) :=
  if s.dma.owner = .device then none else
  (registered s).map fun _ => releaseDevres s

def acquire (s : KernelState State) : Option (KernelState State) :=
  match s.lock with
  | .idle => some (withLock s .held)
  | _ => none

def release (s : KernelState State) : Option (KernelState State) :=
  match s.lock with
  | .held => some (withLock s .idle)
  | _ => none

def mmioAllowed (s : KernelState State) (offset : Nat) : Bool :=
  match s.resources, s.lock with
  | [.registeredOps _, .mmioMapping bytes, .privateState], .held =>
    (offset % 4 == 0) && decide (offset + 4 ≤ bytes)
  | _, _ => false

def readl (dev : MmioDevice State) (s : KernelState State) (offset : Nat) :
    Option (Nat × KernelState State) :=
  if mmioAllowed s offset then
    (dev.read32 s.hardware offset).map fun (v, hw) => (v, withHardware s hw)
  else none

def writel (dev : MmioDevice State) (s : KernelState State) (offset value : Nat) :
    Option (KernelState State) :=
  if mmioAllowed s offset then
    (dev.write32 s.hardware offset value).map (withHardware s)
  else none

end Driver
