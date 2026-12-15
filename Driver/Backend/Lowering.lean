import Driver.Backend.CSubset

namespace Driver

def lowerArithmetic : Arithmetic → CBinOp
  | .add => .add
  | .subtract => .sub
  | .multiply => .mul

def guardShift (op : CBinOp) (a b : CExpr) : CExpr :=
  .choose (.bin .lt b (.unsigned 32)) (.bin op a b) (.unsigned 0)

def lowerExpr : Expr → CExpr
  | .imm n => .unsigned n
  | .var slot => .local slot
  | .complement a => .complement (lowerExpr a)
  | .bin op a b =>
    let x := lowerExpr a
    let y := lowerExpr b
    match op with
    | .arithmetic ar => .bin (lowerArithmetic ar) x y
    | .bitAnd => .bin .and x y
    | .bitOr => .bin .or x y
    | .bitXor => .bin .xor x y
    | .equal => .bin .eq x y
    | .less => .bin .lt x y
    | .shiftL => guardShift .shl x y
    | .shiftR => guardShift .shr x y

def overflowTest (op : Arithmetic) (a b : CExpr) : CExpr :=
  match op with
  | .add => .bin .lt (.unsigned max32) (.bin .wideAdd a b)
  | .subtract => .bin .lt a b
  | .multiply => .bin .lt (.unsigned max32) (.bin .wideMul a b)

def lower : Stmt → CStmt
  | .skip => .skip
  | .seq first next => .seq (lower first) (lower next)
  | .assign slot value => .set slot (lowerExpr value)
  | .dmaPublish value => .dmaPublish (lowerExpr value)
  | .dmaComplete => .dmaComplete
  | .dmaConsume slot => .dmaConsume slot
  | .load slot offset => .readl slot (lowerExpr offset)
  | .store ofs value => .writel (lowerExpr ofs) (lowerExpr value)
  | .ite cond yes no => .ite (lowerExpr cond) (lower yes) (lower no)
  | .repeatN count loop => .forDown count (lower loop)
  | .checked slot op a b err =>
    let x := lowerExpr a
    let y := lowerExpr b
    .ite (overflowTest op x y) (.returnErr err) (.set slot (.bin (lowerArithmetic op) x y))
  | .ret value => .ret (lowerExpr value)
  | .fail err => .returnErr err

def lowerCallback (cb : Callback) : CFunction :=
  ⟨cb.argc, cb.precondition.map (fun (cond, failure) => (lowerExpr cond, failure)), lower cb.body⟩

def lowerProbeStep : ProbeStep → CProbeStmt
  | .checkResource => .checkResource
  | .allocate => .devmAlloc
  | .mapResource => .devmMap
  | .initLock => .initLock
  | .registerOps => .devmRegister

def platformPlan : List CProbeStmt := defaultProbe.map lowerProbeStep

def cDispatch (dev : MmioDevice State) (index : Nat) (args : List Nat) (s : KernelState State) :
    Option (Execution State) := do
  let table ← registered s
  let cb ← (table.map lowerCallback)[index]?
  cCall dev cb args s

end Driver
