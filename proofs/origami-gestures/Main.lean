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

structure Hold where
  start : Nat
  fired : Bool
  deriving DecidableEq

def hold (previous : Option Hold) (down : Bool) (now delay : Nat) : Option Hold × Bool :=
  if !down then (none, false) else
    let s := previous.getD ⟨now, false⟩
    let fired := s.fired || decide (s.start + delay ≤ now)
    (some ⟨s.start, fired⟩, fired)

theorem tapRestarts (s : Option Window) (now d : Nat) :
    taps s true now d = (some ⟨s.isSome, none⟩, 0) := by rfl

theorem waiting (b : Bool) (last now d : Nat) (early : now < last + d) :
    taps (some ⟨b, some last⟩) false now d = (some ⟨b, some last⟩, 0) := by
  simp [taps, Nat.not_le_of_lt early]

theorem expiresOnce (b : Bool) (last now d t : Nat) (due : last + d ≤ now) :
    let out := taps (some ⟨b, some last⟩) false now d
    out.2 = (if b then 2 else 1) ∧ taps out.1 false t d = (none, 0) := by
  simp [taps, due]

theorem releaseCancels (s : Option Hold) (now d : Nat) : hold s false now d = (none, false) := by rfl

theorem holdThreshold (start now d : Nat) :
    (hold (some ⟨start, false⟩) true now d).2 = true ↔ start + d ≤ now := by simp [hold]

theorem heldUntilRelease (start now d : Nat) :
    hold (some ⟨start, true⟩) true now d = (some ⟨start, true⟩, true) := by rfl

def oldHeld (start now d : Nat) : Bool := decide (start + d ≤ now)

theorem increasingDelayUsedToCancel :
    oldHeld 0 1 1 = true ∧ oldHeld 0 2 4 = false ∧
    (hold (hold (hold none true 0 1).1 true 1 1).1 true 2 4).2 = true := by decide

theorem reachable : taps (taps (taps none true 0 2).1 false 1 2).1 false 3 2 = (none, 1) := by decide

#print axioms tapRestarts
#print axioms waiting
#print axioms expiresOnce
#print axioms releaseCancels
#print axioms holdThreshold
#print axioms heldUntilRelease
#print axioms increasingDelayUsedToCancel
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

namespace Clear

-- One imported ios.TextField with stable, uncabled text and mode. One finger
-- starts in the trailing column. Tap, cancellation and drag beyond slop are
-- already distinguished by the arena; no competing gestures or edits.
structure State where
  editing : Bool
  text : String
  pressed : Bool := false
  pending : Bool := false
  changed : Bool := false
  deriving DecidableEq

def visible (mode : Nat) (s : State) : Bool :=
  let writing := s.editing && !s.text.isEmpty
  match mode with
  | 1 => writing
  | 2 => !writing
  | 3 => true
  | _ => false

inductive Event where
  | down | idle | moveAway | tap | cancel | liftAway

def step (mode : Nat) (s : State) (event : Event) : State :=
  let next := { s with text := if s.pending then "" else s.text,
                       changed := s.pending && !s.text.isEmpty, pending := false }
  match event with
  | .down => { next with pressed := visible mode s }
  | .idle | .moveAway => next
  | .tap => { next with editing := true, pressed := false, pending := s.pressed }
  | .cancel | .liftAway => { next with pressed := false }

theorem modes (s : State) :
    visible 0 s = false ∧ visible 1 s = (s.editing && !s.text.isEmpty) ∧
    visible 2 s = !(visible 1 s) ∧ visible 3 s = true := by
  exact ⟨rfl, rfl, rfl, rfl⟩

theorem held (m : Nat) (e : Bool) (t : String) :
    let start : State := ⟨e, t, false, false, false⟩
    let down := step m start .down
    down = { start with pressed := visible m start } ∧
    step m down .idle = down ∧ step m down .moveAway = down ∧
    step m down .cancel = start ∧ step m down .liftAway = start := by
  exact ⟨rfl, rfl, rfl, rfl, rfl⟩

theorem delayedTap (m : Nat) (e : Bool) (t : String) (p : Bool) :
    let lift := step m ⟨e, t, p, false, false⟩ .tap
    let after := step m lift .idle
    lift = ⟨true, t, false, p, false⟩ ∧
    after = ⟨true, if p then "" else t, false, false, p && !t.isEmpty⟩ ∧
    step m after .idle = { after with changed := false } := by
  exact ⟨rfl, rfl, rfl⟩

-- Previously the column was an ordinary field tap: focus, but no clear.
theorem oldTapLeavesDraft :
    let start : State := { editing := false, text := "Draft" }
    let old := step 2 (step 2 start .tap) .idle
    let fixed := step 2 (step 2 (step 2 start .down) .tap) .idle
    old.text = "Draft" ∧ fixed.text = "" ∧ fixed.changed = true := by decide

#print axioms modes
#print axioms held
#print axioms delayedTap
#print axioms oldTapLeavesDraft

def report (m : Nat) (s : State) : IO Unit := do
  IO.println s!"{visible m s} {s.pressed} {s.editing} {s.changed} [{s.text}]"

-- Millionths in the range of the four choices. Negative inputs clamp to zero.
def choice (millionths : Int) : Nat :=
  min 3 ((millionths.toNat + 5) / 10 / 100000)

theorem choiceInRange (n : Int) : choice n ≤ 3 := Nat.min_le_left _ _

theorem snapsBeforeTruncation :
    choice 1999000 = 1 ∧ choice 1999999 = 2 ∧ 1999999 / 1000000 = 1 := by decide

#print axioms choiceInRange
#print axioms snapsBeforeTruncation

def printTraces : IO Unit := do
  for q in ([-1250000, 0, 750000, 1000000, 1500000, 1999000, 1999999,
             2000000, 2750000, 3000000, 4250000] : List Int) do
    let m := choice q
    IO.println m
    for editing in [false, true] do
      for text in ["", "Draft"] do
        for finish in [Event.tap, .cancel, .liftAway] do
          let mut s : State := { editing, text }
          report m s
          for event in [Event.down, .idle, .idle, if finish matches .liftAway then .moveAway else .idle,
                        finish, .idle, .idle] do
            s := step m s event
            report m s

end Clear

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

-- Index 0 is the document; positive indices are authored pages.
def interactionTarget (pages : Nat) (source : Option Nat) : Option Nat :=
  let id := source.getD 0
  if id = 0 then some 0 else if id ≤ pages then some id else none

theorem globalFollowsDocument (pages : Nat) :
    interactionTarget pages none = some 0 ∧ interactionTarget pages (some 0) = some 0 :=
  ⟨rfl, rfl⟩

theorem namedTarget (pages id : Nat) (present : id ≤ pages) :
    interactionTarget pages (some id) = some id := by
  by_cases h : id = 0 <;> simp [interactionTarget, h, present]

theorem danglingTarget (pages id : Nat) (missing : pages < id) :
    interactionTarget pages (some id) = none := by
  simp [interactionTarget, show id ≠ 0 by omega, Nat.not_le.mpr missing]

def oldGlobalTarget (pages : Nat) := if pages = 1 then some 1 else some 0
theorem oldTargetFollowedPage : oldGlobalTarget 1 ≠ interactionTarget 1 none := by decide

#print axioms globalFollowsDocument
#print axioms namedTarget
#print axioms danglingTarget
#print axioms oldTargetFollowedPage

def printTargetTraces : IO Unit := do
  for count in [:5] do
    for source in none :: (List.range (count + 2)).map some do
      match interactionTarget count source with
      | none => IO.println "unbound"
      | some id => IO.println id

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
  (seek, max 0 (min (if scrub then seek else player) duration))

theorem scrubReadsTarget (last target player duration : Int) (lo : 0 ≤ target) (hi : target ≤ duration) :
    scrubReadback true last target player duration = (target, target) := by
  simp [scrubReadback]
  omega

theorem releaseFollowsPlayer (last target player duration : Int) (lo : 0 ≤ player) (hi : player ≤ duration) :
    scrubReadback false last target player duration = (last, player) := by
  simp [scrubReadback]
  omega

theorem scrubWithinDuration (scrub : Bool) (last target player duration : Int) (h : 0 ≤ duration) :
    let time := (scrubReadback scrub last target player duration).2
    0 ≤ time ∧ time ≤ duration := by
  cases scrub <;> simp [scrubReadback] <;> omega

theorem releaseBeforeReady (last target player : Int) :
    scrubReadback false last target player 0 = (last, 0) := by
  simp [scrubReadback]
  omega

theorem rawPlayerOverran : (3 : Int) > 1 ∧ (scrubReadback false 2 0 3 1).2 = 1 := by decide

#print axioms releaseBeforeReady
#print axioms rawPlayerOverran

-- One enabled Video File step with a fixed source. `advanced` is the graph
-- clock after integration; the host supplies integral player and duration samples.
def videoTime (asyncMode scrub : Bool) (advanced target player duration : Nat) : Nat :=
  if scrub then min target duration else if asyncMode then min player duration else advanced

theorem seekWins (mode : Bool) (advanced target player duration : Nat) :
    videoTime mode true advanced target player duration = min target duration := by
  simp [videoTime]

theorem asyncReadsPlayer (advanced target player duration : Nat) :
    videoTime true false advanced target player duration = min player duration := by
  simp [videoTime]

theorem syncIgnoresPlayer (advanced target player duration : Nat) :
    videoTime false false advanced target player duration = advanced := by
  simp [videoTime]

theorem alwaysAsyncLostClock : videoTime true false 2 0 1 4 ≠ videoTime false false 2 0 1 4 := by decide

#print axioms seekWins
#print axioms asyncReadsPlayer
#print axioms syncIgnoresPlayer
#print axioms alwaysAsyncLostClock

def printClockTraces : IO Unit := do
  for mode in [false, true] do
    for seek in [false, true] do
      for target in [:6] do
        for player in [:6] do
          IO.println (videoTime mode seek 2 target player 4)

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
      for sample in [:6] do
        let active := sample % 2 == 0
        let (seek, time) := scrubReadback active last (Int.ofNat target - 2) (Int.ofNat sample - 2) duration
        IO.println s!"{seek} {time} {active}"
        last := seek

-- Spring integration is external. Sample progress in millionths of a screen.
def iosScreenVisible (shown : Nat) (entering : Bool) (push : Option Nat) : Bool :=
  decide (shown > 0) && (entering || decide (push.getD shown ≥ 1000))

theorem dismissalUsesPush (shown push : Nat) (moving : shown > 0) :
    iosScreenVisible shown false (some push) = decide (push ≥ 1000) := by
  simp [iosScreenVisible, moving]

theorem entryIgnoresCutoff (shown : Nat) (push : Option Nat) :
    iosScreenVisible shown true push = decide (shown > 0) := by
  simp [iosScreenVisible]

theorem previousModalVanishedEarly :
    iosScreenVisible 913 false none = false ∧ iosScreenVisible 913 false (some 1100) = true := by decide

#print axioms dismissalUsesPush
#print axioms entryIgnoresCutoff
#print axioms previousModalVanishedEarly

def printVisibilityTraces : IO Unit := do
  let samples := [0, 1, 913, 999, 1000, 1100, 1000000]
  for shown in samples do
    for entering in [false, true] do
      for push in none :: samples.map some do
        IO.println (iosScreenVisible shown entering push)

-- One unit is a quarter sweep. The switch reads the previous wrap, not the
-- one about to be computed. Fade integration is independent of this decision.
structure Sweep where
  position : Nat := 0
  active : Bool := false
  requested : Bool := false
  wrapped : Bool := false
  ending : Bool := false

def shimmerStep (s : Sweep) (request : Bool) (rate : Nat) : Sweep :=
  let ending := s.wrapped && !request
  let active := if request && !s.requested then true
                else if ending && !s.ending then false else s.active
  let next := s.position + if active then rate else 0
  let wrapped := decide (next > 4)
  ⟨if wrapped then 0 else next, active, request, wrapped, ending⟩

theorem sweepStartsImmediately (rate : Nat) (h : rate ≤ 4) :
    (shimmerStep {} true rate).position = rate := by
  simp [shimmerStep, Nat.not_lt.mpr h]

theorem sweepStopsAfterWrap (s : Sweep) (rate : Nat) (wrap : s.wrapped = true)
    (fresh : s.ending = false) (reset : s.position = 0) :
    (shimmerStep s false rate).active = false ∧ (shimmerStep s false rate).position = 0 := by
  simp [shimmerStep, wrap, fresh, reset]

def oldSweepAdvance (s : Sweep) (rate : Nat) : Nat :=
  let next := s.position + if s.active then rate else 0
  if next > 4 then 0 else next

theorem oldSweepMissedFirstStep :
    oldSweepAdvance {} 1 = 0 ∧ (shimmerStep {} true 1).position = 1 := by decide

#print axioms sweepStartsImmediately
#print axioms sweepStopsAfterWrap
#print axioms oldSweepMissedFirstStep

def printShimmerTraces : IO Unit := do
  for rate in [0, 1, 2, 4, 5] do
    for mask in [:256] do
      let mut sweep : Sweep := {}
      for frame in [:8] do
        sweep := shimmerStep sweep (mask.testBit frame) rate
        IO.println s!"{sweep.position} {sweep.active}"

namespace Edge

-- A content Interaction is a listener even if no child has a gesture.
def contentPage (armed inside child : Bool) : PageHit :=
  ⟨1, true, child || (armed && inside)⟩

theorem armedContentWins (child : Bool) (rest : List PageHit) :
    pageOwner true (contentPage true true child :: rest) = some 1 := by
  simp [contentPage, pageOwner]

theorem oldContentPassedThrough :
    let home : PageHit := ⟨0, true, true⟩
    pageOwner true [⟨1, true, false⟩, home] = some 0 ∧
      pageOwner true [contentPage true true false, home] = some 1 := by decide

#print axioms armedContentWins
#print axioms oldContentPassedThrough

-- One settled imported Push, no further navigation pulses, a constant Edge Swipe
-- input and at most one captured finger. Coordinates are sixteenths of a point
-- from the left; the idle pointer was at the centre. Only the uninterrupted
-- down frames are integrated. Smooth Value and reset timing do not feed those
-- positions or the first release decision.
structure Swipe where
  x : Int
  starting : Bool := false
  swiping : Bool := false
  dragging : Bool := false
  position : Int := 0
  add : Int := 0
  velocity : Int := 0

def down (s : Swipe) (enabled captured : Bool) (width x : Int) : Swipe :=
  let dx := x - s.x
  let starting := decide (5 * dx > 16) && decide (s.x < 30 * 16)
  let swiping := if starting && !s.starting then true else s.swiping
  let dragging := enabled && captured && swiping
  let held := if s.dragging && dragging then dx else 0
  let add := held + s.position
  ⟨x, starting, swiping, dragging, max 0 (min width add), add, add - s.add⟩

-- Touch Up zeros held, so Add is the clipped position. Sticky Boundaries
-- samples the *preceding* change in unclipped Add. Clear positive denominators
-- in add/width + flick/(width/12) > 1/2; assume the Double comparison agrees.
def willDismiss (s : Swipe) (width : Int) : Bool :=
  s.dragging && decide (2 * (s.position + 12 * s.velocity) > width)

-- Presented on the lift frame, then on the following idle frame.
def release (s : Swipe) (width : Int) : Bool × Bool :=
  (true, !willDismiss s width)

theorem startsFromEdge (x y width : Int) (enabled captured : Bool) :
    (down { x } enabled captured width y).dragging = true ↔
      enabled = true ∧ captured = true ∧ x < 480 ∧ y - x ≥ 4 := by
  cases enabled <;> cases captured <;> simp [down]
  omega

theorem firstDeltaDropped (x y width : Int) (positive : width > 0) :
    let s := down { x } true true width y
    s.position = 0 ∧ s.velocity = 0 ∧ release s width = (true, true) := by
  simp [down, release, willDismiss]
  omega

theorem tracksWhileDown (s : Swipe) (width x : Int)
    (latched : s.swiping = true) (active : s.dragging = true) :
    let next := down s true true width x
    next.dragging = true ∧ next.position = max 0 (min width (s.position + (x - s.x))) ∧
      next.velocity = s.position + (x - s.x) - s.add := by
  simp [down, latched, active, Int.add_comm (x - s.x)]

theorem releaseThreshold (s : Swipe) (width : Int) :
    release s width = (true, false) ↔
      s.dragging = true ∧ width < 2 * s.position + 24 * s.velocity := by
  simp [release, willDismiss]
  omega

theorem halfStays (s : Swipe) (width : Int)
    (tie : 2 * s.position + 24 * s.velocity = width) :
    release s width = (true, true) := by
  have notBeyond : ¬ 2 * (s.position + 12 * s.velocity) > width := by omega
  simp [release, willDismiss, notBeyond]

-- The former imported recognizer captured down at or inside 30 points
-- and applied the full distance from down, including the trigger movement.
def oldDragPosition (start x width : Int) : Int :=
  if start ≤ 30 * 16 then max 0 (min width (x - start)) else 0

theorem oldDragIncludedTrigger :
    let first := down { x := 400 } true true 4096 404
    let next := down first true true 4096 564
    oldDragPosition 400 404 4096 = 4 ∧ first.dragging = true ∧ first.position = 0 ∧
      next.position = 160 ∧ release next 4096 = (true, false) := by decide

#print axioms startsFromEdge
#print axioms firstDeltaDropped
#print axioms tracksWhileDown
#print axioms releaseThreshold
#print axioms halfStays
#print axioms oldDragIncludedTrigger

def trace (enabled captured : Bool) (xs : List Int) : IO Unit := do
  let mut s : Swipe := { x := 2048 }
  for x in xs do
    s := down s enabled captured 4096 x
    IO.println s!"{s.dragging} {4096 - s.position}"
  let (lift, idle) := release s 4096
  IO.println s!"{lift} {idle}"

def printTraces : IO Unit := do
  for enabled in [false, true] do
    for armed in [false, true] do
      for inside in [false, true] do
        for child in [false, true] do
          let owner := pageOwner true [contentPage armed inside child, ⟨0, true, true⟩]
          IO.println (decide (owner = some 0))
    for captured in [false, true] do
      for x in ([0, 400, 479, 480, 481, 2048] : List Int) do
        for dx in [-16, 0, 3, 4, 320] do
          let y := x + dx
          trace enabled captured [x, y]
          for a in [-16, 0, 160, 1840, 2048, 2240, 4400] do
            let z := y + a
            trace enabled captured [x, y, z]
            for b in [-192, -16, 0, 1, 16, 160, 2048] do
              trace enabled captured [x, y, z, z + b]

end Edge

namespace Append

-- One row with a constant empty Array. The result holds either no item (0)
-- or the positive item number sampled when Append last fired.
def step (held high fresh : Bool) (result item : Nat) : Nat :=
  if (fresh || held != high) && high then item else result

theorem freshEventSamples (held : Bool) (result item : Nat) :
    step held true true result item = item := by
  simp [step]

theorem heldLevelKeeps (level : Bool) (result item : Nat) :
    step level level false result item = result := by
  simp [step]

theorem fallingKeeps (result item : Nat) :
    step true false false result item = result := by
  simp [step]

-- Previously the pulse-to-Bool conversion lost freshness before evaluation.
theorem oldConsecutiveMiss :
    step true true false 1 2 = 1 ∧ step true true true 1 2 = 2 := by decide

#print axioms freshEventSamples
#print axioms heldLevelKeeps
#print axioms fallingKeeps
#print axioms oldConsecutiveMiss

def printTraces : IO Unit := do
  for mask in [:64] do
    let mut prior := false
    let mut older := false
    let mut direct := 0
    let mut delayed := 0
    for tick in [:8] do
      let high := mask.testBit tick
      direct := step prior high high direct (tick + 1)
      delayed := step older prior false delayed (tick + 1)
      IO.println s!"{direct} {delayed}"
      older := prior
      prior := high

end Append

namespace Restart

-- Each input is the trigger loop seen by one evaluated Restart patch.
def step (frame : Nat) (pending : Bool) (rows : List Bool) : Nat × Bool :=
  let current := if pending then 1 else frame + 1
  (current, decide (current > 1) && rows.any id)

theorem firstFrame (rows : List Bool) : step 0 false rows = (1, false) := by
  simp [step]

theorem deferred (frame : Nat) (h : 0 < frame) (rows : List Bool) (hit : true ∈ rows) :
    step frame false rows = (frame + 1, true) := by
  have next : frame + 1 > 1 := by omega
  simp [step, next, List.any_eq_true, hit]

theorem oneReset (frame : Nat) (rows : List Bool) :
    step frame true rows = (1, false) := by
  simp [step]

theorem laterRow : step 1 false [false, true] = (2, true) := by decide

#print axioms firstFrame
#print axioms deferred
#print axioms oneReset
#print axioms laterRow

def printTraces : IO Unit := do
  for mask in [:64] do
    let mut state := (0, false)
    for tick in [:8] do
      state := step state.1 state.2 [mask.testBit tick]
      IO.println state.1

end Restart

namespace Transfer

-- An input change replaces pending work unless Queue asks to finish it first.
def step (pending changed queue : Bool) : Bool × Bool :=
  (changed, pending && (!changed || queue))

theorem superseded (pending : Bool) : step pending true false = (true, false) := by
  simp [step]

theorem complete (queue : Bool) : step true false queue = (false, true) := by
  simp [step]

theorem queued : step true true true = (true, true) := by decide

def send (pulse allow : Bool) : Bool := pulse && allow

theorem consent (pulse allow : Bool) : send pulse allow = true ↔ pulse = true ∧ allow = true := by
  simp [send]

theorem reachable : send true true = true := by decide

#print axioms superseded
#print axioms complete
#print axioms queued
#print axioms consent
#print axioms reachable

def printTraces : IO Unit := do
  for mask in [:64] do
    let mut prior : Option Bool := none
    let mut pending := false
    for i in [:3] do
      let value := mask.testBit i
      let queue := mask.testBit (i + 3)
      let (next, finished) := step pending (prior != some value) queue
      IO.println s!"{next.toNat} {finished.toNat} {(send value queue).toNat}"
      prior := some value
      pending := next

end Transfer

namespace Socket

-- Command on a valid connection with a host slot. Frame one only publishes its ID.
def step (first active connect allow : Bool) : Bool × Nat :=
  if first then (active, 0)
  else
    let wanted := connect && allow
    (wanted, if wanted == active then 0 else if wanted then 1 else 2)

theorem noUnapprovedOpen (first active connect : Bool) :
    (step first active connect false).2 ≠ 1 := by
  cases first <;> cases active <;> cases connect <;> decide

theorem revoke (connect : Bool) : step false true connect false = (false, 2) := by
  cases connect <;> decide

theorem oneOpen : step false false true true = (true, 1) ∧ step false true true true = (true, 0) := by decide

#print axioms noUnapprovedOpen
#print axioms revoke
#print axioms oneOpen

def printTraces : IO Unit := do
  for mask in [:256] do
    let mut active := false
    for i in [:4] do
      let (next, command) := step (i == 0) active (mask.testBit i) (mask.testBit (i + 4))
      IO.println command
      active := next

end Socket

namespace Stream

-- One valid public address; approval belongs to the host, not the graph.
def resolve (requests localNetwork approved sameAddress playing : Bool) : Bool :=
  let stored := approved && requests && localNetwork
  if playing then sameAddress && stored else false

theorem access (r l a s p : Bool) :
    resolve r l a s p = true ↔ r = true ∧ l = true ∧ a = true ∧ s = true ∧ p = true := by
  cases r <;> cases l <;> cases a <;> cases s <;> cases p <;> decide

theorem reachable : resolve true true true true true = true := by decide

#print axioms access
#print axioms reachable

def printTraces : IO Unit := do
  for mask in [:32] do
    IO.println (resolve (mask.testBit 0) (mask.testBit 1) (mask.testBit 2)
      (mask.testBit 3) (mask.testBit 4)).toNat

end Stream

namespace OpenLink

-- One activation frame, two nonempty addresses, then the host's reply.
-- The first row hears a successful reply only if its request won or tied.
def firstResult (activated first second same cancelled opened : Bool) : Bool :=
  let firstRequested := activated && first
  let secondRequested := activated && second
  let wins := if secondRequested then same else true
  if cancelled then false else firstRequested && wins && opened

theorem authorized (a f s m c o : Bool) :
    firstResult a f s m c o = true ↔
      a = true ∧ f = true ∧ (s = false ∨ m = true) ∧ c = false ∧ o = true := by
  cases a <;> cases f <;> cases s <;> cases m <;> cases c <;> cases o <;> decide

theorem reachable : firstResult true true true true false true = true := by decide

#print axioms authorized
#print axioms reachable

def printTraces : IO Unit := do
  for mask in [:64] do
    IO.println (firstResult (mask.testBit 0) (mask.testBit 1) (mask.testBit 2)
      (mask.testBit 3) (mask.testBit 4) (mask.testBit 5)).toNat

end OpenLink

namespace RadioConsent

-- One write question, then a second connection to the same characteristic.
-- A late answer must not become a grant on that connection.
def granted (cancelOnLoss lost stopped disconnected approved : Bool) : Bool :=
  let waiting := !(cancelOnLoss && lost)
  let waiting := waiting && !stopped && !disconnected
  if waiting then approved else false

theorem staleBefore : granted false true false false true = true := by decide

theorem currentOnly (l s d a : Bool) :
    granted true l s d a = true ↔ l = false ∧ s = false ∧ d = false ∧ a = true := by
  cases l <;> cases s <;> cases d <;> cases a <;> decide

theorem reachable : granted true false false false true = true := by decide

#print axioms staleBefore
#print axioms currentOnly
#print axioms reachable

def printTraces : IO Unit := do
  for mask in [:16] do
    IO.println (granted true (mask.testBit 0) (mask.testBit 1) (mask.testBit 2) (mask.testBit 3)).toNat

end RadioConsent

namespace MapPin

-- For one nonempty ID, invalid entries never reserve it. The index is the
-- position among that ID's candidates, before geographic clipping.
def firstValid : List Bool → Option Nat
  | [] => none
  | true :: _ => some 0
  | false :: rest => (firstValid rest).map Nat.succ

theorem earlierWins (prefixRows later : List Bool) (h : firstValid prefixRows ≠ none) :
    firstValid (prefixRows ++ later) = firstValid prefixRows := by
  induction prefixRows with
  | nil => contradiction
  | cons head rest ih =>
    cases head
    · simp only [List.cons_append, firstValid]
      rw [ih (by intro e; simp [firstValid, e] at h)]
    · rfl

theorem skipped (n : Nat) (rest : List Bool) :
    firstValid (List.replicate n false ++ true :: rest) = some n := by
  induction n with
  | zero => rfl
  | succ n ih => simp [List.replicate_succ, firstValid, ih]

#print axioms earlierWins
#print axioms skipped

def printTraces : IO Unit := do
  for mask in [:256] do
    let rows := (List.range 8).map fun i => mask.testBit i
    IO.println ((firstValid rows).getD 8)

end MapPin

namespace Location

-- A row is true if its converted Override selects the device.
def request (xWired yWired : Bool) : List Bool → Bool
  | [] => false
  | device :: rest => (device && (!xWired || !yWired)) || request xWired yWired rest

theorem demand (x y : Bool) (rows : List Bool) :
    request x y rows = true ↔ true ∈ rows ∧ (x = false ∨ y = false) := by
  induction rows with
  | nil => simp [request]
  | cons head rest ih =>
    simp only [request, Bool.or_eq_true, Bool.and_eq_true, ih, List.mem_cons]
    cases head <;> simp <;> grind

-- An unconditional Location feeder requested GPS even for a city-only graph.
theorem presetOnly : true ≠ request false false [false] := by decide

#print axioms demand
#print axioms presetOnly

def printTraces : IO Unit := do
  for x in [false, true] do
    for y in [false, true] do
      for count in [:7] do
        for mask in [:2^count] do
          IO.println (request x y ((List.range count).map fun i => mask.testBit i))

end Location

namespace SensorDemand

-- The compiler separates independent microphones from feeders used only for metering.
def microphone (independent hasRows : Bool) (enabled : List Bool) : Bool :=
  independent || (hasRows && enabled.any id)

theorem gated (rows : Bool) (flags : List Bool) :
    microphone false rows flags = true ↔ rows = true ∧ true ∈ flags := by
  simp [microphone, List.any_eq_true]

theorem independentReader (rows : Bool) (flags : List Bool) :
    microphone true rows flags = true := by simp [microphone]

theorem formerlyAlwaysActive : true ≠ microphone false true [false] := by decide

def paired (independent rows : Bool) (switches : List (Bool × Bool)) : Bool :=
  microphone independent rows (switches.map fun p => p.1 && p.2)

theorem sameRow (rows : Bool) (switches : List (Bool × Bool)) :
    paired false rows switches = true ↔ rows = true ∧ (true, true) ∈ switches := by
  rw [paired, gated]
  simp [List.mem_map]

theorem enableAloneWasWrong :
    microphone false true [true, false] ≠ paired false true [(true, false), (false, true)] := by decide

def mapRequest (enabled allowed : Bool) (mode : Nat) : Bool :=
  enabled && allowed && decide (1 ≤ mode ∧ mode ≤ 3)

theorem optIn (enabled allowed : Bool) (mode : Nat) :
    mapRequest enabled allowed mode = true ↔
      enabled = true ∧ allowed = true ∧ 1 ≤ mode ∧ mode ≤ 3 := by
  simp [mapRequest, and_assoc]

theorem reachable : mapRequest true true 2 = true ∧ microphone false true [false, true] = true := by decide

#print axioms gated
#print axioms independentReader
#print axioms formerlyAlwaysActive
#print axioms sameRow
#print axioms enableAloneWasWrong
#print axioms optIn
#print axioms reachable

def printTraces : IO Unit := do
  for a in [false, true] do
    for b in [false, true] do
      for mode in [:5] do
        IO.println (mapRequest a b mode)
        IO.println (a && b && mode == 3)
      for mask in [:64] do
        IO.println (paired a b ((List.range 3).map fun i => (mask.testBit i, mask.testBit (i + 3))))

end SensorDemand

namespace Still

-- Request numbers stand for unique IDs. The prior shared Photo output
-- published the same reply to every reader, regardless of its request.
def receive (active : Bool) (pending reply previous picture : Nat) : Nat :=
  if active && pending == reply then picture else previous

theorem isolated (active : Bool) (pending reply previous picture : Nat)
    (stale : pending ≠ reply) : receive active pending reply previous picture = previous := by
  simp [receive, stale]

theorem disabled (pending reply previous picture : Nat) :
    receive false pending reply previous picture = previous := by simp [receive]

theorem delivered (request previous picture : Nat) :
    receive true request request previous picture = picture := by simp [receive]

theorem sharedPhotoWasDifferent : receive true 1 2 0 3 ≠ 3 := by decide

#print axioms isolated
#print axioms disabled
#print axioms delivered
#print axioms sharedPhotoWasDifferent

def printTraces : IO Unit := do
  for mask in [:4] do
    for reply in [:5] do
      for row in [:2] do
        IO.println (receive (mask.testBit row) (row + 2) reply 0 1)

end Still

namespace PicturePaste

-- One occupied candidate filename. Natural numbers stand for exact byte
-- identities, positive scales and optional original names (zero = absent).
def reuse (bytes scale name incomingBytes incomingScale incomingName : Nat) : Bool :=
  bytes == incomingBytes && scale == incomingScale && name == incomingName

theorem preservesIdentity (a s n b t m : Nat) :
    reuse a s n b t m = true ↔ a = b ∧ s = t ∧ n = m := by
  simp [reuse, and_assoc]

theorem samePixelsWereInsufficient :
    ∃ a s t : Nat, (a == a) = true ∧ reuse a s 0 a t 0 = false := by
  exact ⟨1, 1, 2, by decide⟩

theorem identicalCanShare (a s n : Nat) : reuse a s n a s n = true := by simp [reuse]

#print axioms preservesIdentity
#print axioms samePixelsWereInsufficient
#print axioms identicalCanShare

def printTraces : IO Unit := do
  for bytes in [:2] do
    for scale in [1:4] do
      for name in [:3] do
        for otherScale in [1:4] do
          for otherName in [:3] do
            IO.println (reuse 1 scale name bytes otherScale otherName)

end PicturePaste

namespace TouchSlots

-- A pinch borrows the first two unoccupied finger IDs, or sends no events.
def borrow (held : Nat → Bool) (ids : List Nat) : Option (Nat × Nat) :=
  match ids.filter (fun i => !held i) with
  | a :: b :: _ => some (a, b)
  | _ => none

theorem neverDisplaces (held : Nat → Bool) (ids : List Nat) (a b : Nat)
    (h : borrow held ids = some (a, b)) : held a = false ∧ held b = false := by
  unfold borrow at h
  split at h
  · next x y tail eq =>
      have free (i : Nat) (hi : i ∈ x :: y :: tail) : held i = false := by
        rw [← eq] at hi
        simpa using (List.mem_filter.mp hi).2
      cases h
      exact ⟨free a (by simp), free b (by simp)⟩
  · contradiction

theorem canBorrow : borrow (fun i => i == 1) (List.range 10) = some (0, 2) := by decide

#print axioms neverDisplaces
#print axioms canBorrow

def printTraces : IO Unit := do
  for mask in [:1024] do
    match borrow mask.testBit (List.range 10) with
    | some (a, b) => IO.println s!"{a} {b}"
    | none => IO.println "-"

end TouchSlots

namespace PointerButtons

-- Left, right and middle have indices 0, 1, 2. Unknown names map to 3.
def read : List Nat → Option (List Nat)
  | [] => some []
  | b :: bs => do
    let seen ← read bs
    if b < 3 ∧ b ∉ seen then some (b :: seen) else none

theorem exactSet (bs : List Nat) :
    read bs = if bs.Nodup ∧ bs.all (· < 3) then some bs else none := by
  induction bs with
  | nil => simp [read]
  | cons b bs ih =>
    rw [read, ih]
    simp only [List.nodup_cons, List.all_cons, Bool.and_eq_true, decide_eq_true_eq]
    by_cases a : bs.Nodup <;> by_cases c : bs.all (· < 3) = true <;>
      simp [a, c, and_comm]

theorem chord : read [2, 0, 1] = some [2, 0, 1] := by decide
theorem release : read [] = some [] := rfl

#print axioms exactSet
#print axioms chord
#print axioms release

def printTraces : IO Unit := do
  for n in [:5] do
    for code in [:4^n] do
      let names := (List.range n).map (fun i => code / 4^i % 4)
      match read names with
      | none => IO.println "-"
      | some buttons => IO.println ((buttons.map (fun b => 2^b)).sum : Nat)

end PointerButtons

namespace InputLimits

-- Compare finite numbers by rank. Absent bounds leave that side unrestricted.
def edit (lo hi : Option Int) (x : Int) : Int :=
  if let some a := lo then
    if x < a then a else
      match hi with
      | some b => if x > b then b else x
      | none => x
  else
    match hi with
    | some b => if x > b then b else x
    | none => x

theorem bounded (lo hi x : Int) (valid : lo ≤ hi) :
    lo ≤ edit (some lo) (some hi) x ∧ edit (some lo) (some hi) x ≤ hi := by
  simp only [edit]
  split <;> first | omega | (split <;> omega)

theorem unchanged (lo hi : Option Int) (x : Int)
    (above : ∀ a, lo = some a → a ≤ x) (below : ∀ b, hi = some b → x ≤ b) :
    edit lo hi x = x := by
  cases lo <;> cases hi <;> simp [edit] at * <;> first | omega | (split <;> omega)

theorem reachable : edit (some (-1)) (some 2) 7 = 2 := by decide

#print axioms bounded
#print axioms unchanged
#print axioms reachable

def printTraces : IO Unit := do
  let sides : List (Option Int) := [none, some (-2), some 0, some 2]
  for lo in sides do
    for hi in sides do
      if lo.getD (-3) ≤ hi.getD 3 then
        for i in [:9] do
          IO.println (edit lo hi (Int.ofNat i - 4))

end InputLimits

namespace Authored

-- Quarter steps, with the interpolated value scaled by four. This models exact
-- arithmetic, not floating-point overflow or the endpoint tolerance.
def arc (k a m b : Int) : Int :=
  let endpoint := if k > 2 then b else a
  4 * endpoint + (m - endpoint) * (4 - k) * k

theorem knots (a m b : Int) :
    arc 0 a m b = 4 * a ∧ arc 2 a m b = 4 * m ∧ arc 4 a m b = 4 * b := by
  simp [arc] <;> omega

theorem flat (k a : Int) : arc k a a a = 4 * a := by simp [arc]

def area (enabled : Bool) (mode : Int) (setup : Bool) : Bool × Bool × Nat :=
  (enabled, decide (mode ≠ 0), if setup then 1 else 0)

-- Nonnegative, integral inputs with room for the gaps, before float conversion.
def grid (i columns width height gap : Nat) :=
  let w := (width - (columns - 1) * gap) / columns
  (i % columns * (w + gap), i / columns * (height + gap), w)

theorem wraps (i columns width height gap : Nat) (hc : 0 < columns) :
    (grid (i + columns) columns width height gap).1 = (grid i columns width height gap).1 ∧
    (grid (i + columns) columns width height gap).2.1 =
      (grid i columns width height gap).2.1 + (height + gap) := by
  simp [grid, Nat.add_div_right _ hc, Nat.add_mul]

theorem hiddenStillEnabled (mode : Int) :
    (area true mode false).1 = true ∧ (area true mode false).2.2 = 0 := by simp [area]

theorem reachable : arc 1 2 10 (-6) = 32 ∧ arc 5 2 10 (-6) = -104 := by decide

#print axioms knots
#print axioms flat
#print axioms hiddenStillEnabled
#print axioms wraps
#print axioms reachable

def printTraces : IO Unit := do
  for i in [:17] do
    for a in [-2, 0, 3] do
      for m in [-2, 0, 3] do
        for b in [-2, 0, 3] do
          IO.println (arc (Int.ofNat i - 6) a m b)
  for enabled in [false, true] do
    for absolute in [false, true] do
      for setup in [false, true] do
        let (visible, placed, alpha) := area enabled (if absolute then 1 else 0) setup
        IO.println s!"{visible} {placed} {decide (alpha > 0)}"
  for columns in [1:9] do
    for i in [:32] do
      let (x, y, w) := grid i columns 367 100 2
      IO.println s!"{x} {y} {w}"

end Authored

namespace Sizing

-- Equal amounts, decoded (width, height) mode pairs, nonempty mode loop.
def sameMode (modes : List (Nat × Nat)) (row : Nat) (target : Nat × Nat) : Bool :=
  let current := modes[row % modes.length]?.getD (0, 0)
  current.1 == target.1 && current.2 == target.2

theorem repeats (xs : List (Nat × Nat)) (row : Nat) (target : Nat × Nat) :
    sameMode xs (row + xs.length) target = sameMode xs row target := by
  simp [sameMode]

theorem selected (xs : List (Nat × Nat)) (row : Nat) (target : Nat × Nat) (h : row < xs.length) :
    sameMode xs row target = true ↔ xs[row] = target := by
  simp [sameMode, Nat.mod_eq_of_lt h, List.getElem?_eq_getElem h, Prod.ext_iff]

theorem firstRowWasWrong :
    sameMode [(0, 0), (0, 3)] 0 (0, 0) ≠ sameMode [(0, 0), (0, 3)] 1 (0, 0) := by decide

#print axioms repeats
#print axioms selected
#print axioms firstRowWasWrong

def printTraces : IO Unit := do
  for w in [:4] do
    for h in [:4] do
      for x in [:4] do
        for y in [:4] do
          for i in [:5] do
            IO.println (sameMode [(w, h), (h, w)] i (x, y))

end Sizing

namespace Settings

-- Half-unit channels, before any display color conversion.
def encode (r g b a : Nat) := [("X", r), ("Y", g), ("Z", b), ("W", a)]

theorem channels (r g b a : Nat) :
    (encode r g b a).map Prod.snd = [r, g, b, a] := rfl

theorem oldWriterAddedFields (r g b a : Nat) (extra : List (String × Nat)) (h : extra ≠ []) :
    encode r g b a ++ extra ≠ encode r g b a := by
  simp [h]

def select (prev : Nat) : List Bool → Nat
  | [] => prev
  | true :: _ => 0
  | false :: rest => if rest.contains true then 1 + select prev rest else prev

theorem firstWins (prev n : Nat) (rest : List Bool) :
    select prev (List.replicate n false ++ true :: rest) = n := by
  induction n with
  | zero => simp [select]
  | succ n ih => simp [List.replicate_succ, select, ih, Nat.add_comm]

theorem holds (prev n : Nat) : select prev (List.replicate n false) = prev := by
  cases n <;> simp [List.replicate_succ, select]

#print axioms channels
#print axioms oldWriterAddedFields
#print axioms firstWins
#print axioms holds

def printTraces : IO Unit := do
  for r in [:3] do
    for g in [:3] do
      for b in [:3] do
        for a in [:3] do
          let pairs := encode r g b a
          IO.println s!"{pairs.length} {r} {g} {b} {a}"
  for prev in [:5] do
    for mask in [:32] do
      IO.println (select prev ((List.range 5).map fun bit => mask.testBit bit))

end Settings

namespace ScrollPlacement

-- On a free, clipped viewport, reject an occupied Position or any requested axis.
def accepts (x y position dx dy : Bool) : Bool :=
  (x || y) && !(position || (x && dx) || (y && dy))

theorem preservesOwners (x y p dx dy : Bool) (ok : accepts x y p dx dy = true) :
    p = false ∧ (x = true → dx = false) ∧ (y = true → dy = false) := by
  cases x <;> cases y <;> cases p <;> cases dx <;> cases dy <;> simp_all [accepts]

theorem independentAxis : accepts true false false false true = true := by decide

#print axioms preservesOwners
#print axioms independentAxis

def printTraces : IO Unit := do
  for x in [:3] do
    for y in [:3] do
      for mask in [:8] do
        IO.println (accepts (x != 0) (y != 0) (mask.testBit 0) (mask.testBit 1) (mask.testBit 2))

end ScrollPlacement

namespace GestureRows

-- One producer's rows are visited in copy order, counting disabled rows too.
def visit (used rows : Nat) := min rows (1000 - used)

theorem bounded (used rows : Nat) (h : used ≤ 1000) : used + visit used rows ≤ 1000 := by
  unfold visit
  omega

theorem fits (used rows : Nat) (h : used + rows ≤ 1000) : visit used rows = rows := by
  unfold visit
  omega

-- After an edge drag starts, each row reads its own Reset pulse.
def cancels (enabled reset : List Bool) (i : Nat) : Bool :=
  enabled[i % enabled.length]?.getD false && reset[i % reset.length]?.getD false

theorem independent (enabled a b : List Bool) (i : Nat)
    (same : a[i % a.length]? = b[i % b.length]?) :
    cancels enabled a i = cancels enabled b i := by simp [cancels, same]

theorem anyResetWasWrong :
    [false, true].contains true ≠ cancels [true] [false, true] 0 := by decide

#print axioms bounded
#print axioms fits
#print axioms independent
#print axioms anyResetWasWrong

def printTraces : IO Unit := do
  for used in [0, 1, 998, 999, 1000] do
    for rows in [0, 1, 2, 999, 1000] do
      IO.println (visit used rows)
  for mask in [:32] do
    let enabled := (List.range 3).map fun i => mask.testBit i
    let reset := (List.range 2).map fun i => mask.testBit (3 + i)
    for i in [:3] do IO.println (cancels enabled reset i)

end GestureRows

namespace ResourceLookup

-- 0 = absent, 1 = ID filename, 2 = original filename. Inputs are exact name hits.
def lookup (byID byName : Bool) : Nat :=
  if byID then 1 else if byName then 2 else 0

def selectFile (directID directName anyID anyName script : Bool) : Nat :=
  let file := lookup directID directName
  if file != 0 then file else if script then 0 else lookup anyID anyName

theorem directWins (a b c d script : Bool) (h : a || b) :
    selectFile a b c d script = lookup a b := by
  cases a <;> cases b <;> simp_all [selectFile, lookup]

theorem noSidecarScript (a b : Bool) : selectFile false false a b true = 0 := by
  simp [selectFile, lookup]

theorem flattenedLookupWasWrong :
    lookup true true ≠ selectFile false true true true false := by decide

#print axioms directWins
#print axioms noSidecarScript
#print axioms flattenedLookupWasWrong

def printTraces : IO Unit := do
  for mask in [:32] do
    IO.println (selectFile (mask.testBit 0) (mask.testBit 1) (mask.testBit 2)
      (mask.testBit 3) (mask.testBit 4))

end ResourceLookup

namespace ControllerPad

abbrev Point := Int × Int

def slot (p : Point) : List Point :=
  if p = (0, 0) then [] else [(p.1, -p.2)]

def readPad (pressed : Bool) (p q : Point) := (pressed, slot p ++ slot q)

theorem staysOrdered (b : Bool) (p q : Point) (hp : p ≠ (0, 0)) (hq : q ≠ (0, 0)) :
    readPad b p q = (b, [(p.1, -p.2), (q.1, -q.2)]) := by simp [readPad, slot, hp, hq]

theorem releaseFirst (b : Bool) (q : Point) :
    readPad b (0, 0) q = (b, slot q) := by simp [readPad, slot]

theorem bounded (b : Bool) (p q : Point) : (readPad b p q).2.length ≤ 2 := by
  simp only [readPad, List.length_append, slot]
  split <;> split <;> simp

theorem bothActive : readPad false (1, 0) (0, 1) = (false, [(1, 0), (0, -1)]) := by decide

#print axioms staysOrdered
#print axioms releaseFirst
#print axioms bounded
#print axioms bothActive

def printTraces : IO Unit := do
  for b in [false, true] do
    for x in [(-1 : Int), 0, 1] do
      for y in [(-1 : Int), 0, 1] do
        for u in [(-1 : Int), 0, 1] do
          for v in [(-1 : Int), 0, 1] do
            let (pressed, points) := readPad b (x, y) (u, v)
            IO.println s!"{pressed} {points}"

end ControllerPad

namespace TouchPort

-- Lowercased label, or an empty string for no route.
def resolve (gesture : Bool) (tag : Nat) (label : String) : String :=
  match tag with
  | 1001 => "down"
  | 1010 => "position"
  | 1002 => if gesture then "tap" else ""
  | 1003 => if gesture then "" else "tap"
  | 1004 => if gesture then "velocity" else ""
  | 1005 => if gesture then "translation" else "force"
  | 0 => if ["down", "position", "tap"].contains label then label
         else if gesture then (if ["velocity", "translation"].contains label then label else "")
         else if label == "force" then label else ""
  | _ => ""

theorem tapSurvivesRename (g : Bool) (name : String) :
    resolve g (if g then 1002 else 1003) name = "tap" := by cases g <;> rfl

theorem sameTagDifferentType (name : String) :
    resolve true 1005 name = "translation" ∧ resolve false 1005 name = "force" := by
  constructor <;> rfl

theorem nameOnlyMissesRenamedTap : ("down" : String) ≠ resolve true 1002 "down" := by decide

#print axioms tapSurvivesRename
#print axioms sameTagDifferentType
#print axioms nameOnlyMissesRenamedTap

def printTraces : IO Unit := do
  for g in [false, true] do
    for tag in [0, 1001, 1002, 1003, 1004, 1005, 1010, 9999] do
      for label in ["", "tap", "down", "position", "velocity", "translation", "force"] do
        IO.println (resolve g tag label)

end TouchPort

namespace Movie

-- Abstraction of a row: UUID equality is reduced to whether a request is
-- still present on this camera. Only its pending UUID can supply a reply.
structure Row where
  active : Option Bool
  pending : Option Bool
  deriving DecidableEq

def step (row : Row) (facing : Option Bool) (held : Bool) (reply : Option Bool) : Row × Bool :=
  let active := if row.active == facing then row.active else none
  let pending := if row.pending == facing then row.pending else none
  if !(held && facing.isSome) && active.isSome then
    (⟨none, active⟩, false)
  else
    let next := if held then facing else none
    if pending.isSome && reply.isSome then (⟨next, none⟩, reply.getD false)
    else (⟨next, pending⟩, false)

theorem releaseWins (f : Bool) (older reply : Option Bool) :
    step ⟨some f, older⟩ (some f) false reply = (⟨none, some f⟩, false) := by
  cases f <;> rfl

theorem onlyMatchingSuccess (row : Row) (facing reply : Option Bool) (held : Bool)
    (accepted : (step row facing held reply).2) :
    row.pending = facing ∧ facing ≠ none ∧ reply = some true := by
  revert accepted
  rcases row with ⟨a, p⟩
  cases a <;> cases p <;> cases facing <;> cases reply <;> cases held <;>
    simp [step] <;> grind

theorem deliverable : step ⟨none, some false⟩ (some false) true (some true) =
    (⟨some false, none⟩, true) := by decide

#print axioms releaseWins
#print axioms onlyMatchingSuccess
#print axioms deliverable

def printTraces : IO Unit := do
  let cameras := [none, some false, some true]
  for first in cameras do
    for release in [false, true] do
      for next in cameras do
        for held in [false, true] do
          for reply in cameras do
            let a := (step ⟨none, none⟩ first true none).1
            let b := (step a first (!release) none).1
            let (c, sent) := step b next held reply
            IO.println s!"{c.active.isSome} {c.pending.isSome} {sent}"

end Movie

namespace ChildSample

-- After parsing iImage1.eval, only the argument widths affect admission.
def accepts (widths : List Int) : Bool :=
  !widths.contains (-1) && widths == [2]

theorem onlyCoordinate (widths : List Int) : accepts widths = true ↔ widths = [2] := by
  constructor
  · intro h
    exact of_decide_eq_true (by simpa using (Bool.and_eq_true_iff.mp h).2)
  · rintro rfl
    decide

def oldAccepts (widths : List Int) (inHelper : Bool) : Bool := accepts widths && !inHelper

theorem helperPreviouslyRejected : oldAccepts [2] true = false ∧ accepts [2] = true := by
  decide

#print axioms onlyCoordinate
#print axioms helperPreviouslyRejected

def printTraces : IO Unit := do
  let widths : List Int := [-1, 0, 1, 2, 3, 4]
  for _ in [:2] do
    for args in [[]] ++ widths.map (fun w => [w]) ++ widths.flatMap (fun a => widths.map (fun b => [a,b])) do
      IO.println (accepts args)

end ChildSample

namespace StoredGradient

-- The wire decoder has already checked the type byte and read the stop tables.
def decode (kind : Nat) (stops : List Nat) : Option (Bool × List Nat) :=
  if kind == 1 || kind == 2 then
    if stops.length > 1 then some (kind == 2, stops) else none
  else none

theorem preservesOrder (kind : Nat) (stops : List Nat) (valid : kind = 1 ∨ kind = 2)
    (multiple : 1 < stops.length) : decode kind stops = some (kind == 2, stops) := by
  rcases valid with rfl | rfl <;> simp [decode, multiple]

theorem singleIsSolid (kind stop : Nat) : decode kind [stop] = none := by
  simp [decode]

theorem firstAloneLosesStops : [10, 20, 30].take 1 ≠ [10, 20, 30] := by decide

#print axioms preservesOrder
#print axioms singleIsSolid
#print axioms firstAloneLosesStops

def printTraces : IO Unit := do
  for kind in [:4] do
    for count in [:9] do
      match decode kind (List.range count).reverse with
      | some (radial, stops) => IO.println s!"{radial} {stops}"
      | none => IO.println "solid"

end StoredGradient

namespace ScreenStack

-- The initial page stays put. Only the imported pages above it are in this list.
def present (page : Nat) (stack : List Nat) : List Nat :=
  if page ∈ stack then stack else stack ++ [page]

def dismiss (page : Nat) : List Nat → List Nat
  | [] => []
  | p :: rest => if p = page then rest else p :: dismiss page rest

theorem noDuplicate (page : Nat) (s : List Nat) (h : page ∈ s) : present page s = s := by
  simp [present, h]

theorem keepsAbove (page : Nat) (below above : List Nat) (h : page ∉ below) :
    dismiss page (below ++ page :: above) = below ++ above := by
  induction below with
  | nil => simp [dismiss]
  | cons p ps ih =>
    simp only [List.mem_cons, not_or] at h
    simp [dismiss, Ne.symm h.1, ih h.2]

theorem absent (page : Nat) (s : List Nat) (h : page ∉ s) : dismiss page s = s := by
  induction s with
  | nil => rfl
  | cons p ps ih =>
    simp only [List.mem_cons, not_or] at h
    simp [dismiss, Ne.symm h.1, ih h.2]

theorem oldBackClosedWrongPage :
    [1, 2].dropLast ≠ dismiss 1 [1, 2] ∧ [2].dropLast ≠ dismiss 1 [2] := by decide

#print axioms noDuplicate
#print axioms keepsAbove
#print axioms absent
#print axioms oldBackClosedWrongPage

def printTraces : IO Unit := do
  for _ in [:3] do
    for a in [:4] do
      for b in [:4] do
        for c in [:4] do
          let mut s : List Nat := []
          for event in [a, b, c] do
            let page := event / 2 + 1
            s := if event % 2 = 0 then present page s else dismiss page s
            IO.println (0 :: s)

end ScreenStack

namespace PlaybackPort

-- Label is lowercased, and an empty string means no transport control.
def input (layer tag : Nat) (label : String) : String :=
  match tag with
  | 1 => "enable"
  | 23 => if layer == 7007 then "video" else ""
  | 505 => if layer == 7021 then "video" else ""
  | 141 => "play"
  | 142 => "scrub"
  | 143 => "scrubTime"
  | 144 => "rate"
  | 145 => "loop"
  | 146 => if layer == 7021 then "" else "volume"
  | 147 => if layer == 7007 then "playback" else ""
  | 148 => if layer == 7012 then "url" else ""
  | 0 =>
    match label with
    | "enable" | "visible" => "enable"
    | "video" | "animation" | "lottie" | "lottie animation" => if layer == 7012 then "" else "video"
    | "play" | "playing" => "play"
    | "scrub" => "scrub"
    | "scrub time" => "scrubTime"
    | "rate" | "playback rate" => "rate"
    | "loop" => "loop"
    | "volume" => if layer == 7021 then "" else "volume"
    | "playback" | "playback type" => if layer == 7007 then "playback" else ""
    | "url" => if layer == 7012 then "url" else ""
    | _ => ""
  | _ => ""

theorem rename (layer tag : Nat) (a b : String) (h : tag ≠ 0) :
    input layer tag a = input layer tag b := by
  unfold input
  split <;> simp_all

theorem streamHasNoFileInput (tag : Nat) (name : String) : input 7012 tag name ≠ "video" := by
  unfold input
  split <;> try decide
  split <;> decide

theorem oldLabelLostRate : input 7007 0 "loop" ≠ input 7007 144 "loop" := by decide

#print axioms rename
#print axioms streamHasNoFileInput
#print axioms oldLabelLostRate

def printTraces : IO Unit := do
  for layer in [7007, 7012, 7021] do
    for tag in [0, 1, 23, 505, 141, 142, 143, 144, 145, 146, 147, 148, 999] do
      for label in ["", "enable", "visible", "video", "animation", "lottie", "lottie animation",
                    "play", "playing", "scrub", "scrub time", "rate", "playback rate", "loop",
                    "volume", "playback", "playback type", "url"] do
        IO.println (input layer tag label)

end PlaybackPort

namespace ScreenSelector

-- At rest the presenter owns the style, not every Navigate targeting this page.
def select (imported owner : Bool) (current next : Nat) : Nat :=
  if imported && owner && next < 3 then next else current

theorem foreignCannotRetarget (imported : Bool) (current next : Nat) :
    select imported false current next = current := by simp [select]

theorem followsOwner (current next : Nat) (h : next < 3) :
    select true true current next = next := by simp [select, h]

theorem fixedOnArrivalMissesModal : select true true 0 1 ≠ 0 := by decide

#print axioms foreignCannotRetarget
#print axioms followsOwner
#print axioms fixedOnArrivalMissesModal

def printTraces : IO Unit := do
  for imported in [false, true] do
    for owner in [false, true] do
      for current in [:3] do
        for next in [:5] do
          IO.println (select imported owner current next)

end ScreenSelector

namespace ImportedIndex

-- The argument is the integral part after the source's floating-point grid snap.
def narrow (n : Int) : Int :=
  if n ≥ 9223372036854775808 then 9223372036854775807
  else if n ≤ -9223372036854775808 then -9223372036854775808 else n

theorem inRange (n : Int) (lo : -9223372036854775808 ≤ n) (hi : n < 9223372036854775808) :
    narrow n = n := by
  unfold narrow
  split
  · omega
  · split <;> omega

theorem oldClampLostRow :
    narrow 2000000000000000 % 3 ≠ (1000000000000000 : Int) % 3 := by decide

def groupEnd (start rows count : Int) : Int :=
  if count = -1 ∨ count < -start then rows else start + min (rows - start) count

theorem bounded (start rows count : Int) (h : 0 ≤ start) (k : start < rows) :
    0 ≤ groupEnd start rows count ∧ groupEnd start rows count ≤ rows := by
  unfold groupEnd
  split <;> omega

theorem fillsRemainder (start rows count : Int) (h : rows - start ≤ count) :
    groupEnd start rows count = rows := by unfold groupEnd; split <;> omega

#print axioms inRange
#print axioms oldClampLostRow
#print axioms bounded
#print axioms fillsRemainder

def printTraces : IO Unit := do
  for n in ([-10000000000000000000, -2000000000000000, -2, 0, 1, 2000000000000000,
             10000000000000000000] : List Int) do
    IO.println (narrow n)
    for start in [0:5] do
      -- The first row is false, all following rows true.
      IO.println (decide (groupEnd start 5 (narrow n) > max start 1))

end ImportedIndex

namespace SceneScale

def axis (x saved : Int) := if saved = -10000 then x else saved

theorem independent (x y : Int) (h : y ≠ -10000) : axis x y = y := by simp [axis, h]
theorem follows (x : Int) : axis x (-10000) = x := by simp [axis]
theorem oldUniformLostMirror : axis 2 (-3) ≠ 2 := by decide

#print axioms independent
#print axioms follows
#print axioms oldUniformLostMirror

def printTraces : IO Unit := do
  let axes : List Int := [-10000, -3, 0, 1, 2]
  for x in ([-2, 0, 3] : List Int) do
    for y in axes do
      for z in axes do
        IO.println s!"{x} {axis x y} {axis x z}"

end SceneScale

namespace GradientFlow

-- Count stops, not channels. Quarter steps include both exact endpoints.
def transition (a b step : Nat) : Nat :=
  if step = 0 then a else if step = 4 then b
  else if a = 0 then b else if b = 0 then a
  else if a = b then a else if step ≥ 2 then b else a

def sample (held input : Nat) (on reset : Bool) : Nat :=
  if on then input else if reset then 1 else held

theorem switches (a b step : Nat) (ha : 0 < a) (hb : 0 < b) :
    transition a b step = if step ≥ 2 then b else a := by
  by_cases h : step ≥ 2
  · by_cases e : a = b <;> simp [transition, h, show step ≠ 0 by omega, e, Nat.ne_of_gt ha, Nat.ne_of_gt hb]
  · simp [transition, h, show step ≠ 4 by omega, Nat.ne_of_gt ha, Nat.ne_of_gt hb]

theorem emptyStart (b step : Nat) (hp : step ≠ 0) :
    transition 0 b step = b := by simp [transition, hp]

theorem sampleWins (held input : Nat) (reset : Bool) :
    sample held input true reset = input := by simp [sample]

theorem holds (held input : Nat) : sample held input false false = held := by simp [sample]

theorem flattenLosesStops : sample 1 (transition 2 3 2) true true ≠ 1 := by decide

#print axioms switches
#print axioms emptyStart
#print axioms sampleWins
#print axioms holds
#print axioms flattenLosesStops

def printTraces : IO Unit := do
  for a in [:5] do
    for b in [:5] do
      let mut previous := 1
      let mut held := 1
      for step in [:5] do
        let n := transition a b step
        for on in [false, true] do
          for reset in [false, true] do
            held := sample held previous on reset
            IO.println s!"{n} {previous} {held}"
            previous := n

end GradientFlow

namespace GradientCombine

-- Stop counts and which geometry survives, independently of channel arithmetic.
def combine (a b step : Nat) (offset : Bool) : Nat :=
  if offset then a else if a = 0 then b else if b = 0 then a
  else if a = b then a else if step ≥ 2 then b else a

theorem offsetKeepsCount (a b step : Nat) : combine a b step true = a := by simp [combine]

theorem emptyYields (a step : Nat) : combine a 0 step false = a := by
  simp [combine]
  exact Eq.symm

theorem halfway (a b : Nat) (hb : 0 < b) : combine a b 2 false = b := by
  simp [combine, Nat.ne_of_gt hb]

theorem oldProjectionLostStops : combine 3 2 4 true ≠ 1 := by decide

#print axioms offsetKeepsCount
#print axioms emptyYields
#print axioms halfway
#print axioms oldProjectionLostStops

def printTraces : IO Unit := do
  for a in [:5] do
    for b in [:5] do
      for step in [:5] do
        for offset in [false, true] do
          IO.println (combine a b step offset)

end GradientCombine

namespace StylePort

def input : Nat → String
  | 1100 => "start" | 1101 => "length"
  | 16 => "font" | 17 => "size"
  | 11 => "color" | 6 => "background" | 18 => "stroke" | 20 => "width"
  | 180 => "spacing" | 185 => "decoration" | 186 => "transform"
  | _ => ""

theorem fontSurvivesRename (name : String) (position : Nat) :
    (fun (_ : String) (_ : Nat) => input 16) name position = "font" := rfl

theorem oldFirstSlot : input 16 ≠ "start" := by decide

#print axioms fontSurvivesRename
#print axioms oldFirstSlot

def printTraces : IO Unit := do
  for tag in [:1202] do
    IO.println (input tag)

end StylePort

namespace EditableColor

-- Channel values stand for exactly decoded doubles, before display quantization.
structure Color where
  rgb : Int × Int × Int
  alpha : Nat
  source : Option Nat
  deriving DecidableEq

def edit (old : Color) (rgb : Int × Int × Int) (alpha : Nat) : Color :=
  if old.rgb = rgb then { old with alpha } else ⟨rgb, alpha, none⟩

theorem opacityKeepsSource (old : Color) (alpha : Nat) :
    edit old old.rgb alpha = { old with alpha } := by simp [edit]

theorem channelsInvalidateSource (old : Color) (rgb : Int × Int × Int) (alpha : Nat)
    (changed : old.rgb ≠ rgb) : (edit old rgb alpha).source = none := by simp [edit, changed]

theorem hexClipsExtendedRed : min 255 (max 0 (300 : Int)) ≠ 300 := by decide

#print axioms opacityKeepsSource
#print axioms channelsInvalidateSource
#print axioms hexClipsExtendedRed

def printTraces : IO Unit := do
  let old : Color := ⟨(300, -20, 40), 127, some 1⟩
  for r in [0, 255, 300] do
    for g in [-20, 0] do
      for b in [40, 100] do
        for a in [0, 127, 255] do
          let c := edit old (r, g, b) a
          IO.println s!"{c.rgb.1} {c.rgb.2.1} {c.rgb.2.2} {c.alpha} {c.source.isSome}"

end EditableColor

namespace LayerInput

def stroke (tag : Nat) (name : String) (index : Nat) (trim : Option Nat) : String :=
  match tag with
  | 18 => "strokeColor"
  | 20 => "strokeWidth"
  | 21 => "strokeStart"
  | 22 => "strokeEnd"
  | 0 =>
    match name with
    | "Stroke Color" => "strokeColor"
    | "Color" => if trim == some (index + 2) then "strokeColor" else ""
    | "Stroke Width" => "strokeWidth"
    | "Width" => if trim == some (index + 1) then "strokeWidth" else ""
    | "Stroke Start" | "Start" => "strokeStart"
    | "Stroke End" | "End" => "strokeEnd"
    | _ => ""
  | _ => ""

theorem renamedStroke (name : String) (index : Nat) (trim : Option Nat) :
    stroke 18 name index trim = "strokeColor" ∧ stroke 20 name index trim = "strokeWidth" ∧
    stroke 21 name index trim = "strokeStart" ∧ stroke 22 name index trim = "strokeEnd" :=
  ⟨rfl, rfl, rfl, rfl⟩

theorem legacyColor (index : Nat) (trim : Option Nat) :
    stroke 0 "Color" index trim = "strokeColor" ↔ trim = some (index + 2) := by
  simp [stroke]

theorem fillIsNotStroke (index : Nat) (trim : Option Nat) :
    stroke 6 "Stroke Color" index trim = "" := rfl

def storePulse (p : Bool) := if p then false else p
theorem reopenPulse (p : Bool) : storePulse p = false := by cases p <;> rfl
theorem oldPulseFired : (id true) ≠ storePulse true := by decide

#print axioms renamedStroke
#print axioms legacyColor
#print axioms fillIsNotStroke
#print axioms reopenPulse
#print axioms oldPulseFired

def printTraces : IO Unit := do
  for tag in [0, 6, 18, 20, 21, 22, 27] do
    for name in ["Color", "Width", "Start", "End", "Stroke Color", "Stroke Width", "Stroke Start", "Stroke End", "Fill", ""] do
      for index in [:4] do
        for trim in [none, some 0, some 1, some 2, some 3, some 4] do
          IO.println (stroke tag name index trim)
  for p in [false, true] do
    IO.println (storePulse p)

end LayerInput

namespace ReplayRow

-- Visible copies of one view in depth-first order; hidden rows leave holes.
def target (requested : Option Nat) : List Nat → Option Nat
  | [] => none
  | row :: rows => if requested = none ∨ requested = some row then some row else target requested rows

theorem exact (wanted : Nat) (rows : List Nat) :
    target (some wanted) rows = if wanted ∈ rows then some wanted else none := by
  induction rows with
  | nil => simp [target]
  | cons row rest ih =>
    by_cases h : wanted = row
    · simp [target, h]
    · simp [target, h, ih]

theorem first (rows : List Nat) : target none rows = rows.head? := by
  cases rows <;> simp [target]

theorem oldMissedSecond : ([0, 1] : List Nat).head? ≠ target (some 1) [0, 1] := by decide

#print axioms exact
#print axioms first
#print axioms oldMissedSecond

def printTraces : IO Unit := do
  for mask in [:64] do
    let rows := (List.range 6).filter fun i => mask.testBit i
    for wanted in [none, some 0, some 1, some 2, some 3, some 4, some 5, some 6] do
      IO.println ((target wanted rows).map (fun i => toString (10 + 40 * i)) |>.getD "missing")

end ReplayRow

def main : IO Unit := do
  for schedule in [:6] do
    for mask in [:256] do
      let mut w := none
      let mut h := none
      for t in [:12] do
        let pressed := mask.testBit t
        let d := if schedule < 5 then schedule else if t < 2 then 1 else 4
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
  Clear.printTraces
  printPageTraces
  printTargetTraces
  printOptionTraces
  printPositionTraces
  printScrubTraces
  printClockTraces
  printVisibilityTraces
  printShimmerTraces
  Edge.printTraces
  Append.printTraces
  Restart.printTraces
  Transfer.printTraces
  Socket.printTraces
  Stream.printTraces
  OpenLink.printTraces
  RadioConsent.printTraces
  MapPin.printTraces
  Location.printTraces
  SensorDemand.printTraces
  Still.printTraces
  PicturePaste.printTraces
  TouchSlots.printTraces
  PointerButtons.printTraces
  InputLimits.printTraces
  Authored.printTraces
  Sizing.printTraces
  Settings.printTraces
  ScrollPlacement.printTraces
  GestureRows.printTraces
  ResourceLookup.printTraces
  ControllerPad.printTraces
  TouchPort.printTraces
  Movie.printTraces
  ChildSample.printTraces
  StoredGradient.printTraces
  ScreenStack.printTraces
  PlaybackPort.printTraces
  ScreenSelector.printTraces
  ImportedIndex.printTraces
  SceneScale.printTraces
  GradientFlow.printTraces
  GradientCombine.printTraces
  StylePort.printTraces
  EditableColor.printTraces
  LayerInput.printTraces
  ReplayRow.printTraces
