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

def main : IO Unit := do
  for n in [:65] do
    for off in [:n + 5] do
      for w in [:13] do
        IO.println (if accepts n ((off : Int) - 2) ((w : Int) - 2) then "1" else "0")
  for v in ([-2147483648, -1, 0, 124, 125, 130, 132, 133, 2147483647] : List Int) do
    for r in [:136] do
      IO.println (match classify v r with | .old => "old" | .newerReader => "new" | .supported => "ok")
