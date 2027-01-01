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

-- One upward drag, starting at rest and staying inside the available scroll range.
-- The result is the distance moved by a particular copy, not a signed layer offset.
def scrollDistance (hit row travel : Nat) : Nat :=
  if hit = row then travel - 10 else 0

theorem otherCopyStaysPut (hit row travel : Nat) (different : hit ≠ row) :
    scrollDistance hit row travel = 0 := by simp [scrollDistance, different]

theorem movesAfterSlop (hit travel : Nat) :
    0 < scrollDistance hit hit travel ↔ 10 < travel := by
  simp only [scrollDistance, ite_true]
  omega

-- Previously every hit was assigned to row zero, and that row drove every offset.
def sharedOffset (_hit _row travel : Nat) : Nat := travel - 10

theorem oldZeroIndexLeaks : sharedOffset 1 0 11 ≠ scrollDistance 1 0 11 := by decide

#print axioms otherCopyStaysPut
#print axioms movesAfterSlop
#print axioms oldZeroIndexLeaks

-- A raw touch has already hit the front listener. Other candidates see it only
-- through an observing ancestor, in the same copy of a repeated container.
def receives (direct observes ancestor : Bool) (copies row hit : Nat) : Bool :=
  direct || (observes && ancestor && (decide (copies = 1) || decide (row = hit)))

theorem nativeExclusive (direct ancestor : Bool) (n row hit : Nat) :
    receives direct false ancestor n row hit = direct := by simp [receives]

theorem siblingExcluded (observes : Bool) (n row hit : Nat) :
    receives false observes false n row hit = false := by simp [receives]

theorem childReachesParent (n hit : Nat) :
    receives false true true n hit hit = true := by simp [receives]

theorem childReachesSingleParent (hit : Nat) :
    receives false true true 1 0 hit = true := by simp [receives]

theorem otherParentExcluded (n row hit : Nat) (many : n > 1) (other : row ≠ hit) :
    receives false true true n row hit = false := by
  simp [receives, Nat.ne_of_gt many, other]

theorem oldDirectOnlyMissedParent : false ≠ receives false true true 1 0 0 := by decide

#print axioms nativeExclusive
#print axioms siblingExcluded
#print axioms childReachesParent
#print axioms childReachesSingleParent
#print axioms otherParentExcluded
#print axioms oldDirectOnlyMissedParent

-- An imported Scroll (Scroll X/Y ≥ 0) dragged up from rest, free vertically and in bounds,
-- by whole points a frame (ScrollPatch.cpp:597-682). With direction locking on, frames
-- whose travel from the first touch stays within 8 points are dropped; the frame that
-- crosses locks and keeps only its own delta, and every later frame keeps all of its own.
structure Drag where
  travel : Nat
  engaged : Bool
  moved : Nat
  deriving DecidableEq

def Drag.rest : Drag := ⟨0, false, 0⟩

def Drag.step (lock : Bool) (s : Drag) (d : Nat) : Drag :=
  if !lock || s.engaged || decide (8 < s.travel + d) then ⟨s.travel + d, true, s.moved + d⟩
  else ⟨s.travel + d, false, s.moved⟩

def Drag.run (lock : Bool) (ds : List Nat) : Drag := ds.foldl (Drag.step lock) Drag.rest

/-- Content never outruns the finger, lags it by at most the 8 dropped points, and stays
put until it engages. -/
def Drag.ok (s : Drag) : Prop :=
  s.moved ≤ s.travel ∧ s.travel ≤ s.moved + 8 ∧ (s.engaged = false → s.moved = 0)

theorem singleLocked (d : Nat) : (Drag.run true [d]).moved = if 8 < d then d else 0 := by
  by_cases h : 8 < d <;> simp [Drag.run, Drag.step, Drag.rest, h]

theorem singleUnlocked (d : Nat) : (Drag.run false [d]).moved = d := by
  simp [Drag.run, Drag.step, Drag.rest]

theorem quiet (ds : List Nat) (s : Drag) (idle : s.engaged = false) (under : s.travel + ds.sum ≤ 8) :
    ds.foldl (Drag.step true) s = ⟨s.travel + ds.sum, false, s.moved⟩ := by
  induction ds generalizing s with
  | nil => cases s; simp_all
  | cons d ds ih =>
    simp only [List.foldl_cons, List.sum_cons] at *
    have h : ¬ 8 < s.travel + d := by omega
    rw [ih _ (by simp [Drag.step, idle, h]) (by simp [Drag.step, idle, h]; omega)]
    simp [Drag.step, idle, h]
    omega

theorem crossingTakesLastDelta (ds : List Nat) (q : Nat) (under : ds.sum ≤ 8) (over : 8 < ds.sum + q) :
    (Drag.run true (ds ++ [q])).moved = q := by
  simp only [Drag.run, List.foldl_append, List.foldl_cons, List.foldl_nil]
  rw [quiet ds Drag.rest rfl (by simp [Drag.rest]; omega)]
  simp [Drag.step, Drag.rest, over]

theorem engagedFollows (lock : Bool) (s : Drag) (d : Nat) (h : s.engaged = true) :
    (s.step lock d).moved = s.moved + d := by simp [Drag.step, h]

theorem unlockedFollows (ds : List Nat) (s : Drag) :
    (ds.foldl (Drag.step false) s).moved = s.moved + ds.sum := by
  induction ds generalizing s with
  | nil => simp
  | cons d ds ih => simp only [List.foldl_cons, List.sum_cons, ih]; simp [Drag.step]; omega

theorem stepOk (lock : Bool) (s : Drag) (d : Nat) (h : s.ok) : (s.step lock d).ok := by
  obtain ⟨travel, engaged, moved⟩ := s
  unfold Drag.ok at *
  unfold Drag.step
  split <;> simp_all <;> omega

theorem runOk (lock : Bool) (ds : List Nat) : (Drag.run lock ds).ok := by
  suffices ∀ s : Drag, s.ok → (ds.foldl (Drag.step lock) s).ok from this _ (by simp [Drag.ok, Drag.rest])
  induction ds with
  | nil => exact fun _ h => h
  | cons d ds ih => exact fun s h => ih _ (stepOk lock s d h)

-- Previously an imported Scroll waited out the native 10 point radial slop, or took all
-- travel once handed its finger.
theorem priorRadialSlopMisses :
    scrollDistance 0 0 9 ≠ (Drag.run true [9]).moved ∧ scrollDistance 0 0 20 ≠ (Drag.run true [20]).moved := by
  decide

theorem cumulativeTravelMisses : (Drag.run true [5, 5]).moved ≠ 5 + 5 := by decide

#print axioms singleLocked
#print axioms singleUnlocked
#print axioms crossingTakesLastDelta
#print axioms engagedFollows
#print axioms unlockedFollows
#print axioms runOk
#print axioms priorRadialSlopMisses
#print axioms cumulativeTravelMisses

def printDrag (lock : Bool) (ds : List Nat) : IO Unit := do
  let mut s := Drag.rest
  for d in ds do
    s := s.step lock d
    IO.println s.moved

-- Two visible, single-copy fields. Taps have passed hit testing and slop checks.
-- Each action ends with one idle tick: the only possible graph input is a
-- submitted → dismiss self-edge, read one tick after Enter. No typing or host UI.
inductive Field where
  | native | imported
  deriving DecidableEq

inductive Action where
  | tap (hit : Option Field)
  | enter

-- Focus and the field pulsing submitted on the action tick. Before the fix
-- neither field required explicit dismissal.
def fieldEvent (fixed : Bool) (active : Option Field) (action : Action) :
    Option Field × Option Field :=
  let keep := fixed && decide (active = some .imported)
  match action with
  | .tap hit => (if hit.isSome || !keep then hit else active, none)
  | .enter => (if keep then active else none, active)

def idleFocus (wired : Bool) (active submitted : Option Field) : Option Field :=
  if wired && submitted.isSome && decide (active = submitted) then none else active

theorem enterReports (f : Field) :
    fieldEvent true (some f) .enter =
      (if f = .imported then some f else none, some f) := by cases f <;> rfl

theorem outsideTap (f : Field) :
    fieldEvent true (some f) (.tap none) =
      (if f = .imported then some f else none, none) := by cases f <;> rfl

theorem tapTransfers (active : Option Field) (f : Field) :
    fieldEvent true active (.tap (some f)) = (some f, none) := by rfl

theorem enterFeedback (wired : Bool) :
    let (active, pulse) := fieldEvent true (some .imported) .enter
    idleFocus wired active pulse = if wired then none else some .imported := by
  cases wired <;> rfl

theorem oldImportedBlur :
    (fieldEvent false (some .imported) .enter).1 ≠ some .imported ∧
    (fieldEvent false (some .imported) (.tap none)).1 ≠ some .imported := by decide

#print axioms enterReports
#print axioms outsideTap
#print axioms tapTransfers
#print axioms enterFeedback
#print axioms oldImportedBlur

def printFields (active pulse : Option Field) : IO Unit := do
  for f in [Field.native, Field.imported] do
    IO.println s!"{decide (active = some f)} {decide (pulse = some f)}"

def printFocusTraces : IO Unit := do
  let actions : List Action := [.tap (some .native), .tap (some .imported), .tap none, .enter]
  for wired in [false, true] do
    for a in actions do
      for b in actions do
        for c in actions do
          let mut active := none
          for action in [a, b, c] do
            let (current, pulse) := fieldEvent true active action
            printFields current pulse
            active := idleFocus wired current pulse
            printFields active none

-- Front to back, after geometry has determined which pages contain the point.
structure PageHit where
  index : Nat
  imported : Bool
  listens : Bool

def pageOwner (passThrough : Bool) : List PageHit → Option Nat
  | [] => none
  | p :: rest =>
    if passThrough && p.imported && !p.listens then pageOwner passThrough rest
    else if p.listens then some p.index else none

theorem emptyImportedPrefix (above below : List PageHit)
    (empty : ∀ p ∈ above, p.imported = true ∧ p.listens = false) :
    pageOwner true (above ++ below) = pageOwner true below := by
  induction above with
  | nil => rfl
  | cons p ps ih =>
    obtain ⟨imp, quiet⟩ := empty p (by simp)
    simpa [pageOwner, imp, quiet] using ih (fun q h => empty q (by simp [h]))

theorem listeningPageWins (n : Nat) (imported : Bool) (rest : List PageHit) :
    pageOwner true (⟨n, imported, true⟩ :: rest) = some n := by simp [pageOwner]

theorem emptyNativeBlocks (n : Nat) (rest : List PageHit) :
    pageOwner true (⟨n, false, false⟩ :: rest) = none := by rfl

theorem oldPageBarrierLostTap :
    let pages : List PageHit := [⟨1, true, false⟩, ⟨0, true, true⟩]
    pageOwner false pages = none ∧ pageOwner true pages = some 0 := by decide

#print axioms emptyImportedPrefix
#print axioms listeningPageWins
#print axioms emptyNativeBlocks
#print axioms oldPageBarrierLostTap

def printPageTraces : IO Unit := do
  for count in [1:4] do
    for imports in [:(2 ^ count)] do
      for listeners in [:(2 ^ count)] do
        let pages := (List.range count).reverse.map fun i =>
          PageHit.mk i (imports.testBit i) (listeners.testBit i)
        let owner := pageOwner true pages
        for i in [:count] do
          IO.println (decide (owner = some i))

def selectedOption (previous index : Nat) : List Bool → Nat
  | [] => previous
  | true :: _ => index
  | false :: rest => selectedOption previous (index + 1) rest

theorem firstPulseWins (previous index quiet : Nat) (rest : List Bool) :
    selectedOption previous index (List.replicate quiet false ++ true :: rest) = index + quiet := by
  induction quiet generalizing index with
  | zero => rfl
  | succ n ih =>
    simp only [List.replicate_succ, List.cons_append, selectedOption, ih]
    omega

theorem quietKeepsOption (previous index count : Nat) :
    selectedOption previous index (List.replicate count false) = previous := by
  induction count generalizing index with
  | zero => rfl
  | succ n ih => simp [List.replicate_succ, selectedOption, ih]

def nativeOption (previous index : Nat) : List Bool → Nat
  | [] => previous
  | pulse :: rest => nativeOption (if pulse then index else previous) (index + 1) rest

theorem simultaneousPulsesDiffer :
    nativeOption 1 0 [true, false, true] = 2 ∧ selectedOption 1 0 [true, false, true] = 0 := by decide

#print axioms firstPulseWins
#print axioms quietKeepsOption
#print axioms simultaneousPulsesDiffer

def printOptionTraces : IO Unit := do
  for count in [2:9] do
    for previous in [:count] do
      for mask in [:(2 ^ count)] do
        let pulses := (List.range count).map fun i => mask.testBit i
        IO.println (selectedOption previous 0 pulses)

-- The coordinate transform is an input. Only the sampling decision is modeled.
def touchPosition (wasDown down received : Bool) (last localX : Int) : Int :=
  if !down then 0 else if received || !wasDown then localX else last

theorem holdKeepsPosition (last localX : Int) :
    touchPosition true true false last localX = last := by rfl

theorem eventRefreshesPosition (wasDown : Bool) (last localX : Int) :
    touchPosition wasDown true true last localX = localX := by rfl

theorem liftClearsPosition (wasDown received : Bool) (last localX : Int) :
    touchPosition wasDown false received last localX = 0 := by rfl

def previousPosition (down : Bool) (localX : Int) : Int := if down then localX else 0

theorem movingLayerChangedHold :
    previousPosition true 2 ≠ touchPosition true true false 1 2 := by decide

#print axioms holdKeepsPosition
#print axioms eventRefreshesPosition
#print axioms liftClearsPosition
#print axioms movingLayerChangedHold

def printPositionTraces : IO Unit := do
  for mask in [:32] do
    let mut last : Int := 0
    for tick in [:8] do
      let down := tick != 6
      let received := tick == 0 || tick == 7 || (tick < 6 && mask.testBit (tick - 1))
      last := touchPosition (tick != 0 && tick != 7) down received last (-(Int.ofNat tick))
      IO.println last

-- Integral time samples. The player and its duration are external inputs.
def scrubReadback (scrub : Bool) (last target player duration : Int) : Int × Int :=
  let seek := if scrub then target else last
  (seek, if scrub then max 0 (min seek duration) else player)

theorem scrubReadsTarget (last target player duration : Int) (lo : 0 ≤ target) (hi : target ≤ duration) :
    scrubReadback true last target player duration = (target, target) := by
  simp [scrubReadback]
  omega

theorem releaseFollowsPlayer (last target player duration : Int) :
    scrubReadback false last target player duration = (last, player) := by rfl

theorem scrubWithinDuration (last target player duration : Int) (h : 0 ≤ duration) :
    let time := (scrubReadback true last target player duration).2
    0 ≤ time ∧ time ≤ duration := by
  simp only [scrubReadback, ite_true]
  omega

def previousReadback (_scrub : Bool) (_target player : Int) := player
theorem previousReadbackLagged :
    previousReadback true 2 1 ≠ (scrubReadback true 0 2 1 4).2 := by decide

#print axioms scrubReadsTarget
#print axioms releaseFollowsPlayer
#print axioms scrubWithinDuration
#print axioms previousReadbackLagged

def printScrubTraces : IO Unit := do
  for duration in [:5] do
    for target in [:8] do
      let mut last : Int := 0
      for player in [:4] do
        let active := player % 2 == 0
        let (seek, time) := scrubReadback active last (Int.ofNat target - 2) player duration
        IO.println s!"{seek} {time} {active}"
        last := seek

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
  for count in [1:5] do
    for hit in [:count] do
      for travel in [:31] do
        for row in [:count] do
          let moved := scrollDistance hit row travel
          IO.println s!"{moved} {decide (moved > 0)}"
  for copies in [1:5] do
    for observes in [false, true] do
      for hit in [:copies] do
        IO.println (receives true false false copies hit hit)
        IO.println (receives false observes false 1 0 hit)
        IO.println (receives false observes true 1 0 hit)
        for row in [:copies] do
          IO.println (receives false observes true copies row hit)
  for lock in [true, false] do
    for d in List.range 41 ++ [100] do
      printDrag lock [d]
    for p in [:9] do
      for q in [1:13] do
        printDrag lock [p, q]
    for a in [:7] do
      for b in [:7] do
        for c in [:7] do
          printDrag lock [a, b, c]
  printFocusTraces
  printPageTraces
  printOptionTraces
  printPositionTraces
  printScrubTraces
