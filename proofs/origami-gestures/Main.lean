structure Window where
  multiple : Bool
  released : Option Nat
  deriving DecidableEq

-- Ticks stand for exact, nonnegative multiples of one time unit.
def taps (previous : Option Window) (tap : Bool) (now delay : Nat) : Option Window × Nat :=
  let pending := if tap then some (Window.mk previous.isSome none) else
    previous.map fun w => { w with released := some (w.released.getD now) }
  match pending with
  | some ⟨many, some last⟩ => if last + delay ≤ now then (none, if many then 2 else 1) else (pending, 0)
  | _ => (pending, 0)

def hold (previous : Option Nat) (down : Bool) (now delay : Nat) : Option Nat × Bool :=
  let start := previous.getD now
  (if down then some start else none, down && decide (start + delay ≤ now))

theorem tapRestarts (s : Option Window) (now d : Nat) :
    taps s true now d = (some ⟨s.isSome, none⟩, 0) := by rfl

theorem waiting (b : Bool) (last now d : Nat) (early : now < last + d) :
    taps (some ⟨b, some last⟩) false now d = (some ⟨b, some last⟩, 0) := by
  simp [taps, Nat.not_le_of_lt early]

theorem expiresOnce (b : Bool) (last now d t : Nat) (due : last + d ≤ now) :
    let out := taps (some ⟨b, some last⟩) false now d
    out.2 = (if b then 2 else 1) ∧ taps out.1 false t d = (none, 0) := by
  simp [taps, due]

theorem releaseCancels (s : Option Nat) (now d : Nat) : hold s false now d = (none, false) := by rfl

theorem holdThreshold (start now d : Nat) :
    (hold (some start) true now d).2 = true ↔ start + d ≤ now := by simp [hold]

theorem reachable : taps (taps (taps none true 0 2).1 false 1 2).1 false 3 2 = (none, 1) := by decide

#print axioms tapRestarts
#print axioms waiting
#print axioms expiresOnce
#print axioms releaseCancels
#print axioms holdThreshold
#print axioms reachable

def main : IO Unit := do
  for d in [:5] do
    for mask in [:256] do
      let mut w := none
      let mut h := none
      for t in [:12] do
        let pressed := mask.testBit t
        let (next, result) := taps w pressed t d
        let (start, held) := hold h pressed t d
        w := next
        h := start
        IO.println (2 * result + held.toNat)
