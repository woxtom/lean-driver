import Driver.Targets

namespace Driver.Uart

open Hardware.PL011

def uartLive : Registers → Nat → KernelState Registers := live Targets.uart.platformDriver.operations

private def held (hw : Registers) (bytes : Nat) : KernelState Registers :=
  withLock (uartLive hw bytes) .held

private def complete (hw : Registers) (bytes : Nat) (result : Int) (accesses : List Event) :
    Execution Registers :=
  completed (uartLive hw bytes) result (.lock :: accesses ++ [.unlock])

def port (hw : Registers) : Port := ⟨hw.enabled, hw.txFull, hw.txBusy, hw.rxFifo, hw.txFifo⟩

private theorem readFlags (hw : Registers) (bytes : Nat) (hbytes : aperture ≤ bytes) :
    readl uartDevice (held hw bytes) uartFlags = some (flags hw, held hw bytes) := by
  have mapped : 28 ≤ bytes := Nat.le_trans (by decide : 28 ≤ aperture) hbytes
  simp [held, uartLive, live, withLock, readl, mmioAllowed, uartDevice, withHardware, uartFlags, mapped]

private theorem flagResults (hw : Registers) :
    isTrue (wordOperator .bitAnd (u32 (flags hw)) (u32 txFullFlag)) = hw.txFull ∧
    isTrue (wordOperator .bitAnd (u32 (flags hw)) (u32 rxEmptyFlag)) = hw.rxFifo.isEmpty ∧
    Int.ofNat (wordOperator .equal (wordOperator .bitAnd (u32 (flags hw)) (u32 busyFlag)) (u32 0)) =
      (if hw.txBusy then 0 else 1) := by
  cases full : hw.txFull <;> cases empty : hw.rxFifo.isEmpty <;> cases busy : hw.txBusy <;>
    simp only [flags, full, empty, busy, Bool.false_eq_true, if_false, if_true] <;> decide

private theorem maskedWord (word : Nat) : u32 (u32 word &&& byteMask) = word &&& byteMask := by
  have fits : u32 word &&& byteMask < modulus32 :=
    Nat.lt_of_le_of_lt Nat.and_le_right (by decide)
  rw [u32Small fits, show byteMask = 2 ^ 8 - 1 from rfl, Nat.and_two_pow_sub_one_eq_mod,
    Nat.and_two_pow_sub_one_eq_mod]
  exact Nat.mod_mod_of_dvd word (by decide)

private def transmit (hw : Registers) (byte : Nat) : Registers :=
  { hw with txFifo := hw.txFifo ++ [byte &&& byteMask], txBusy := true }

private theorem pollTxExecution (hw : Registers) (bytes : Nat) (vs : Locals) (hbytes : aperture ≤ bytes) :
    run uartDevice pollTx (held hw bytes) vs =
      some (if hw.txFull then finish (held hw bytes) (store vs 1 (flags hw)) .next [.readl uartFlags]
        else finish (held (transmit hw (vs 0)) bytes) (store vs 1 (flags hw)) (.returned 0)
          [.readl uartFlags, .writel uartData (vs 0 &&& byteMask)]) := by
  have mapped : 4 ≤ bytes := Nat.le_trans (by decide : 4 ≤ aperture) hbytes
  have written : writel uartDevice (held hw bytes) uartData (vs 0 &&& byteMask) =
      some (held (transmit hw (vs 0)) bytes) := by
    simp [held, uartLive, live, withLock, writel, mmioAllowed, uartDevice, withHardware,
      uartData, transmit, mapped]
  have h0 : (store vs 1 (flags hw)) 0 = vs 0 := by simp [store]
  have h1 : u32 (store vs 1 (flags hw) 1) = u32 (flags hw) := by simp [store, u32Twice]
  simp only [pollTx, run, eval, show u32 uartFlags = uartFlags from rfl, readFlags _ _ hbytes,
    Option.map_some', thenRun, finish, h1, (flagResults hw).1]
  by_cases full : hw.txFull = true
  · simp [full, prepend]
  · simp only [full, if_false, h0, wordOperator, show u32 byteMask = byteMask from rfl, maskedWord,
      show u32 uartData = uartData from rfl, written, Option.map_some']
    rfl

private theorem fullTxPolls (hw : Registers) (budget bytes : Nat) (vs : Locals)
    (hbytes : aperture ≤ bytes) (full : hw.txFull = true) :
    ∃ vs', repeatRun (run uartDevice pollTx) budget (held hw bytes) vs =
      some (finish (held hw bytes) vs' .next (List.replicate budget (.readl uartFlags))) := by
  induction budget generalizing vs with
  | zero => exact ⟨vs, rfl⟩
  | succ budget ih =>
    obtain ⟨vs', hloop⟩ := ih (store vs 1 (flags hw))
    refine ⟨vs', ?_⟩
    rw [repeatRun, pollTxExecution _ _ _ hbytes]
    simp [full, thenRun, finish, hloop, prepend, List.replicate_succ]

private theorem transmitExecution (hw : Registers) (bytes byte : Nat) (hbytes : aperture ≤ bytes) :
    dispatch uartDevice UartOp.transmit.index [byte] (uartLive hw bytes) =
      some (if hw.txFull then
        complete hw bytes (errorCode .timedOut) (List.replicate txAttempts (.readl uartFlags))
      else complete (transmit hw byte) bytes 0 [.readl uartFlags, .writel uartData (byte &&& byteMask)]) := by
  change (thenRun (repeatRun (run uartDevice pollTx) txAttempts (held hw bytes) (localsFrom [byte]))
    (run uartDevice (.fail .timedOut))).bind completeLocked = _
  by_cases full : hw.txFull = true
  · obtain ⟨vs', polled⟩ := fullTxPolls hw txAttempts bytes (localsFrom [byte]) hbytes full
    rw [polled, if_pos full]
    rfl
  · rw [show txAttempts = (txAttempts - 1) + 1 from rfl, repeatRun, pollTxExecution _ _ _ hbytes,
      if_neg full, if_neg full]
    rfl

private theorem receiveExecution (hw : Registers) (bytes : Nat) (hbytes : aperture ≤ bytes) :
    dispatch uartDevice UartOp.receive.index [] (uartLive hw bytes) =
      some (match hw.rxFifo with
        | [] => complete hw bytes (errorCode .again) [.readl uartFlags]
        | word :: rest =>
          complete { hw with rxFifo := rest } bytes (Int.ofNat (word &&& byteMask))
            [.readl uartFlags, .readl uartData]) := by
  change (run uartDevice (uartBody .receive) (held hw bytes) (localsFrom [])).bind completeLocked = _
  have h0 : u32 (store (localsFrom []) 0 (flags hw) 0) = u32 (flags hw) := by simp [store, u32Twice]
  simp only [uartBody, run, eval, show u32 uartFlags = uartFlags from rfl, readFlags _ _ hbytes,
    Option.map_some', thenRun, finish, h0, (flagResults hw).2.1]
  cases h : hw.rxFifo with
  | nil =>
    simp only [List.isEmpty_nil, if_true]
    rfl
  | cons word rest =>
    have mapped : 4 ≤ bytes := Nat.le_trans (by decide : 4 ≤ aperture) hbytes
    have read : readl uartDevice (held hw bytes) uartData =
        some (word, held { hw with rxFifo := rest } bytes) := by
      simp [held, uartLive, live, withLock, readl, mmioAllowed, uartDevice, withHardware,
        uartData, uartFlags, mapped, h]
    simp only [List.isEmpty_cons, Bool.false_eq_true, if_false, show u32 uartData = uartData from rfl,
      read, Option.map_some', store, show (1 == 1 : Bool) = true from rfl, if_true, u32Twice,
      wordOperator, show u32 byteMask = byteMask from rfl, maskedWord]
    rfl

private theorem txEmptyExecution (hw : Registers) (bytes : Nat) (hbytes : aperture ≤ bytes) :
    dispatch uartDevice UartOp.txEmpty.index [] (uartLive hw bytes) =
      some (complete hw bytes (if hw.txBusy then 0 else 1) [.readl uartFlags]) := by
  change (run uartDevice (uartBody .txEmpty) (held hw bytes) (localsFrom [])).bind completeLocked = _
  have h0 : u32 (store (localsFrom []) 0 (flags hw) 0) = u32 (flags hw) := by simp [store, u32Twice]
  simp only [uartBody, run, eval, show u32 uartFlags = uartFlags from rfl, readFlags _ _ hbytes,
    Option.map_some', thenRun, finish, h0, (flagResults hw).2.2]
  rfl

private theorem startupExecution (hw : Registers) (bytes : Nat) (hbytes : aperture ≤ bytes) :
    dispatch uartDevice UartOp.startup.index [] (uartLive hw bytes) =
      some (complete { hw with enabled := true } bytes 0
        [.writel uartControl 0, .writel uartInterruptMask 0, .writel uartIntegerBaud 13,
          .writel uartFractionalBaud 1, .writel uartLineControl 112, .writel uartControl 897]) := by
  have mapped : 60 ≤ bytes := hbytes
  have controlMapped : 52 ≤ bytes := by omega
  have integerBaudMapped : 40 ≤ bytes := by omega
  have fractionalBaudMapped : 44 ≤ bytes := by omega
  have lineControlMapped : 48 ≤ bytes := by omega
  change (run uartDevice (uartBody .startup) (held hw bytes) (localsFrom [])).bind completeLocked = _
  simp [uartBody, run, eval, u32, modulus32, thenRun, finish, prepend, completeLocked,
    release, complete, completed, held, uartLive, live, withLock, withHardware, writel, mmioAllowed,
    uartDevice, uartControl, uartData, uartInterruptMask, uartIntegerBaud, uartFractionalBaud,
    uartLineControl, mapped, controlMapped, integerBaudMapped, fractionalBaudMapped, lineControlMapped]

private theorem shutdownExecution (hw : Registers) (bytes : Nat) (hbytes : aperture ≤ bytes) :
    dispatch uartDevice UartOp.shutdown.index [] (uartLive hw bytes) =
      some (complete { hw with enabled := false } bytes 0 [.writel uartControl 0]) := by
  have mapped : 52 ≤ bytes := Nat.le_trans (by decide : 52 ≤ aperture) hbytes
  change (run uartDevice (uartBody .shutdown) (held hw bytes) (localsFrom [])).bind completeLocked = _
  simp [uartBody, run, eval, u32, modulus32, thenRun, finish, prepend, completeLocked, release,
    complete, completed, held, uartLive, live, withLock, withHardware, writel, mmioAllowed,
    uartDevice, uartControl, uartData, mapped]

theorem callbackFunctionality (hw : Registers) (bytes byte : Nat) (op : UartOp)
    (hbytes : aperture ≤ bytes) :
    ∃ out, dispatch uartDevice op.index [byte] (uartLive hw bytes) = some out ∧
      Satisfies op byte (port hw) out.result (port out.after.hardware) := by
  cases op with
  | transmit =>
    refine ⟨_, transmitExecution hw bytes byte hbytes, ?_⟩
    cases h : hw.txFull <;> simp [h, Satisfies, complete, completed, port, uartLive, live, transmit]
  | receive =>
    refine ⟨_, receiveExecution hw bytes hbytes, ?_⟩
    cases h : hw.rxFifo <;> simp [h, Satisfies, complete, completed, port, uartLive, live]
  | txEmpty => exact ⟨_, txEmptyExecution hw bytes hbytes, rfl, rfl⟩
  | startup => exact ⟨_, startupExecution hw bytes hbytes, rfl, rfl⟩
  | shutdown => exact ⟨_, shutdownExecution hw bytes hbytes, rfl, rfl⟩

theorem loweredCallbackFunctionality (hw : Registers) (bytes byte : Nat) (op : UartOp)
    (hbytes : aperture ≤ bytes) :
    ∃ out, cDispatch uartDevice op.index [byte] (uartLive hw bytes) = some out ∧
      Satisfies op byte (port hw) out.result (port out.after.hardware) := by
  rw [dispatchEquivalence]
  exact callbackFunctionality hw bytes byte op hbytes

theorem uartFullTxTimesOutWithoutAWrite :
    (dispatch uartDevice UartOp.transmit.index [65] (uartLive ⟨true, [], [], false, true⟩ aperture)).map
      (fun x => (x.result, x.events)) =
    some (errorCode .timedOut, .lock :: List.replicate 16 (.readl uartFlags) ++ [.unlock]) := by
  rfl

theorem uartRxConsumesOneWord :
    (dispatch uartDevice UartOp.receive.index [] (uartLive ⟨false, [65, 66], [], false, true⟩ aperture)).map
      (fun x => (x.result, x.after.hardware.rxFifo)) = some (65, [66]) := by
  rfl

end Driver.Uart
