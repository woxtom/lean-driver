import Std

namespace Driver.Usb.Storage

/-! Host-side model of the USB Mass Storage Bulk-Only Transport (BOT).
The interface reports finished USB transactions, including their lengths.
The USB transport and SCSI error handler still perform the actual I/O. -/

inductive Direction where
  | bulkIn | bulkOut
  deriving DecidableEq, Repr

structure Command where
  tag : UInt32
  lun : UInt8
  cdb : List UInt8
  transferLength : UInt32
  direction : Direction
  deriving DecidableEq, Repr

def Command.valid (cmd : Command) (maxLun : UInt8) : Prop :=
  cmd.lun ≤ maxLun ∧ cmd.lun ≤ 15 ∧ 0 < cmd.cdb.length ∧ cmd.cdb.length ≤ 16

instance (cmd : Command) (maxLun : UInt8) : Decidable (cmd.valid maxLun) :=
  inferInstanceAs (Decidable (_ ∧ _ ∧ _ ∧ _))

private def littleEndian32 (value : UInt32) : List UInt8 :=
  [value.toUInt8, (value >>> 8).toUInt8, (value >>> 16).toUInt8, (value >>> 24).toUInt8]

/-- Prepare the 31-byte Command Block Wrapper, including zeroed reserved fields
    and a padded, unmodified SCSI command block. -/
def Command.cbw (cmd : Command) (maxLun : UInt8) : Option (List UInt8) :=
  if cmd.valid maxLun then
    let flags := if cmd.transferLength ≠ 0 ∧ cmd.direction = .bulkIn then 0x80 else 0
    some ([0x55, 0x53, 0x42, 0x43] ++ littleEndian32 cmd.tag ++ littleEndian32 cmd.transferLength ++
      [flags, cmd.lun, UInt8.ofNat cmd.cdb.length] ++ cmd.cdb ++ List.replicate (16 - cmd.cdb.length) 0)
  else
    none

theorem Command.cbwLength {cmd : Command} {bytes : List UInt8} (accepted : cmd.cbw maxLun = some bytes) :
    bytes.length = 31 := by
  unfold Command.cbw at accepted
  split at accepted
  · rename_i valid
    have limit : cmd.cdb.length ≤ 16 := valid.2.2.2
    have same := Option.some.inj accepted
    rw [← same]
    simp [littleEndian32]
    omega
  · simp at accepted

private def readWrite10 (write : Bool) (tag : UInt32) (lun : UInt8)
    (startBlock : UInt32) (blockCount : UInt16) (blockBytes : Nat) : Option Command :=
  let length := blockCount.toNat * blockBytes
  if blockBytes = 0 ∨ UInt32.size ≤ length then
    none
  else
    some {
      tag, lun
      cdb := [if write then 0x2a else 0x28, 0,
        (startBlock >>> 24).toUInt8, (startBlock >>> 16).toUInt8, (startBlock >>> 8).toUInt8,
        startBlock.toUInt8, 0, (blockCount >>> 8).toUInt8, blockCount.toUInt8, 0]
      transferLength := UInt32.ofNat length
      direction := if write then .bulkOut else .bulkIn
    }

def read10 := readWrite10 false
def write10 := readWrite10 true

/-- Fields from a received Command Status Wrapper, together with the packet's
    actual length. The numeric status preserves unrecognized wire values. -/
structure Status where
  length : Nat
  signature : UInt32
  tag : UInt32
  residue : UInt32
  code : UInt8
  deriving DecidableEq, Repr

def Status.validHeader (status : Status) (cmd : Command) : Prop :=
  status.length = 13 ∧ status.signature = 0x53425355 ∧ status.tag = cmd.tag

instance (status : Status) (cmd : Command) : Decidable (status.validHeader cmd) :=
  inferInstanceAs (Decidable (_ ∧ _ ∧ _))

inductive Recovery where
  | reset | clearBulkIn | clearBulkOut
  deriving DecidableEq, Repr

inductive State where
  | disconnected | idle
  | sendCbw (cmd : Command)
  | data (cmd : Command)
  | clearDataHalt (cmd : Command) (actual : Nat)
  | receiveCsw (cmd : Command) (actual : Nat) (retried : Bool)
  | clearCswHalt (cmd : Command) (actual : Nat)
  | recover (next : Recovery)
  deriving DecidableEq, Repr

def State.pending : State → Option Command
  | .sendCbw cmd | .data cmd | .clearDataHalt cmd _ | .receiveCsw cmd _ _ | .clearCswHalt cmd _ =>
      some cmd
  | _ => none

inductive Event where
  | connect | disconnect
  | submit (cmd : Command)
  | cbwSent (actual : Nat)
  | dataTransferred (actual : Nat)
  | dataStalled (actual : Nat)
  | cswReceived (status : Status)
  | cswStalled
  | massStorageReset
  | clearHalt (direction : Direction)
  | transferError
  deriving DecidableEq, Repr

inductive Completion where
  | passed (bytes : Nat)
  | commandFailed (bytes : Nat)
  | transportError | disconnected
  deriving DecidableEq, Repr

structure Outcome where
  state : State
  completed : Option (UInt32 × Completion) := none
  deriving DecidableEq, Repr

private def failTransport (cmd : Command) : Outcome :=
  ⟨.recover .reset, some (cmd.tag, .transportError)⟩

private def finishStatus (cmd : Command) (actual : Nat) (status : Status) : Outcome :=
  let useful := cmd.transferLength.toNat - status.residue.toNat
  if status.validHeader cmd ∧ status.residue ≤ cmd.transferLength ∧ useful ≤ actual then
    if status.code = 0 then ⟨.idle, some (cmd.tag, .passed useful)⟩
    else if status.code = 1 then ⟨.idle, some (cmd.tag, .commandFailed useful)⟩
    else failTransport cmd
  else
    failTransport cmd

private def finishData (cmd : Command) (actual : Nat) (stalled : Bool) : Outcome :=
  if actual ≤ cmd.transferLength.toNat then
    if stalled then ⟨.clearDataHalt cmd actual, none⟩ else ⟨.receiveCsw cmd actual false, none⟩
  else
    failTransport cmd

/-- A single command is in flight. A data stall requires clearing that bulk
    pipe, while a stall receiving CSW permits one retry after clearing Bulk-In.
    Phase errors and invalid status wrappers enter ordered reset recovery.
    CSW failure code 1 is returned to SCSI for sense handling. -/
def step (maxLun : UInt8) (state : State) (event : Event) : Option Outcome :=
  match state, event with
  | _, .disconnect => some ⟨.disconnected, state.pending.map (fun cmd => (cmd.tag, .disconnected))⟩
  | _, .transferError => state.pending.map failTransport
  | .disconnected, .connect => some ⟨.idle, none⟩
  | .idle, .submit cmd => if cmd.valid maxLun then some ⟨.sendCbw cmd, none⟩ else none
  | .sendCbw cmd, .cbwSent actual =>
      if actual = 31 then
        if cmd.transferLength = 0 then some ⟨.receiveCsw cmd 0 false, none⟩ else some ⟨.data cmd, none⟩
      else some (failTransport cmd)
  | .data cmd, .dataTransferred actual => some (finishData cmd actual false)
  | .data cmd, .dataStalled actual => some (finishData cmd actual true)
  | .clearDataHalt cmd actual, .clearHalt pipe =>
      if pipe = cmd.direction then some ⟨.receiveCsw cmd actual false, none⟩ else none
  | .receiveCsw cmd actual _, .cswReceived status => some (finishStatus cmd actual status)
  | .receiveCsw cmd actual false, .cswStalled => some ⟨.clearCswHalt cmd actual, none⟩
  | .receiveCsw cmd _ true, .cswStalled => some (failTransport cmd)
  | .clearCswHalt cmd actual, .clearHalt .bulkIn => some ⟨.receiveCsw cmd actual true, none⟩
  | .recover .reset, .massStorageReset => some ⟨.recover .clearBulkIn, none⟩
  | .recover .clearBulkIn, .clearHalt .bulkIn => some ⟨.recover .clearBulkOut, none⟩
  | .recover .clearBulkOut, .clearHalt .bulkOut => some ⟨.idle, none⟩
  | _, _ => none

def run (maxLun : UInt8) (state : State) (events : List Event) : Option State :=
  match events with
  | [] => some state
  | event :: rest => (step maxLun state event).bind fun result => run maxLun result.state rest

theorem submitFromIdle (accepted : step maxLun state (.submit cmd) = some result) :
    state = .idle ∧ cmd.valid maxLun := by
  cases state <;> simp [step] at accepted ⊢
  exact accepted.1

theorem passedHasMatchingStatus (accepted :
    step maxLun (.receiveCsw cmd actual retried) (.cswReceived status) =
      some ⟨.idle, some (tag, .passed useful)⟩) :
    status.validHeader cmd ∧ status.code = 0 ∧ tag = cmd.tag ∧
      useful = cmd.transferLength.toNat - status.residue.toNat ∧ useful ≤ actual := by
  simp only [step, Option.some.injEq, finishStatus] at accepted
  split at accepted
  · rename_i valid
    split at accepted
    · rename_i passed
      cases accepted
      exact ⟨valid.1, passed, rfl, rfl, valid.2.2⟩
    · split at accepted <;> simp [failTransport, Outcome.mk.injEq] at accepted
  · simp [failTransport, Outcome.mk.injEq] at accepted

theorem resetRecoverySequence (finished : step maxLun (.recover recovery) event = some ⟨.idle, none⟩) :
    recovery = .clearBulkOut ∧ event = .clearHalt .bulkOut := by
  cases recovery <;> cases event <;> simp [step, State.pending] at finished ⊢
  all_goals cases ‹Direction› <;> simp_all [step]

theorem recoveryBlocksSubmission :
    step maxLun (.recover recovery) (.submit cmd) = none := by
  cases recovery <;> rfl

private def testRead : Command :=
  ⟨7, 0, [0x28, 0, 0, 0, 0, 42, 0, 0, 1, 0], 512, .bulkIn⟩

private def testStatus : Status := ⟨13, 0x53425355, 7, 12, 0⟩

example : read10 7 0 42 1 512 = some testRead := by decide
example : write10 7 0 42 65535 65538 = none := by decide

example :
    run 0 .idle [.submit testRead, .cbwSent 31, .dataStalled 500, .clearHalt .bulkIn,
      .cswStalled, .clearHalt .bulkIn, .cswReceived testStatus] = some .idle := by decide

example :
    step 0 (.receiveCsw testRead 500 false) (.cswReceived testStatus) =
      some ⟨.idle, some (7, .passed 500)⟩ := by decide

example :
    step 0 (.receiveCsw testRead 512 false) (.cswReceived { testStatus with tag := 8 }) =
      some ⟨.recover .reset, some (7, .transportError)⟩ := by decide

example :
    step 0 (.receiveCsw testRead 512 false) (.cswReceived { testStatus with code := 1 }) =
      some ⟨.idle, some (7, .commandFailed 500)⟩ := by decide

example :
    run 0 (.receiveCsw testRead 512 false)
      [.cswReceived { testStatus with code := 2 }, .massStorageReset, .clearHalt .bulkIn,
        .clearHalt .bulkOut] = some .idle := by decide

example :
    run 0 (.recover .reset) [.massStorageReset, .clearHalt .bulkOut, .clearHalt .bulkIn] = none := by decide

end Driver.Usb.Storage
