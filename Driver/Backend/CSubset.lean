import Driver.Core.Semantics

namespace Driver

/-- The operational semantics of the emitted C fragment models the integer
promotions used here and treats Linux API calls as external primitives. -/
def u64 (n : Nat) : Nat := n % 18446744073709551616

inductive CBinOp where
  | add | sub | mul | and | or | xor | eq | lt | shl | shr | wideAdd | wideMul

inductive CExpr where
  | unsigned (value : Nat)
  | local (slot : Nat)
  | complement (value : CExpr)
  | bin (op : CBinOp) (left right : CExpr)
  | choose (test yes no : CExpr)

def cBinary (op : CBinOp) (a b : Nat) : Option Nat :=
  match op with
  | .add => some (u32 (a + b))
  | .sub => some (u32 (a + modulus32 - b))
  | .mul => some (u32 (a * b))
  | .and => some (u32 (a &&& b))
  | .or => some (u32 (a ||| b))
  | .xor => some (u32 (a ^^^ b))
  | .eq => some (bit (a == b))
  | .lt => some (bit (decide (a < b)))
  | .shl => if b < 32 then some (u32 (a <<< b)) else none
  | .shr => if b < 32 then some (u32 (a >>> b)) else none
  | .wideAdd => some (u64 (a + b))
  | .wideMul => some (u64 (a * b))

def cEval (vs : Locals) : CExpr → Option Nat
  | .unsigned n => some (u32 n)
  | .local i => some (u32 (vs i))
  | .complement a => do
    let x ← cEval vs a
    some (u32 (not32 x))
  | .bin op a b => do
    let x ← cEval vs a
    let y ← cEval vs b
    cBinary op x y
  | .choose test yes no => do
    let value ← cEval vs test
    if isTrue value then cEval vs yes else cEval vs no

inductive CStmt where
  | skip
  | seq (first next : CStmt)
  | set (slot : Nat) (value : CExpr)
  | dmaPublish (value : CExpr)
  | dmaComplete
  | dmaConsume (slot : Nat)
  | readl (slot : Nat) (offset : CExpr)
  | writel (offset value : CExpr)
  | ite (condition : CExpr) (yes no : CStmt)
  | forDown (initial : Nat) (loop : CStmt)
  | ret (value : CExpr)
  | returnErr (code : Errno)

def cContinue (first : Option (Outcome State))
    (rest : KernelState State → Locals → Option (Outcome State)) : Option (Outcome State) := do
  let x ← first
  match x.flow with
  | .next =>
    let y ← rest x.finalState x.localState
    some (finish y.finalState y.localState y.flow (x.trace ++ y.trace))
  | .returned _ => some x

/-- Only a completed iteration decrements the nonzero counter. -/
def cFor (iteration : KernelState State → Locals → Option (Outcome State)) :
    Nat → KernelState State → Locals → Option (Outcome State)
  | 0, s, vs => some (finish s vs .next [])
  | n + 1, s, vs => cContinue (iteration s vs) (cFor iteration n)

def cRun (dev : MmioDevice State) : CStmt → KernelState State → Locals → Option (Outcome State)
  | .skip, s, vs => some (finish s vs .next [])
  | .seq first next, s, vs => cContinue (cRun dev first s vs) (cRun dev next)
  | .set slot value, s, vs => do
    let v ← cEval vs value
    some (finish s (store vs slot v) .next [])
  | .dmaPublish value, s, vs => (cEval vs value).map (publish s vs)
  | .dmaComplete, s, vs => some (retire s vs)
  | .dmaConsume slot, s, vs => some (consume s vs slot)
  | .readl slot offset, s, vs => do
    let ofs ← cEval vs offset
    let (v, current) ← readl dev s ofs
    some (finish current (store vs slot v) .next [.readl ofs])
  | .writel offset value, s, vs => do
    let ofs ← cEval vs offset
    let v ← cEval vs value
    let s' ← writel dev s ofs v
    some (finish s' vs .next [.writel ofs v])
  | .ite test yes no, s, vs => do
    let value ← cEval vs test
    if isTrue value then cRun dev yes s vs else cRun dev no s vs
  | .forDown initial loop, s, vs => cFor (cRun dev loop) (u32 initial) s vs
  | .ret e, s, vs => do
    let v ← cEval vs e
    some (finish s vs (.returned (Int.ofNat v)) [])
  | .returnErr code, s, vs => some (finish s vs (.returned (errorCode code)) [])

structure CFunction where
  params : Nat
  guard : Option (CExpr × Errno)
  body : CStmt

def cRunLocked (dev : MmioDevice State) (code : CStmt) (s : KernelState State) (vs : Locals) :
    Option (Execution State) := do
  let held ← acquire s
  let out ← cRun dev code held vs
  let unlocked ← release out.finalState
  some (completed unlocked (match out.flow with | .returned r => r | .next => 0)
    (.lock :: out.trace ++ [.unlock]))

def cCall (dev : MmioDevice State) (fn : CFunction) (args : List Nat) (s : KernelState State) :
    Option (Execution State) :=
  let vs := localsFrom (args.take fn.params)
  match fn.guard with
  | none => cRunLocked dev fn.body s vs
  | some (test, err) => do
    let word ← cEval vs test
    if isTrue word then cRunLocked dev fn.body s vs
    else some (completed s (errorCode err) [])

inductive CProbeStmt where
  | checkResource | devmAlloc | devmMap | initLock | devmRegister

def cPrimitive (sub : PlatformDriver) (env : ProbeEnv) (code : CProbeStmt) (s : KernelState State) :
    Except Positive (KernelState State) :=
  match code with
  | .checkResource => probePrimitive sub env .checkResource s
  | .devmAlloc => probePrimitive sub env .allocate s
  | .devmMap => probePrimitive sub env .mapResource s
  | .initLock => probePrimitive sub env .initLock s
  | .devmRegister => probePrimitive sub env .registerOps s

def cProbe (sub : PlatformDriver) (env : ProbeEnv) :
    List CProbeStmt → KernelState State → ProbeResult State
  | [], s => .ok s
  | first :: rest, s =>
    match cPrimitive sub env first s with
    | .ok current => cProbe sub env rest current
    | .error code => .error code (detached s.hardware) s.resources

def cRemove (s : KernelState State) : Option (KernelState State × List ManagedResource) :=
  if s.dma.owner = .device then none else
  match registered s with
  | none => none
  | some _ => some (detached s.hardware, s.resources)

end Driver
