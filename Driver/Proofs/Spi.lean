import Driver.Targets

namespace Driver.Spi

open Hardware.PollingSPI

def spiLive : Registers → Nat → KernelState Registers := live Targets.spi.platformDriver.operations

private def held (delay word bytes : Nat) : KernelState Registers :=
  withLock (spiLive ⟨delay, word⟩ bytes) .held

private theorem byteFits (word : Nat) : word &&& byteMask < modulus32 :=
  Nat.lt_of_le_of_lt Nat.and_le_right (by decide)

private theorem readyPoll (word bytes : Nat) (vs : Locals)
    (hbytes : aperture ≤ bytes) (hword : word < modulus32) :
    run spiDevice pollByte (held 0 word bytes) vs =
      some (finish (held 0 word bytes) (store (store vs 1 1) 2 word)
        (.returned (Int.ofNat (word &&& byteMask))) [.readl spiStatus, .readl spiData]) := by
  have status : readl spiDevice (held 0 word bytes) spiStatus = some (1, held 0 word bytes) := by
    simp [held, spiLive, live, withLock, readl, mmioAllowed, spiDevice, withHardware, spiStatus,
      show 8 ≤ bytes from hbytes]
  have data : readl spiDevice (held 0 word bytes) spiData = some (word, held 0 word bytes) := by
    have mapped : 4 ≤ bytes := Nat.le_trans (by decide : 4 ≤ aperture) hbytes
    simp [held, spiLive, live, withLock, readl, mmioAllowed, spiDevice, withHardware, spiData, spiStatus,
      mapped]
  have ready : isTrue (wordOperator .bitAnd (u32 (store vs 1 1 1)) (u32 1)) = true := by
    simp [store]
    rfl
  have result : wordOperator .bitAnd (u32 (store (store vs 1 1) 2 word 2)) (u32 byteMask) =
      word &&& byteMask := by
    simp [wordOperator, store, u32Twice, u32Small hword, show u32 byteMask = byteMask from rfl,
      u32Small (byteFits word)]
  simp only [pollByte, run, eval, show u32 spiStatus = spiStatus from rfl, status,
    show u32 spiData = spiData from rfl, data, Option.map_some', thenRun, finish, ready, if_true, result]
  rfl

private theorem busyPoll (delay word bytes : Nat) (vs : Locals) (hbytes : aperture ≤ bytes) :
    run spiDevice pollByte (held (delay + 1) word bytes) vs =
      some (finish (held delay word bytes) (store vs 1 0) .next [.readl spiStatus]) := by
  have status : readl spiDevice (held (delay + 1) word bytes) spiStatus =
      some (0, held delay word bytes) := by
    simp [held, spiLive, live, withLock, readl, mmioAllowed, spiDevice, withHardware, spiStatus,
      show 8 ≤ bytes from hbytes]
  have busy : isTrue (wordOperator .bitAnd (u32 (store vs 1 0 1)) (u32 1)) = false := by
    simp [store]
    rfl
  simp only [pollByte, run, eval, show u32 spiStatus = spiStatus from rfl, status,
    Option.map_some', thenRun, finish, busy, Bool.false_eq_true, if_false]
  rfl

private def pollTrace (budget delay : Nat) : List Event :=
  if delay < budget then List.replicate (delay + 1) (.readl spiStatus) ++ [.readl spiData]
  else List.replicate budget (.readl spiStatus)

private theorem pollLoop (budget delay word bytes : Nat) (vs : Locals)
    (hbytes : aperture ≤ bytes) (hword : word < modulus32) :
    ∃ vs', repeatRun (run spiDevice pollByte) budget (held delay word bytes) vs =
      some (finish (held (delay - budget) word bytes) vs'
        (if delay < budget then .returned (Int.ofNat (word &&& byteMask)) else .next)
        (pollTrace budget delay)) := by
  induction budget generalizing delay vs with
  | zero => exact ⟨vs, by simp [repeatRun, pollTrace]⟩
  | succ budget ih =>
    cases delay with
    | zero =>
      refine ⟨store (store vs 1 1) 2 word, ?_⟩
      rw [repeatRun, readyPoll _ _ _ hbytes hword]
      simp [thenRun, finish, pollTrace]
    | succ delay =>
      obtain ⟨vs', hloop⟩ := ih delay (store vs 1 0)
      refine ⟨vs', ?_⟩
      rw [repeatRun, busyPoll _ _ _ _ hbytes]
      simp only [thenRun, finish, hloop, Option.map_some', prepend, Nat.succ_sub_succ_eq_sub,
        Nat.succ_lt_succ_iff]
      by_cases ready : delay < budget <;>
        simp [pollTrace, ready, List.replicate_succ]

private theorem callbackExecution (delay old bytes byte : Nat)
    (hbytes : aperture ≤ bytes) (hbyte : byte < modulus32) :
    dispatch spiDevice SpiOp.transferByte.index [byte] (spiLive ⟨delay, old⟩ bytes) =
      some (completed (spiLive ⟨delay - spiAttempts, byte &&& byteMask⟩ bytes)
        (if delay < spiAttempts then Int.ofNat (byte &&& byteMask) else errorCode .timedOut)
        (.lock :: .writel spiData (byte &&& byteMask) :: pollTrace spiAttempts delay ++ [.unlock])) := by
  have written : writel spiDevice (held delay old bytes) spiData (byte &&& byteMask) =
      some (held delay (byte &&& byteMask) bytes) := by
    have mapped : 4 ≤ bytes := Nat.le_trans (by decide : 4 ≤ aperture) hbytes
    simp [held, spiLive, live, withLock, writel, mmioAllowed, spiDevice, withHardware, spiData, mapped]
  obtain ⟨vs', hloop⟩ := pollLoop spiAttempts delay (byte &&& byteMask) bytes
    (localsFrom [byte]) hbytes (byteFits byte)
  change (run spiDevice (spiBody .transferByte) (held delay old bytes) (localsFrom [byte])).bind
    completeLocked = _
  simp only [spiBody, run, eval, wordOperator, show localsFrom [byte] 0 = byte from rfl, u32Small hbyte,
    show u32 spiData = spiData from rfl, show u32 byteMask = byteMask from rfl, u32Small (byteFits byte),
    written, Option.map_some', thenRun, finish, show u32 spiAttempts = spiAttempts from rfl, hloop]
  by_cases ready : delay < spiAttempts <;>
    simp [ready, thenRun, finish, completeLocked, prepend, completed, held, spiLive, withLock, live,
      release, Nat.and_assoc]

theorem callbackFunctionality (hw : Registers) (bytes byte : Nat) (op : SpiOp)
    (hbytes : aperture ≤ bytes) (hbyte : byte < modulus32) :
    ∃ out, dispatch spiDevice op.index [byte] (spiLive hw bytes) = some out ∧
      Satisfies op spiAttempts hw.delay byte out.result := by
  obtain ⟨delay, old⟩ := hw
  cases op
  refine ⟨_, callbackExecution delay old bytes byte hbytes hbyte, ?_⟩
  by_cases ready : delay < spiAttempts <;> simp [Satisfies, completed, ready]

theorem loweredCallbackFunctionality (hw : Registers) (bytes byte : Nat) (op : SpiOp)
    (hbytes : aperture ≤ bytes) (hbyte : byte < modulus32) :
    ∃ out, cDispatch spiDevice op.index [byte] (spiLive hw bytes) = some out ∧
      Satisfies op spiAttempts hw.delay byte out.result := by
  rw [dispatchEquivalence]
  exact callbackFunctionality hw bytes byte op hbytes hbyte

def spiCall (delay byte : Nat) : Option (Execution Registers) :=
  dispatch spiDevice SpiOp.transferByte.index [byte] (spiLive ⟨delay, 0⟩ aperture)

theorem spiReadyOnLastPoll : (spiCall 15 165).map Execution.result = some 165 := by
  rfl

theorem spiBudgetExhaustion : (spiCall 16 165).map (fun x => (x.result, x.events)) =
    some (errorCode .timedOut, .lock :: .writel 0 165 :: List.replicate 16 (.readl 4) ++ [.unlock]) := by
  rfl

end Driver.Spi
