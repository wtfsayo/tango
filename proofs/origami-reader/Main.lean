def accepts (n offset width : Int) : Bool :=
  decide (offset ≥ 0 ∧ width > 0 ∧ width ≤ 8 ∧ offset ≤ n - width)

theorem reachable : accepts 8 0 8 = true := by decide

theorem readBound (n off w i : Int) (ok : accepts n off w = true) (idx : 0 ≤ i ∧ i < w) :
    0 ≤ off + i ∧ off + i < n ∧ 8 * i < 64 := by
  simp [accepts] at ok
  omega

theorem badSpan (n off w : Int) (bad : off < 0 ∨ off + w > n ∨ w ≤ 0 ∨ w > 8) :
    accepts n off w = false := by
  simp [accepts]
  omega

#print axioms reachable
#print axioms readBound
#print axioms badSpan

inductive Compatibility where
  | old | newerReader | supported
  deriving DecidableEq

def classify (version reader : Int) : Compatibility :=
  if version < 125 then .old else if reader > 132 then .newerReader else .supported

theorem fileOpens (v r : Int) : classify v r = .supported ↔ 125 ≤ v ∧ r ≤ 132 := by
  unfold classify
  split <;> simp_all <;> omega

theorem compatibleFutureWriter : classify 133 132 = .supported := by decide

-- Before this check, any structurally valid graph passed the header gate.
theorem oldGateAdmittedIncompatibleFiles :
    (fun (_ _ : Int) => true) 133 133 = true ∧ classify 133 133 = .newerReader ∧
    classify 124 124 = .old := by decide

#print axioms fileOpens
#print axioms compatibleFutureWriter
#print axioms oldGateAdmittedIncompatibleFiles

namespace Shader

-- One event per declaration, assignment or conditional. `some d` enters
-- a conditional at nesting depth d; an else-if stays at its sibling's depth.
def consume (used : Nat) : List (Option Nat) → Option Nat
  | [] => some used
  | event :: rest =>
    if used < 128 && event.getD 0 < 16 then consume (used + 1) rest else none

theorem budget (events : List (Option Nat)) (used final : Nat)
    (start : used ≤ 128) (ok : consume used events = some final) :
    final = used + events.length ∧ final ≤ 128 ∧
    ∀ d, some d ∈ events → d < 16 := by
  induction events generalizing used with
  | nil => simp [consume] at ok; subst final; simp [start]
  | cons e rest ih =>
    simp only [consume] at ok
    split at ok
    · rename_i h
      simp at h
      obtain ⟨count, bound, depths⟩ := ih (used + 1) (by omega) ok
      refine ⟨by simp only [List.length_cons]; omega, bound, ?_⟩
      intro d member
      rcases List.mem_cons.mp member with eq | tail
      · subst e; exact h.2
      · exact depths d tail
    · contradiction

-- The second arm has no fresh allowance, even when both arms return.
theorem siblings : consume 0 (some 0 :: List.replicate 127 none) = some 128 ∧
    consume 0 (some 0 :: List.replicate 128 none) = none := by decide

#print axioms budget
#print axioms siblings

-- A call spends the cost of its entire body, including any earlier helpers
-- called there. The definition itself has already been charged.
def charge (statements operations bodyStatements bodyOperations : Nat) : Bool :=
  decide (statements + bodyStatements ≤ 128 ∧ operations + bodyOperations ≤ 512)

theorem fits (s o a b : Nat) :
    charge s o a b = true ↔ s + a ≤ 128 ∧ o + b ≤ 512 := by
  simp [charge]

theorem transitive (s o a b c d : Nat)
    (accepted : charge s o (a + c) (b + d) = true) :
    charge s o a b = true ∧ charge (s + a) (o + b) c d = true := by
  simp only [fits] at *
  omega

theorem bothLimits : charge 64 256 64 256 = true ∧ charge 64 256 65 256 = false ∧
    charge 64 256 64 257 = false := by decide

#print axioms fits
#print axioms transitive
#print axioms bothLimits

def examples : IO Unit := do
  for depth in [:19] do
    for arms in [0, 1, 15, 16, 17, 109, 110, 111, 126, 127, 128, 129] do
      let events := (List.range depth).map some ++ List.replicate arms (some depth)
      IO.println (if (consume 0 events).isSome then "1" else "0")
  for left in [0, 1, 63, 64, 126, 127, 128] do
    for right in [0, 1, 63, 64, 126, 127, 128] do
      let events := some 0 :: (List.replicate left none ++ List.replicate right none)
      IO.println (if (consume 0 events).isSome then "1" else "0")
      let writes := none :: events
      IO.println (if (consume 0 writes).isSome then "1" else "0")
  -- n declarations, one sum of m terms, then half4(f()) in main.
  for n in [0, 1, 63, 64, 65, 128] do
    for m in [1, 190, 191, 192, 254, 255, 256] do
      IO.println (if charge n (n + m + 2) n (n + m) then "1" else "0")

end Shader

namespace Component

-- A slot in the new prefix points at a table in the unchanged source payload.
def offset (base slot target : Nat) := base + target - slot

theorem relocation (base slot target size : Nat) (room : slot + 4 ≤ base)
    (inside : target < size) (budget : base + size ≤ 256 * 1024 * 1024) :
    slot + offset base slot target = base + target ∧
    4 ≤ offset base slot target ∧ offset base slot target < 2^32 := by
  unfold offset
  omega

theorem internalLinks (base slot target : Nat) (forward : slot ≤ target) :
    base + slot + (target - slot) = base + target := by omega

theorem boundary : offset 12 8 0 = 4 := by decide

#print axioms relocation
#print axioms internalLinks
#print axioms boundary

def examples : IO Unit := do
  for layers in [false, true] do
    for size in [1, 3, 4, 7, 8, 15, 16, 31, 255] do
      let slot := 8 + 8 * 2
      let target := 8 + 8 * 12 + size
      IO.println s!"{layers} {offset 0 slot target} {size}"

end Component

def main : IO Unit := do
  for n in [:65] do
    for off in [:n + 5] do
      for w in [:13] do
        IO.println (if accepts n ((off : Int) - 2) ((w : Int) - 2) then "1" else "0")
  for v in ([-2147483648, -1, 0, 124, 125, 130, 132, 133, 2147483647] : List Int) do
    for r in [:136] do
      IO.println (match classify v r with | .old => "old" | .newerReader => "new" | .supported => "ok")
  Shader.examples
  Component.examples
