import Driver.Drivers.OHCI
import Driver.Linux.Usb

namespace Driver.Ohci

open Hardware Usb Linux.Usb

def usbLive (hw : OHCI.Registers) (bytes : Nat) : KernelState OHCI.Registers :=
  rootHubLive rootPortBody hw bytes

private theorem addressEval (vs : Locals) (port : Nat)
    (hport : port ≤ OHCI.maxPorts) (h0 : vs 0 = port) :
    eval vs portStatusAddress = OHCI.portOffset port := by
  have hp : port < modulus32 := Nat.lt_of_le_of_lt hport (by decide)
  have hmul : 4 * port < modulus32 := by
    unfold OHCI.maxPorts at hport
    unfold modulus32
    omega
  have hadd : OHCI.firstPortStatus - 4 + 4 * port < modulus32 := by
    unfold OHCI.maxPorts at hport
    unfold OHCI.firstPortStatus modulus32
    omega
  simp only [portStatusAddress, OHCI.portOffset, eval, wordOperator, unsignedArithmetic, h0,
    u32Small hp, show u32 4 = 4 from rfl,
    show u32 (OHCI.firstPortStatus - 4) = OHCI.firstPortStatus - 4 from rfl,
    u32Small hmul, u32Small hadd]

private theorem maskEval (vs : Locals) (feature : Nat)
    (hfeature : feature ≤ lastChangeFeature) (h2 : vs 2 = feature) :
    eval vs (.bin .shiftL (.imm 1) (.var 2)) = 2 ^ feature := by
  have hf : feature < 32 := Nat.lt_of_le_of_lt hfeature (by decide)
  have hword : feature < modulus32 := Nat.lt_trans hf (by decide)
  have hmask : 2 ^ feature < modulus32 := Nat.pow_lt_pow_of_lt (by decide) hf
  simp only [eval, wordOperator, h2, u32Small hword, show u32 1 = 1 from rfl, if_pos hf,
    Nat.one_shiftLeft, u32Small hmask]

theorem portOffsetInWindow (port : Nat) (hp : port ≤ OHCI.maxPorts) :
    OHCI.portOffset port % 4 = 0 ∧ OHCI.portOffset port + 4 ≤ OHCI.requiredBytes := by
  unfold OHCI.maxPorts at hp
  unfold OHCI.portOffset OHCI.requiredBytes OHCI.firstPortStatus OHCI.maxPorts
  omega

private theorem decodePortOffset (port count : Nat) (hp : 0 < port ∧ port ≤ count) :
    OHCI.decodePort count (OHCI.portOffset port) = some port := by
  have hindex : (OHCI.portOffset port - (OHCI.firstPortStatus - 4)) / 4 = port := by
    unfold OHCI.portOffset
    omega
  simp [OHCI.decodePort, hindex, hp.1, hp.2]

private theorem mappedPort (hw : OHCI.Registers) (bytes port : Nat)
    (hbytes : OHCI.requiredBytes ≤ bytes) (hp : port ≤ OHCI.maxPorts) :
    mmioAllowed (withLock (usbLive hw bytes) .held) (OHCI.portOffset port) = true := by
  have ⟨halign, hsize⟩ := portOffsetInWindow port hp
  change ((OHCI.portOffset port % 4 == 0) && decide (OHCI.portOffset port + 4 ≤ bytes)) = true
  simp [halign, Nat.le_trans hsize hbytes]

private theorem readPort (hw : OHCI.Registers) (bytes port : Nat)
    (hbytes : OHCI.requiredBytes ≤ bytes) (hcount : hw.portCount ≤ OHCI.maxPorts)
    (hp : 0 < port ∧ port ≤ hw.portCount) :
    readl OHCI.device (withLock (usbLive hw bytes) .held) (OHCI.portOffset port) =
      some ((hw.portStatus port).toNat, withLock (usbLive hw bytes) .held) := by
  rw [readl, if_pos (mappedPort hw bytes port hbytes (Nat.le_trans hp.2 hcount))]
  change ((OHCI.decodePort hw.portCount (OHCI.portOffset port)).map _).map _ = _
  rw [decodePortOffset port hw.portCount hp]
  rfl

private theorem supportedChangeMask (feature : Nat) (hf : firstChangeFeature ≤ feature ∧ feature ≤ lastChangeFeature) :
    (2 ^ feature) &&& OHCI.changeBits = 2 ^ feature := by
  have h : feature = 16 ∨ feature = 17 ∨ feature = 18 ∨ feature = 19 ∨ feature = 20 := by
    unfold firstChangeFeature lastChangeFeature at hf
    omega
  rcases h with rfl | rfl | rfl | rfl | rfl <;> decide

private theorem writePortChange (hw : OHCI.Registers) (bytes port feature : Nat)
    (hbytes : OHCI.requiredBytes ≤ bytes) (hcount : hw.portCount ≤ OHCI.maxPorts)
    (hp : 0 < port ∧ port ≤ hw.portCount) (hf : firstChangeFeature ≤ feature ∧ feature ≤ lastChangeFeature) :
    writel OHCI.device (withLock (usbLive hw bytes) .held) (OHCI.portOffset port) (2 ^ feature) =
      some (withLock (usbLive (OHCI.clearChangeBits hw port (BitVec.ofNat 32 (2 ^ feature))) bytes) .held) := by
  rw [writel, if_pos (mappedPort hw bytes port hbytes (Nat.le_trans hp.2 hcount))]
  change (if (2 ^ feature) &&& OHCI.changeBits = 2 ^ feature then
    (OHCI.decodePort hw.portCount (OHCI.portOffset port)).map _ else none).map _ = _
  rw [if_pos (supportedChangeMask feature hf), decodePortOffset port hw.portCount hp]
  rfl

def expectedExecution (hw : OHCI.Registers) (bytes : Nat) (op : RootPortOp) (port feature : Nat) :
    Execution OHCI.Registers :=
  if validRequest op hw.portCount port feature then
    match op with
    | .getStatus => completed (usbLive hw bytes) (Int.ofNat (hw.portStatus port).toNat)
        [.lock, .readl (OHCI.portOffset port), .unlock]
    | .acknowledgeChange =>
      let mask := 2 ^ feature
      let updated := OHCI.clearChangeBits hw port (BitVec.ofNat 32 mask)
      completed (usbLive updated bytes) 0 [.lock, .writel (OHCI.portOffset port) mask, .unlock]
  else completed (usbLive hw bytes) (errorCode .pipe) []

private theorem acceptedExecution (hw : OHCI.Registers) (bytes : Nat) (op : RootPortOp)
    (port feature : Nat) (hbytes : OHCI.requiredBytes ≤ bytes) (hcount : hw.portCount ≤ OHCI.maxPorts)
    (h : validRequest op hw.portCount port feature = true) :
    runLocked OHCI.device (rootPortBody op) (usbLive hw bytes)
        (requestLocals op port hw.portCount feature) =
      some (expectedExecution hw bytes op port feature) := by
  have takeLock : acquire (usbLive hw bytes) = some (withLock (usbLive hw bytes) .held) := rfl
  have dropLock (state : OHCI.Registers) :
      release (withLock (usbLive state bytes) .held) = some (usbLive state bytes) := rfl
  simp only [expectedExecution, if_pos h]
  cases op with
  | getStatus =>
    simp only [validRequest, Bool.and_true, decide_eq_true_eq] at h
    have ofs := addressEval (requestLocals .getStatus port hw.portCount feature) port (Nat.le_trans h.2 hcount) rfl
    have read := readPort hw bytes port hbytes hcount h
    have hword := u32Small (hw.portStatus port).isLt
    simp only [runLocked, takeLock, Option.bind_eq_bind, Option.some_bind, rootPortBody, run, thenRun, ofs,
      read, Option.map_some', finish, eval, store, show (2 == 2 : Bool) = true from rfl, if_true, hword,
      prepend, completeLocked, dropLock] <;> rfl
  | acknowledgeChange =>
    simp only [validRequest, Bool.and_eq_true, decide_eq_true_eq] at h
    have ofs := addressEval (requestLocals .acknowledgeChange port hw.portCount feature) port
      (Nat.le_trans h.1.2 hcount) rfl
    have mask := maskEval (requestLocals .acknowledgeChange port hw.portCount feature) feature h.2.2 rfl
    have write := writePortChange hw bytes port feature hbytes hcount h.1 h.2
    simp only [runLocked, takeLock, Option.bind_eq_bind, Option.some_bind, rootPortBody, run, thenRun, ofs,
      mask, write, Option.map_some', finish, prepend, completeLocked, dropLock] <;> rfl

/-- Invalid requests stall before locking. Valid requests touch one aligned port register. -/
theorem callbackExecution (hw : OHCI.Registers) (bytes : Nat) (op : RootPortOp) (port feature : Nat)
    (hbytes : OHCI.requiredBytes ≤ bytes) (hcount : hw.portCount ≤ OHCI.maxPorts)
    (hport : port < modulus32) (hfeature : feature < modulus32) :
    runCallback OHCI.device (rootPortCallback op (rootPortBody op))
        [port, hw.portCount, feature] (usbLive hw bytes) =
      some (expectedExecution hw bytes op port feature) := by
  rw [runRootPortGuard _ _ _ _ _ _ _ hport (Nat.lt_of_le_of_lt hcount (by decide)) hfeature]
  by_cases h : validRequest op hw.portCount port feature = true
  · simpa only [if_pos h] using acceptedExecution hw bytes op port feature hbytes hcount h
  · simp [expectedExecution, h]

private theorem clearOnlySelectedBit (hw : OHCI.Registers) (port feature i bitIndex : Nat)
    (hf : feature ≤ lastChangeFeature) :
    ((OHCI.clearChangeBits hw port (BitVec.ofNat 32 (2 ^ feature))).portStatus i).getLsbD bitIndex =
      if i = port ∧ bitIndex = feature then false else (hw.portStatus i).getLsbD bitIndex := by
  by_cases hi : i = port
  · subst i
    by_cases hb : bitIndex < 32
    · have maskBit : (BitVec.ofNat 32 (2 ^ feature)).getLsbD bitIndex = decide (bitIndex = feature) := by
        rw [BitVec.getLsbD_ofNat, Nat.testBit_two_pow]
        simp [hb, eq_comm]
      simp only [OHCI.clearChangeBits, if_pos rfl, if_true, true_and]
      rw [BitVec.getLsbD_and, BitVec.getLsbD_not, maskBit]
      by_cases heq : bitIndex = feature <;> simp [heq, hb]
    · have hne : bitIndex ≠ feature := by
        unfold lastChangeFeature at hf
        omega
      simp [OHCI.clearChangeBits, hne, BitVec.getLsbD_ge, Nat.le_of_not_gt hb]
  · simp [OHCI.clearChangeBits, hi]

theorem expectedSatisfies (hw : OHCI.Registers) (bytes : Nat) (op : RootPortOp) (port feature : Nat) :
    let out := expectedExecution hw bytes op port feature
    Satisfies op hw.portCount port feature hw.portStatus out.result out.after.hardware.portStatus := by
  by_cases h : validRequest op hw.portCount port feature = true
  · simp only [expectedExecution, Satisfies, if_pos h]
    cases op with
    | getStatus => exact ⟨rfl, rfl⟩
    | acknowledgeChange =>
      simp only [validRequest, Bool.and_eq_true, decide_eq_true_eq] at h
      exact ⟨rfl, fun i bitIndex => clearOnlySelectedBit hw port feature i bitIndex h.2.2⟩
  · simp [expectedExecution, Satisfies, h, completed, usbLive, rootHubLive, live]

/-- Both the generator and the compiler-correctness proof consume this certified program. -/
def driver : RootHubDriver OHCI.rootHub where
  body := rootPortBody
  valid := by
    intro hw bytes op port feature hbytes hcount hvalid
    exact ⟨expectedExecution hw bytes op port feature,
      acceptedExecution hw bytes op port feature hbytes hcount hvalid,
      expectedSatisfies hw bytes op port feature⟩

theorem loweredCallbackFunctionality (hw : OHCI.Registers) (bytes : Nat) (op : RootPortOp) (port feature : Nat)
    (hbytes : OHCI.requiredBytes ≤ bytes) (hcount : hw.portCount ≤ OHCI.maxPorts)
    (hport : port < modulus32) (hfeature : feature < modulus32) :
    ∃ out, cCall OHCI.device (lowerCallback (driver.callback op)) [port, hw.portCount, feature] (usbLive hw bytes) =
      some out ∧ Satisfies op hw.portCount port feature hw.portStatus out.result out.after.hardware.portStatus :=
  driver.loweredCorrect hw bytes op port feature hbytes hcount hport hfeature

end Driver.Ohci
