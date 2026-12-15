import Driver.Proofs.Equivalence
import Driver.Subsystems.Usb.HidKeys

namespace Driver.Usb.HidKeys

/-- Compare against precisely the same full-width usage that the model sees.
The lowered tests are evaluated in list order with a nonzero true result. -/
def loweredLookup (usage : Nat) : List Mapping → Option Input.Key
  | [] => none
  | m :: ms =>
    if cEval (localsFrom [usage]) (lowerExpr m.test) = some 1 then some m.key
    else loweredLookup usage ms

private theorem lookupLowered (usage : Nat) (fits : usage < modulus32) (ms : List Mapping) :
    loweredLookup usage ms = lookup usage ms := by
  induction ms with
  | nil => rfl
  | cons m ms ih =>
    have small : m.usage.val < modulus32 := m.usage.property.1
    simp only [loweredLookup, lookup, Mapping.test, expressionEquivalence, eval, wordOperator,
      show localsFrom [usage] 0 = usage from rfl, u32Small fits, u32Small small, ih]
    by_cases h : usage = m.usage.val <;> simp [h, bit]

theorem KeyDriver.lowered {model : Device} (driver : KeyDriver model) {usage : Nat}
    (fits : usage < modulus32) :
    loweredLookup usage driver.mappings = model.expected usage := by
  rw [lookupLowered usage fits, driver.correct]

theorem KeyDriver.assigned {model : Device} (driver : KeyDriver model)
    (usage : Nat) (field : Field) (reserved : List Input.Key) (key : Input.Key) :
    driver.assign usage field reserved = some key ↔
      field.eligible = true ∧ model.expected usage = some key ∧ key ∉ reserved := by
  cases eligible : field.eligible <;> simp [assign, driver.correct, eligible]
  cases model.expected usage with
  | none => simp
  | some k =>
    by_cases appears : k ∈ reserved <;> simp [appears]
    · rintro rfl
      exact appears
    · rintro rfl
      exact appears

private theorem lookupMember {usage : Nat} {key : Input.Key} {ms : List Mapping}
    (ok : lookup usage ms = some key) :
    ∃ m ∈ ms, m.usage.val = usage ∧ m.key = key := by
  induction ms with
  | nil => contradiction
  | cons m ms ih =>
    rw [lookup] at ok
    split at ok
    · rename_i hit
      exact ⟨m, List.mem_cons_self, hit.symm, Option.some.inj ok⟩
    · obtain ⟨a, mem, props⟩ := ih ok
      exact ⟨a, List.mem_cons_of_mem _ mem, props⟩

theorem KeyDriver.declared {model : Device} (driver : KeyDriver model) {usage : Nat}
    {key : Input.Key} (ok : model.expected usage = some key) :
    ∃ m ∈ driver.mappings, m.usage.val = usage ∧ m.key = key :=
  lookupMember ((driver.correct usage).trans ok)

/-- Every mapping in the submitted table is observable in the model.
An earlier entry cannot shadow it. -/
private theorem lookupEntry {ms : List Mapping} (distinct : (ms.map Mapping.usage).Nodup)
    {m : Mapping} (mem : m ∈ ms) : lookup m.usage.val ms = some m.key := by
  induction ms with
  | nil => contradiction
  | cons hd tl ih =>
    obtain ⟨fresh, nodup⟩ := List.nodup_cons.mp distinct
    rcases List.mem_cons.mp mem with rfl | rest
    · simp [lookup]
    · have different : m.usage.val ≠ hd.usage.val := fun eq =>
        fresh (List.mem_map.mpr ⟨m, rest, Subtype.ext eq⟩)
      simp [lookup, different, ih nodup rest]

theorem KeyDriver.specified {model : Device} (driver : KeyDriver model)
    {m : Mapping} (mem : m ∈ driver.mappings) : model.expected m.usage.val = some m.key := by
  rw [← driver.correct]
  exact lookupEntry driver.uniqueUsages mem

private theorem uniqueMember {ms : List Mapping} (nodup : (ms.map Mapping.key).Nodup)
    {x y : Mapping} (left : x ∈ ms) (right : y ∈ ms) (same : x.key = y.key) : x = y := by
  induction ms with
  | nil => contradiction
  | cons m ms ih =>
    obtain ⟨head, tail⟩ := List.nodup_cons.mp nodup
    rcases List.mem_cons.mp left with rfl | l <;> rcases List.mem_cons.mp right with rfl | r
    · rfl
    · exact False.elim (head (List.mem_map.mpr ⟨y, r, same.symm⟩))
    · exact False.elim (head (List.mem_map.mpr ⟨x, l, same⟩))
    · exact ih tail l r

theorem KeyDriver.unique {model : Device} (driver : KeyDriver model) {a b : Nat}
    {key : Input.Key} (first : model.expected a = some key) (second : model.expected b = some key) :
    a = b := by
  obtain ⟨x, left, ax, kx⟩ := driver.declared first
  obtain ⟨y, right, by', ky⟩ := driver.declared second
  have eq := uniqueMember driver.uniqueKeys left right (kx.trans ky.symm)
  subst y
  exact ax.symm.trans by'

end Driver.Usb.HidKeys
