import Std

namespace Driver

def modulus32 : Nat := 4294967296
def max32 : Nat := 4294967295
def u32 (n : Nat) : Nat := n % modulus32
def bit (v : Bool) : Nat := if v then 1 else 0
def not32 (n : Nat) : Nat := n ^^^ max32

theorem u32Range (n : Nat) : u32 n < modulus32 :=
  Nat.mod_lt _ (by decide)

theorem u32Small {n : Nat} (h : n < modulus32) : u32 n = n :=
  Nat.mod_eq_of_lt h

theorem u32Twice (n : Nat) : u32 (u32 n) = u32 n :=
  u32Small (u32Range n)

inductive Errno where
  | invalid | range | timedOut | again | io | pipe

def errorCode : Errno → Int
  | .invalid => -22
  | .range => -34
  | .timedOut => -110
  | .again => -11
  | .io => -5
  | .pipe => -32

inductive Arithmetic where
  | add | subtract | multiply

inductive Operator where
  | arithmetic (op : Arithmetic)
  | bitAnd | bitOr | bitXor | equal | less | shiftL | shiftR

def unsignedArithmetic (op : Arithmetic) (a b : Nat) : Nat :=
  match op with
  | .add => u32 (a + b)
  | .subtract => u32 (a + modulus32 - b)
  | .multiply => u32 (a * b)

def checkedValue (op : Arithmetic) (a b : Nat) : Option Nat :=
  match op with
  | .add => if a + b ≤ max32 then some (a + b) else none
  | .subtract => if b ≤ a then some (a - b) else none
  | .multiply => if a * b ≤ max32 then some (a * b) else none

def wordOperator (op : Operator) (a b : Nat) : Nat :=
  match op with
  | .arithmetic ar => unsignedArithmetic ar a b
  | .bitAnd => u32 (a &&& b)
  | .bitOr => u32 (a ||| b)
  | .bitXor => u32 (a ^^^ b)
  | .equal => bit (a == b)
  | .less => bit (decide (a < b))
  | .shiftL => if b < 32 then u32 (a <<< b) else 0
  | .shiftR => if b < 32 then u32 (a >>> b) else 0

inductive Expr where
  | imm (value : Nat)
  | var (slot : Nat)
  | complement (value : Expr)
  | bin (op : Operator) (left right : Expr)

abbrev Locals := Nat → Nat

def store (vs : Locals) (slot value : Nat) : Locals :=
  fun i => if i == slot then u32 value else vs i

def localsFrom (args : List Nat) : Locals := fun i => args[i]?.getD 0

def eval (vs : Locals) : Expr → Nat
  | .imm n => u32 n
  | .var i => u32 (vs i)
  | .complement a => u32 (not32 (eval vs a))
  | .bin op a b => wordOperator op (eval vs a) (eval vs b)

theorem evalRange (vs : Locals) (e : Expr) : eval vs e < modulus32 := by
  cases e with
  | imm | var | complement => exact u32Range _
  | bin op a b =>
    cases op with
    | arithmetic ar => cases ar <;> exact u32Range _
    | bitAnd | bitOr | bitXor => exact u32Range _
    | equal | less =>
      simp only [eval, wordOperator, bit]
      split <;> decide
    | shiftL | shiftR =>
      simp only [eval, wordOperator]
      split
      · exact u32Range _
      · decide

def isTrue (n : Nat) : Bool := n != 0

theorem isTrueBit (v : Bool) : isTrue (bit v) = v := by
  cases v <;> rfl

inductive Stmt where
  | skip
  | seq (first next : Stmt)
  | assign (slot : Nat) (value : Expr)
  /-- One coherent u32 slot. Completion requires a device-specific retirement check. -/
  | dmaPublish (value : Expr)
  | dmaComplete
  | dmaConsume (slot : Nat)
  | load (slot : Nat) (offset : Expr)
  | store (offset value : Expr)
  | ite (condition : Expr) (yes no : Stmt)
  | repeatN (budget : Nat) (loop : Stmt)
  | checked (slot : Nat) (op : Arithmetic) (left right : Expr) (failure : Errno)
  | ret (value : Expr)
  | fail (failure : Errno)

scoped infixr:60 " ;; " => Stmt.seq

structure Callback where
  argc : Nat
  precondition : Option (Expr × Errno)
  body : Stmt

end Driver
