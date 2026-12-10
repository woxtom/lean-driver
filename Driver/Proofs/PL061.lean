import Driver.Targets
import Driver.Proofs.Equivalence

namespace Driver.Gpio

open Hardware

def pl061Table : List Callback := Targets.gpio.platformDriver.operations

def pl061Live : PL061.Registers → Nat → KernelState PL061.Registers := live pl061Table

def pl061Call (op : GpioOp) (pin : Nat) (high : Bool) (s : KernelState PL061.Registers) :
    Option (Execution PL061.Registers) :=
  dispatch PL061.device op.index [pin, bit high] s

private theorem pl061CallRunsBoundCallback (hw : PL061.Registers) (bytes : Nat)
    (op : GpioOp) (pin : Nat) (high : Bool) :
    pl061Call op pin high (pl061Live hw bytes) =
      runCallback PL061.device (Linux.Gpio.callback PL061.lineCount op (pl061Body op))
        [pin, bit high] (pl061Live hw bytes) := by
  cases op <;> rfl

def pinMask (pin : Nat) : Nat := 1 <<< pin
def dataOffset (pin : Nat) : Nat := pinMask pin <<< PL061.dataShift

private theorem gpioGuard (op : GpioOp) (pin : Nat) (high : Bool) (s : KernelState PL061.Registers) :
    runCallback PL061.device (Linux.Gpio.callback PL061.lineCount op (pl061Body op)) [pin, bit high] s =
      if u32 pin < PL061.lineCount then
        runLocked PL061.device (pl061Body op) s (localsFrom ([pin, bit high].take op.argc))
      else some (completed s (errorCode .invalid) []) := by
  have h1 : localsFrom [pin] 0 = pin := rfl
  have h2 : localsFrom [pin, bit high] 0 = pin := rfl
  cases op <;>
    simp [runCallback, Linux.Gpio.callback, GpioOp.argc, initialLocals, eval, wordOperator, isTrueBit,
      show u32 PL061.lineCount = PL061.lineCount from rfl, h1, h2]

theorem invalidPinHasNoEffect (hw : PL061.Registers) (bytes : Nat) (op : GpioOp)
    (pin : Nat) (high : Bool) (hbad : PL061.lineCount ≤ pin) (hsize : pin < modulus32) :
    pl061Call op pin high (pl061Live hw bytes) =
      some (completed (pl061Live hw bytes) (errorCode .invalid) []) := by
  rw [pl061CallRunsBoundCallback, gpioGuard, u32Small hsize, if_neg (Nat.not_lt.mpr hbad)]

theorem validPinCases (pin : Nat) (h : pin < PL061.lineCount) :
    pin = 0 ∨ pin = 1 ∨ pin = 2 ∨ pin = 3 ∨ pin = 4 ∨ pin = 5 ∨ pin = 6 ∨ pin = 7 := by
  unfold PL061.lineCount at h
  omega

theorem pinMaskAndAddressAreSafe (pin : Nat) (h : pin < PL061.lineCount) :
    pin < 32 ∧ (0 < pinMask pin ∧ pinMask pin < 256) ∧
    (4 ≤ dataOffset pin ∧ dataOffset pin ≤ 512) ∧
    dataOffset pin % 4 = 0 ∧ dataOffset pin + 4 ≤ PL061.requiredBytes ∧
    PL061.decode (dataOffset pin) = some (.data (pinMask pin)) := by
  rcases validPinCases pin h with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
    refine ⟨by decide, ⟨by decide, by decide⟩, ⟨by decide, by decide⟩, rfl, by decide, rfl⟩

def wordInMmio (bytes offset : Nat) : Prop := offset % 4 = 0 ∧ offset + 4 ≤ bytes

theorem directionWordIsMapped (bytes : Nat) (h : PL061.requiredBytes ≤ bytes) :
    wordInMmio bytes PL061.directionOffset := ⟨rfl, h⟩

theorem dataWordIsMapped (bytes pin : Nat) (hb : PL061.requiredBytes ≤ bytes)
    (hp : pin < PL061.lineCount) : wordInMmio bytes (dataOffset pin) :=
  let ⟨_, _, _, halign, hsize, _⟩ := pinMaskAndAddressAreSafe pin hp
  ⟨halign, Nat.le_trans hsize hb⟩

theorem mmioOnLockedChip (chip : List Callback) (hw : State) (bytes offset : Nat)
    (h : wordInMmio bytes offset) : mmioAllowed (withLock (live chip hw bytes) .held) offset = true := by
  change ((offset % 4 == 0) && decide (offset + 4 ≤ bytes)) = true
  simp [h.1, h.2]

theorem readlLocked (chip : List Callback) (hw : PL061.Registers) (bytes offset : Nat)
    (reg : PL061.Address) (h : wordInMmio bytes offset) (hdecode : PL061.decode offset = some reg) :
    readl PL061.device (withLock (live chip hw bytes) .held) offset =
      some (PL061.readRegister hw reg, withLock (live chip hw bytes) .held) := by
  rw [readl, if_pos (mmioOnLockedChip chip hw bytes offset h)]
  change (observe PL061.read32 hw offset).map
    (fun (v, current) => (v, withHardware (withLock (live chip hw bytes) .held) current)) = _
  rw [observe, PL061.read32, hdecode]
  rfl

theorem writelLocked (chip : List Callback) (hw : PL061.Registers) (bytes offset : Nat)
    (reg : PL061.Address) (value : Nat) (h : wordInMmio bytes offset)
    (hdecode : PL061.decode offset = some reg) :
    writel PL061.device (withLock (live chip hw bytes) .held) offset value =
      some (withLock (live chip (PL061.writeRegister hw reg value) bytes) .held) := by
  rw [writel, if_pos (mmioOnLockedChip chip hw bytes offset h)]
  change ((PL061.decode offset).map (fun r => PL061.writeRegister hw r value)).map
    (withHardware (withLock (live chip hw bytes) .held)) = _
  rw [hdecode]
  rfl

def levelWord (pin : Nat) (high : Bool) : Nat := if high then pinMask pin else 0
def directionWord (hw : PL061.Registers) : Nat := PL061.readRegister hw .direction

theorem directionWordFitsByte (hw : PL061.Registers) : directionWord hw < 256 := by
  change hw.directions &&& PL061.gpioBits < 256
  exact Nat.lt_of_le_of_lt Nat.and_le_right (by decide)

theorem byteFitsU32 {n : Nat} (h : n < 256) : u32 n = n :=
  u32Small (Nat.lt_trans h (by decide))

def updateLine (hw : PL061.Registers) (pin : Nat) (high : Bool) : PL061.Registers :=
  PL061.writeRegister hw (.data (pinMask pin)) (levelWord pin high)

def complete (hw : PL061.Registers) (bytes : Nat) (res : Int) (accesses : List Event) :
    Execution PL061.Registers := completed (pl061Live hw bytes) res (.lock :: accesses ++ [.unlock])

/-- The normal form of each callback exposes its entire MMIO trace. -/
def callbackEffect (hw : PL061.Registers) (bytes : Nat) (op : GpioOp) (pin : Nat) (high : Bool) :
    Execution PL061.Registers :=
  let m := pinMask pin
  let direction := PL061.directionOffset
  let data := dataOffset pin
  let w := directionWord hw
  match op with
  | .getDirection => complete hw bytes (if w &&& m == 0 then 1 else 0) [.readl direction]
  | .directionInput =>
    let written := w &&& not32 m
    complete (PL061.writeRegister hw .direction written) bytes 0
      [.readl direction, .writel direction written]
  | .directionOutput =>
    let written := w ||| m
    let output := PL061.writeRegister hw .direction written
    complete (updateLine output pin high) bytes 0
      [.readl direction, .writel direction written, .writel data (levelWord pin high)]
  | .get => complete hw bytes (if hw.levels &&& m == 0 then 0 else 1) [.readl data]
  | .setLevel => complete (updateLine hw pin high) bytes 0 [.writel data (levelWord pin high)]

theorem positiveWord (n : Nat) :
    Int.ofNat (bit (decide (0 < n))) = (if n == 0 then 0 else 1) := by
  by_cases h : n = 0
  · subst n; rfl
  · simp [bit, h, Nat.pos_of_ne_zero h]

theorem bitAsInt (b : Bool) : Int.ofNat (bit b) = (if b then 1 else 0) := by
  cases b <;> rfl

theorem callbackExecution (hw : PL061.Registers) (bytes : Nat) (op : GpioOp) (pin : Nat) (high : Bool)
    (hb : PL061.requiredBytes ≤ bytes) (hp : pin < PL061.lineCount) :
    pl061Call op pin high (pl061Live hw bytes) = some (callbackEffect hw bytes op pin high) := by
  obtain ⟨hshift, ⟨_, hmask⟩, ⟨_, hoffset⟩, _, _, hdecode⟩ := pinMaskAndAddressAreSafe pin hp
  have hdir := directionWordIsMapped bytes hb
  have hdata := dataWordIsMapped bytes pin hb hp
  have hdirDecode : PL061.decode PL061.directionOffset = some .direction := rfl
  have hpinWord : u32 pin = pin := u32Small (Nat.lt_trans hshift (by decide))
  have hmaskWord : u32 (1 <<< pin) = pinMask pin := byteFitsU32 hmask
  have hmaskFit : u32 (pinMask pin) = pinMask pin := byteFitsU32 hmask
  have hdataWord : u32 (pinMask pin <<< PL061.dataShift) = dataOffset pin :=
    u32Small (Nat.lt_of_le_of_lt hoffset (by decide))
  have hword := directionWordFitsByte hw
  have hdirWord := byteFitsU32 hword
  have hreadDir : readl PL061.device (withLock (pl061Live hw bytes) .held) PL061.directionOffset =
      some (directionWord hw, withLock (pl061Live hw bytes) .held) :=
    readlLocked pl061Table hw bytes _ _ hdir hdirDecode
  have hreadData : readl PL061.device (withLock (pl061Live hw bytes) .held) (dataOffset pin) =
      some (hw.levels &&& pinMask pin, withLock (pl061Live hw bytes) .held) :=
    readlLocked pl061Table hw bytes _ _ hdata hdecode
  have hwriteDir (r : PL061.Registers) (v : Nat) :
      writel PL061.device (withLock (pl061Live r bytes) .held) PL061.directionOffset v =
      some (withLock (pl061Live (PL061.writeRegister r .direction v) bytes) .held) :=
    writelLocked pl061Table r bytes _ _ v hdir hdirDecode
  have hwriteData (r : PL061.Registers) (v : Nat) :
      writel PL061.device (withLock (pl061Live r bytes) .held) (dataOffset pin) v =
      some (withLock (pl061Live (PL061.writeRegister r (.data (pinMask pin)) v) bytes) .held) :=
    writelLocked pl061Table r bytes _ _ v hdata hdecode
  have hacquire : acquire (pl061Live hw bytes) = some (withLock (pl061Live hw bytes) .held) := rfl
  have hrelease (r : PL061.Registers) : release (withLock (pl061Live r bytes) .held) =
      some (pl061Live r bytes) := rfl
  have harg1 : localsFrom ([pin, bit high].take 1) 0 = pin := rfl
  have harg2 : localsFrom ([pin, bit high].take 2) 0 = pin := rfl
  have hval : localsFrom ([pin, bit high].take 2) 1 = bit high := rfl
  have hlow (n : Nat) : u32 (n &&& pinMask pin) = n &&& pinMask pin :=
    byteFitsU32 (Nat.lt_of_le_of_lt Nat.and_le_right hmask)
  have hclear : u32 (directionWord hw &&& not32 (pinMask pin)) = _ :=
    byteFitsU32 (Nat.lt_of_le_of_lt Nat.and_le_left hword)
  have hset : u32 (directionWord hw ||| pinMask pin) = _ :=
    byteFitsU32 (Nat.or_lt_two_pow (n := 8) hword hmask)
  have hnot : u32 (not32 (pinMask pin)) = not32 (pinMask pin) :=
    u32Small (Nat.xor_lt_two_pow (n := 32) (Nat.lt_trans hmask (by decide)) (by decide))
  have hbitWord : u32 (bit high) = bit high := by cases high <;> rfl
  rw [pl061CallRunsBoundCallback, gpioGuard, hpinWord, if_pos hp]
  cases op
  all_goals
    simp only [runLocked, hacquire, Option.bind_eq_bind, Option.some_bind, run, pl061Body, GpioOp.argc,
      withMask, dirReg, dataReg, pinExpr, valueExpr, mask, word, writeLevel, eval, wordOperator, hpinWord,
      harg1, harg2, hval, hshift, hmaskWord, hmaskFit, hdataWord, thenRun, finish, prepend,
      store, show (2 == 2 : Bool) = true from rfl, show (1 == 2 : Bool) = false from rfl,
      show (3 == 2 : Bool) = false from rfl, show (2 == 3 : Bool) = false from rfl,
      show (3 == 3 : Bool) = true from rfl, Bool.false_eq_true, ↓reduceIte, show u32 1 = 1 from rfl,
      show u32 0 = 0 from rfl, show u32 PL061.directionOffset = PL061.directionOffset from rfl,
      show u32 PL061.dataShift = PL061.dataShift from rfl, if_pos (by decide : PL061.dataShift < 32),
      hreadDir, hreadData, hwriteDir, hwriteData, Option.map_some', u32Twice, hdirWord,
      hlow, hnot, hclear, hset, hbitWord, isTrueBit, List.nil_append, List.cons_append,
      completeLocked, hrelease, callbackEffect, complete, updateLine, levelWord]
    first
    | rfl
    | cases high <;>
        (try simp only [isTrueBit, hdirWord, hlow, hclear, hset, u32Twice, Option.bind_eq_bind,
          Option.some_bind, Option.map_some', prepend, Function.comp_apply, hrelease,
          Bool.false_eq_true, ↓reduceIte]) <;>
        first | rfl | rw [positiveWord] | rw [bitAsInt]

def safeAccess (bytes : Nat) : Event → Prop
  | .readl offset => wordInMmio bytes offset
  | .writel offset value => wordInMmio bytes offset ∧ value < 256
  | .lock | .unlock => False

theorem callbacksPairLocksAndStayInMmio (hw : PL061.Registers) (bytes : Nat) (op : GpioOp)
    (pin : Nat) (high : Bool) (hb : PL061.requiredBytes ≤ bytes) (hp : pin < PL061.lineCount) :
    ∃ executed accesses,
      pl061Call op pin high (pl061Live hw bytes) = some executed ∧
      executed.after.lock = .idle ∧
      executed.after.resources = [.registeredOps pl061Table, .mmioMapping bytes, .privateState] ∧
      executed.events = .lock :: accesses ++ [.unlock] ∧
      ∀ e ∈ accesses, safeAccess bytes e := by
  have hdir := directionWordIsMapped bytes hb
  have hdata := dataWordIsMapped bytes pin hb hp
  have hmask := (pinMaskAndAddressAreSafe pin hp).2.1.2
  have hword := directionWordFitsByte hw
  have hclear : directionWord hw &&& not32 (pinMask pin) < 256 :=
    Nat.lt_of_le_of_lt Nat.and_le_left hword
  have hset : directionWord hw ||| pinMask pin < 256 := Nat.or_lt_two_pow (n := 8) hword hmask
  have hlevel : levelWord pin high < 256 := by cases high <;> simp [levelWord, hmask]
  rw [callbackExecution hw bytes op pin high hb hp]
  cases op with
  | getDirection =>
    refine ⟨_, [.readl PL061.directionOffset], rfl, rfl, rfl, rfl, ?_⟩
    simp [List.forall_mem_cons, safeAccess, hdir]
  | directionInput =>
    refine ⟨_, [.readl PL061.directionOffset,
      .writel PL061.directionOffset (directionWord hw &&& not32 (pinMask pin))], rfl, rfl, rfl, rfl, ?_⟩
    simp [List.forall_mem_cons, safeAccess, hdir, hclear]
  | directionOutput =>
    refine ⟨_, [.readl PL061.directionOffset,
      .writel PL061.directionOffset (directionWord hw ||| pinMask pin),
      .writel (dataOffset pin) (levelWord pin high)], rfl, rfl, rfl, rfl, ?_⟩
    simp [List.forall_mem_cons, safeAccess, hdir, hdata, hset, hlevel]
  | get =>
    refine ⟨_, [.readl (dataOffset pin)], rfl, rfl, rfl, rfl, ?_⟩
    simp [List.forall_mem_cons, safeAccess, hdata]
  | setLevel =>
    refine ⟨_, [.writel (dataOffset pin) (levelWord pin high)], rfl, rfl, rfl, rfl, ?_⟩
    simp [List.forall_mem_cons, safeAccess, hdata, hlevel]

def lineIsOutput (hw : PL061.Registers) (i : Nat) : Bool := hw.directions.testBit i
def lineIsHigh (hw : PL061.Registers) (i : Nat) : Bool := hw.levels.testBit i

def pl061Lines (hw : PL061.Registers) : Lines := ⟨lineIsOutput hw, lineIsHigh hw⟩

theorem pinMaskBit (pin i : Nat) : (pinMask pin).testBit i = (pin == i) := by
  rw [pinMask, Nat.one_shiftLeft, Nat.testBit_two_pow]
  by_cases h : pin = i <;> simp [h]

theorem maskedZero (pin word : Nat) : (word &&& pinMask pin == 0) = !(word.testBit pin) := by
  have hword : word &&& pinMask pin = if word.testBit pin then pinMask pin else 0 := by
    apply Nat.eq_of_testBit_eq
    intro i
    rw [Nat.testBit_and, pinMaskBit]
    by_cases h : pin = i
    · subst i
      cases hb : word.testBit pin <;> simp [hb, pinMaskBit]
    · cases hb : word.testBit pin <;> simp [hb, pinMaskBit, h]
  have hmask : pinMask pin ≠ 0 := by
    rw [pinMask, Nat.one_shiftLeft]
    exact Nat.ne_of_gt (Nat.pow_pos (by decide))
  rw [hword]
  cases word.testBit pin <;> simp [hmask]

theorem gpioBitsLow (word i : Nat) (hi : i < PL061.lineCount) :
    (word &&& PL061.gpioBits).testBit i = word.testBit i := by
  simp [PL061.gpioBits, hi]

theorem directionWordBit (hw : PL061.Registers) (i : Nat) (hi : i < PL061.lineCount) :
    (directionWord hw).testBit i = lineIsOutput hw i := gpioBitsLow _ _ hi

theorem writtenDirectionBit (hw : PL061.Registers) (pin i : Nat) (output : Bool)
    (hi : i < PL061.lineCount) :
    lineIsOutput (PL061.writeRegister hw .direction
      (if output then directionWord hw ||| pinMask pin else directionWord hw &&& not32 (pinMask pin))) i =
      if pin == i then output else lineIsOutput hw i := by
  have hi32 : i < 32 := Nat.lt_trans hi (by decide)
  have hn : (not32 (pinMask pin)).testBit i = !(pin == i) := by
    rw [not32, Nat.testBit_xor, show max32 = 2 ^ 32 - 1 from rfl,
      Nat.testBit_two_pow_sub_one, pinMaskBit]
    simp [hi32, Bool.xor_true]
  cases output with
  | false =>
    change ((directionWord hw &&& not32 (pinMask pin)) &&& PL061.gpioBits).testBit i = _
    rw [gpioBitsLow _ _ hi, Nat.testBit_and, directionWordBit _ _ hi, hn]
    cases pin == i <;> simp
  | true =>
    change ((directionWord hw ||| pinMask pin) &&& PL061.gpioBits).testBit i = _
    rw [gpioBitsLow _ _ hi, Nat.testBit_or, directionWordBit _ _ hi, pinMaskBit]
    cases pin == i <;> simp

theorem maskUpdateBit (old m value i : Nat) :
    (PL061.maskUpdate old m value).testBit i =
      if m.testBit i then value.testBit i else old.testBit i := by
  simp only [PL061.maskUpdate, Nat.testBit_or, Nat.testBit_xor, Nat.testBit_and]
  cases m.testBit i <;> cases old.testBit i <;> cases value.testBit i <;> rfl

theorem updateLineBit (hw : PL061.Registers) (pin : Nat) (high : Bool) (i : Nat) :
    lineIsHigh (updateLine hw pin high) i =
      if (pin == i) && lineIsOutput hw i then high else lineIsHigh hw i := by
  by_cases h : pin = i <;> cases high <;>
    simp [lineIsHigh, lineIsOutput, updateLine, PL061.writeRegister, maskUpdateBit, pinMaskBit,
      levelWord, h]

/-- The effect of a valid callback satisfies the subsystem contract. -/
private theorem validCallbackSatisfies (hw : PL061.Registers) (bytes : Nat) (op : GpioOp)
    (pin : Nat) (high : Bool) (hp : pin < PL061.lineCount) :
    let executed := callbackEffect hw bytes op pin high
    Satisfies PL061.lineCount op pin high (pl061Lines hw) executed.result
      (pl061Lines executed.after.hardware) := by
  simp only [Satisfies, if_pos hp, pl061Lines]
  constructor
  · have complementResult (value : Bool) (yes no : Int) :
        (if !value then yes else no) = (if value then no else yes) := by
      cases value <;> rfl
    cases op <;> simp only [callbackEffect, complete, completed, expectedStatus]
    · rw [maskedZero, directionWordBit hw pin hp]
      exact complementResult (lineIsOutput hw pin) 1 0
    · rw [maskedZero]
      exact complementResult (hw.levels.testBit pin) 0 1
  · intro i hi
    cases op with
    | getDirection | get => exact ⟨rfl, rfl⟩
    | directionInput => exact ⟨writtenDirectionBit hw pin i false hi, rfl⟩
    | directionOutput =>
      have h : lineIsOutput (PL061.writeRegister hw .direction (directionWord hw ||| pinMask pin)) i =
          (if pin == i then true else lineIsOutput hw i) := writtenDirectionBit hw pin i true hi
      refine ⟨h, ?_⟩
      change lineIsHigh (updateLine
        (PL061.writeRegister hw .direction (directionWord hw ||| pinMask pin)) pin high) i = _
      rw [updateLineBit, h]
      have hLevel :
          lineIsHigh (PL061.writeRegister hw .direction (directionWord hw ||| pinMask pin)) i =
            lineIsHigh hw i := rfl
      rw [hLevel]
      simp only [expectedLevel]
      cases pin == i <;> rfl
    | setLevel => exact ⟨rfl, updateLineBit hw pin high i⟩

/-- Every ABI-sized offset returns an outcome that satisfies the GPIO contract. -/
theorem callbackFunctionality (hw : PL061.Registers) (bytes : Nat) (op : GpioOp)
    (pin : Nat) (high : Bool) (hb : PL061.requiredBytes ≤ bytes) (hpin : pin < modulus32) :
    ∃ executed, pl061Call op pin high (pl061Live hw bytes) = some executed ∧
      Satisfies PL061.lineCount op pin high (pl061Lines hw) executed.result
        (pl061Lines executed.after.hardware) := by
  by_cases hp : pin < PL061.lineCount
  · exact ⟨callbackEffect hw bytes op pin high, callbackExecution hw bytes op pin high hb hp,
      validCallbackSatisfies hw bytes op pin high hp⟩
  · refine ⟨completed (pl061Live hw bytes) (errorCode .invalid) [],
      invalidPinHasNoEffect hw bytes op pin high (Nat.le_of_not_gt hp) hpin, ?_⟩
    simp [Satisfies, hp, completed, pl061Live, live]

theorem loweredCallbackFunctionality (hw : PL061.Registers) (bytes : Nat) (op : GpioOp)
    (pin : Nat) (high : Bool) (hb : PL061.requiredBytes ≤ bytes) (hpin : pin < modulus32) :
    ∃ executed, cDispatch PL061.device op.index [pin, bit high] (pl061Live hw bytes) = some executed ∧
      Satisfies PL061.lineCount op pin high (pl061Lines hw) executed.result
        (pl061Lines executed.after.hardware) := by
  rw [dispatchEquivalence]
  exact callbackFunctionality hw bytes op pin high hb hpin

end Driver.Gpio
