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

def main : IO Unit := do
  for n in [:65] do
    for off in [:n + 5] do
      for w in [:13] do
        IO.println (if accepts n ((off : Int) - 2) ((w : Int) - 2) then "1" else "0")
