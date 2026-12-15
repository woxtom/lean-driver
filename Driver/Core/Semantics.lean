import Driver.Linux.Model

namespace Driver

inductive Event where
  | lock
  | readl (offset : Nat)
  | writel (offset value : Nat)
  | dmaWrite (value : Nat)
  | dmaWmb | dmaRmb
  | dmaRead (value : Nat)
  | unlock

inductive Control where
  | next
  | returned (result : Int)

structure Outcome (State : Type) where
  flow : Control
  finalState : KernelState State
  localState : Locals
  trace : List Event

def finish (s : KernelState State) (vs : Locals) (ctl : Control) (events : List Event) :
    Outcome State := ⟨ctl, s, vs, events⟩

def prepend (events : List Event) (out : Outcome State) : Outcome State :=
  { out with trace := events ++ out.trace }

def thenRun (out : Option (Outcome State))
    (next : KernelState State → Locals → Option (Outcome State)) : Option (Outcome State) :=
  match out with
  | some x =>
    match x.flow with
    | .next => (next x.finalState x.localState).map (prepend x.trace)
    | .returned _ => some x
  | none => none

def repeatRun (step : KernelState State → Locals → Option (Outcome State)) :
    Nat → KernelState State → Locals → Option (Outcome State)
  | 0, s, vs => some (finish s vs .next [])
  | n + 1, s, vs => thenRun (step s vs) (repeatRun step n)

def dmaBusy (s : KernelState State) (vs : Locals) : Outcome State :=
  finish s vs (.returned (errorCode .again)) []

def publish (s : KernelState State) (vs : Locals) (v : Nat) : Outcome State :=
  if s.dma.owner = .cpu then
    finish { s with dma := ⟨.device, v⟩ } vs .next [.dmaWrite v, .dmaWmb]
  else dmaBusy s vs

def retire (s : KernelState State) (vs : Locals) : Outcome State :=
  if s.dma.owner = .device then
    finish { s with dma.owner := .done } vs .next []
  else dmaBusy s vs

def consume (s : KernelState State) (vs : Locals) (slot : Nat) : Outcome State :=
  if s.dma.owner = .done then
    finish { s with dma.owner := .cpu } (store vs slot s.dma.word) .next
      [.dmaRmb, .dmaRead s.dma.word]
  else dmaBusy s vs

def run (dev : MmioDevice State) : Stmt → KernelState State → Locals → Option (Outcome State)
  | .skip, s, vs => some (finish s vs .next [])
  | .seq first next, s, vs => thenRun (run dev first s vs) (run dev next)
  | .assign slot value, s, vs => some (finish s (store vs slot (eval vs value)) .next [])
  | .dmaPublish value, s, vs => some (publish s vs (eval vs value))
  | .dmaComplete, s, vs => some (retire s vs)
  | .dmaConsume slot, s, vs => some (consume s vs slot)
  | .load slot offset, s, vs =>
    let ofs := eval vs offset
    (readl dev s ofs).map fun (v, current) => finish current (store vs slot v) .next [.readl ofs]
  | .store offset value, s, vs =>
    let ofs := eval vs offset
    let v := eval vs value
    (writel dev s ofs v).map fun s' => finish s' vs .next [.writel ofs v]
  | .ite cond yes no, s, vs => if isTrue (eval vs cond) then run dev yes s vs else run dev no s vs
  | .repeatN budget loop, s, vs => repeatRun (run dev loop) (u32 budget) s vs
  | .checked slot op a b failure, s, vs =>
    match checkedValue op (eval vs a) (eval vs b) with
    | some v => some (finish s (store vs slot v) .next [])
    | none => some (finish s vs (.returned (errorCode failure)) [])
  | .ret value, s, vs => some (finish s vs (.returned (Int.ofNat (eval vs value))) [])
  | .fail failure, s, vs => some (finish s vs (.returned (errorCode failure)) [])

structure Execution (State : Type) where
  result : Int
  after : KernelState State
  events : List Event

def completed (s : KernelState State) (ret : Int) (history : List Event) : Execution State :=
  ⟨ret, s, history⟩

def completeLocked (out : Outcome State) : Option (Execution State) :=
  (release out.finalState).map fun s =>
    completed s (match out.flow with | .next => 0 | .returned r => r)
      (.lock :: out.trace ++ [.unlock])

def runLocked (dev : MmioDevice State) (code : Stmt) (s : KernelState State) (vs : Locals) :
    Option (Execution State) := do
  let held ← acquire s
  let out ← run dev code held vs
  completeLocked out

def initialLocals (cb : Callback) (args : List Nat) : Locals :=
  localsFrom (args.take cb.argc)

def runCallback (dev : MmioDevice State) (cb : Callback) (args : List Nat)
    (s : KernelState State) : Option (Execution State) :=
  let vs := initialLocals cb args
  match cb.precondition with
  | some (cond, failure) =>
    if isTrue (eval vs cond) then runLocked dev cb.body s vs
    else some (completed s (errorCode failure) [])
  | none => runLocked dev cb.body s vs

def dispatch (dev : MmioDevice State) (index : Nat) (args : List Nat) (s : KernelState State) :
    Option (Execution State) := do
  let table ← registered s
  let cb ← table[index]?
  runCallback dev cb args s

end Driver
