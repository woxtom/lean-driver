import Driver.Core.Language

namespace Driver.Wdt

inductive WdtOp where
  | start | stop | ping | setTimeout
  deriving BEq

def WdtOp.all : List WdtOp := [.start, .stop, .ping, .setTimeout]

def WdtOp.index (op : WdtOp) : Nat := List.idxOf op WdtOp.all

/-- Start and set-timeout receive seconds and the watchdog's tick rate. -/
def WdtOp.argc : WdtOp → Nat
  | .start | .setTimeout => 2
  | .stop | .ping => 0

structure Status where
  running : Bool
  timeoutTicks : Nat
  refreshes : Nat

def timeoutTicks (maxTicks seconds ticksPerSecond : Nat) : Except Errno Nat :=
  if seconds = 0 then .error .invalid
  else if seconds * ticksPerSecond ≤ maxTicks then .ok (seconds * ticksPerSecond)
  else .error .range

/-- A successful start or keepalive reloads the timer and leaves it armed. -/
def Satisfies (op : WdtOp) (maxTicks seconds ticksPerSecond : Nat)
    (before : Status) (result : Int) (after : Status) : Prop :=
  match op with
  | .stop => result = 0 ∧ after.running = false ∧ after.timeoutTicks = before.timeoutTicks
  | .ping => result = 0 ∧ after = { before with running := true, refreshes := before.refreshes + 1 }
  | .start | .setTimeout =>
    match timeoutTicks maxTicks seconds ticksPerSecond with
    | .error errno => result = errorCode errno ∧ after = before
    | .ok ticks =>
      result = 0 ∧ after = match op with
        | .start => { before with running := true, timeoutTicks := ticks, refreshes := before.refreshes + 1 }
        | _ => { before with timeoutTicks := ticks }

end Driver.Wdt
