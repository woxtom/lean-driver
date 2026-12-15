import Driver.Backend.Lowering

namespace Driver

def tab : String := "\t"
def quoted (s : String) : String := "\"" ++ s ++ "\""
def line (s : String) : String := s ++ "\n"
def lines (ss : List String) : String := line ("\n".intercalate ss)
def cLine (indent s : String) : String := line (indent ++ s)
def indented : String → String := cLine tab

def wordLiteral (n : Nat) : String :=
  "0x" ++ String.mk (Nat.toDigits 16 (u32 n)) ++ "U"

def varName (i : Nat) : String := s!"v{i}"

def errorName : Errno → String
  | .invalid => "EINVAL"
  | .range => "ERANGE"
  | .timedOut => "ETIMEDOUT"
  | .again => "EAGAIN"
  | .io => "EIO"
  | .pipe => "EPIPE"

def cOperator : CBinOp → String
  | .add | .wideAdd => "+"
  | .sub => "-"
  | .mul | .wideMul => "*"
  | .and => "&"
  | .or => "|"
  | .xor => "^"
  | .eq => "=="
  | .lt => "<"
  | .shl => "<<"
  | .shr => ">>"

def printExpr : CExpr → String
  | .unsigned n => wordLiteral n
  | .local i => varName i
  | .complement value => "(" ++ printExpr value ++ " ^ " ++ wordLiteral max32 ++ ")"
  | .bin op a b =>
    let cast := match op with | .wideAdd | .wideMul => "(u64)" | _ => ""
    let expression := "(" ++ cast ++ printExpr a ++ " " ++ cOperator op ++ " " ++ printExpr b ++ ")"
    match op with
    | .eq | .lt => "((u32)" ++ expression ++ ")"
    | _ => expression
  | .choose test yes no =>
    "(" ++ printExpr test ++ " ? " ++ printExpr yes ++ " : " ++ printExpr no ++ ")"

def exprSlots : CExpr → List Nat
  | .unsigned _ => []
  | .local slot => [slot]
  | .complement x => exprSlots x
  | .bin _ a b => exprSlots a ++ exprSlots b
  | .choose test a b => exprSlots test ++ exprSlots a ++ exprSlots b

def stmtSlots : CStmt → List Nat
  | .dmaPublish e => exprSlots e
  | .dmaConsume slot => [slot]
  | .dmaComplete | .skip | .returnErr _ => []
  | .seq a b => stmtSlots a ++ stmtSlots b
  | .set slot e | .readl slot e => slot :: exprSlots e
  | .writel a b => exprSlots a ++ exprSlots b
  | .ite test a b => exprSlots test ++ stmtSlots a ++ stmtSlots b
  | .forDown _ loop => stmtSlots loop
  | .ret e => exprSlots e

def fallsThrough : CStmt → Bool
  | .ret _ | .returnErr _ => false
  | .seq a b => fallsThrough a && fallsThrough b
  | .ite _ a b => fallsThrough a || fallsThrough b
  | _ => true

def printStmt (indent : String) : CStmt → String
  | .skip => ""
  | .seq a b => printStmt indent a ++ printStmt indent b
  | .set slot v => cLine indent (varName slot ++ " = " ++ printExpr v ++ ";")
  | .dmaPublish value =>
    cLine indent "if (d->owner != SLOT_CPU)" ++ cLine (indent ++ tab) "return -EAGAIN;" ++
    cLine indent ("WRITE_ONCE(*d->word, " ++ printExpr value ++ ");") ++
    cLine indent "dma_wmb();" ++ cLine indent "d->owner = SLOT_DEVICE;"
  | .dmaComplete =>
    cLine indent "if (d->owner != SLOT_DEVICE)" ++ cLine (indent ++ tab) "return -EAGAIN;" ++
    cLine indent "d->owner = SLOT_DONE;"
  | .dmaConsume slot =>
    cLine indent "if (d->owner != SLOT_DONE)" ++ cLine (indent ++ tab) "return -EAGAIN;" ++
    cLine indent "dma_rmb();" ++ cLine indent (varName slot ++ " = READ_ONCE(*d->word);") ++
    cLine indent "d->owner = SLOT_CPU;"
  | .readl slot offset =>
    cLine indent (varName slot ++ " = readl(d->base + " ++ printExpr offset ++ ");")
  | .writel offset v =>
    cLine indent ("writel(" ++ printExpr v ++ ", d->base + " ++ printExpr offset ++ ");")
  | .ite test yes no =>
    cLine indent ("if (" ++ printExpr test ++ ") {") ++ printStmt (indent ++ tab) yes ++
    (match no with
    | .skip => ""
    | _ => cLine indent "} else {" ++ printStmt (indent ++ tab) no) ++
    cLine indent "}"
  | .forDown count loop =>
    cLine indent ("for (u32 remaining = " ++ wordLiteral count ++ "; remaining; --remaining) {") ++
    printStmt (indent ++ tab) loop ++ cLine indent "}"
  | .ret value => cLine indent ("return " ++ printExpr value ++ ";")
  | .returnErr err => cLine indent ("return -" ++ errorName err ++ ";")

def localDeclarations (n : Nat) (slots : List Nat) : String :=
  -- Keep the last occurrence of each slot to preserve declaration order.
  let needed := slots.reverse.eraseDups.reverse.filter (fun i => n ≤ i)
  String.join (needed.map fun i => indented ("u32 " ++ varName i ++ " = 0;")) ++
    (if needed.isEmpty then "" else line "")

def printFunction (name : String) (fn : CFunction) (lock : String := "&d->lock") : String :=
  let args := (List.range fn.params).map varName
  let declarations := String.join (args.map fun id => ", u32 " ++ id)
  let forwarded := String.join (args.map fun id => ", " ++ id)
  let signature := "(struct lean_device *d" ++ declarations ++ ")"
  line ("static s64 " ++ name ++ "_body" ++ signature) ++ line "{" ++
  localDeclarations fn.params (stmtSlots fn.body) ++
  printStmt tab fn.body ++
  (if fallsThrough fn.body then indented "return 0;" else "") ++
  lines ["}", "", "static s64 " ++ name ++ signature, "{"] ++
  indented "unsigned long flags;" ++ indented "s64 ret;" ++ line "" ++
  (match fn.guard with
  | none => ""
  | some (test, failure) =>
    localDeclarations fn.params (exprSlots test) ++
    indented ("if (!(" ++ printExpr test ++ "))") ++
    cLine (tab ++ tab) ("return -" ++ errorName failure ++ ";") ++ line "") ++
  indented s!"spin_lock_irqsave({lock}, flags);" ++
  indented ("ret = " ++ name ++ "_body(d" ++ forwarded ++ ");") ++
  indented s!"spin_unlock_irqrestore({lock}, flags);" ++ indented "return ret;" ++ lines ["}", ""]

def emitCore (name : String) (cb : Callback) (lock : String := "&d->lock") : String :=
  printFunction name (lowerCallback cb) lock

end Driver
