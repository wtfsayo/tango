-- Inputs are facts from the capture ledger. This model does not verify the captures or SQLite.
def verdict (regressions unstable drift mismatches : Nat) : Nat :=
  if regressions > 0 then 3 else if unstable + drift > 0 ∨ mismatches > 0 then 1 else 0

theorem exactOnly (r u d m : Nat) :
    verdict r u d m = 0 ↔ r = 0 ∧ u = 0 ∧ d = 0 ∧ m = 0 := by
  unfold verdict
  split
  · omega
  · split <;> omega

theorem regressionWins (r u d m : Nat) (h : r > 0) : verdict r u d m = 3 := by
  simp [verdict, h]

def previousVerdict (refUnstable mismatches : Nat) : Nat :=
  if refUnstable + mismatches > 0 then 1 else 0

theorem missedRepeat (tangoUnstable : Nat) (h : tangoUnstable > 0) :
    previousVerdict 0 0 = 0 ∧ verdict 0 tangoUnstable 0 0 ≠ 0 := by
  simp [previousVerdict, verdict, h]

#print axioms exactOnly
#print axioms regressionWins
#print axioms missedRepeat

def main : IO Unit := do
  for r in [:4] do
    for u in [:4] do
      for d in [:4] do
        for m in [:4] do
          IO.println (verdict r u d m)
