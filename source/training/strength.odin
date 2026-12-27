package training

import "core:math"

// The max test and the heavy session follow the protocols in "Effects of
// Different Loading Programs on Finger Strength in Rock Climbers" (2024).
HEAVY_ROUNDS :: 6
HEAVY_HOLD_S :: 10
HEAVY_REST_S :: 120

TEST_HOLD_S   :: 7
TEST_CHANGE_S :: 10 // from the left hand to the right
TEST_REST_S   :: 120
TEST_TRIES    :: 8
TEST_JUMP_KG  :: 5 // the most to add after a try

// Hard sessions, tests included, stay two days apart.
STRONG_RECOVERY_S :: 48 * 60 * 60

// Heavy hangs are for people who can hold their bodyweight on this edge.
READY_EDGE_MM :: 20

HEAVY_PERCENTS :: [3]int{85, 90, 95}

// Full crimps and two-finger pockets put too much on single pulleys to be
// loaded this hard. A max on a pinch or sloper says little about an edge.
is_strong_style :: proc(style: Style) -> bool {
	return style == .Half_Crimp || style == .Open_Hand || style == .Three_Finger_Drag
}

// The grip for heavy hangs and tests: the one picked for it, or else the first
// that will do, preferring those in rotation.
strong_grip :: proc(grips: []Grip) -> (index: int, ok: bool) {
	index = -1
	for g, i in grips {
		if !is_strong_style(g.style) {
			continue
		}
		if g.strong {
			return i, true
		}
		if index < 0 || g.enabled && !grips[index].enabled {
			index = i
		}
	}
	return index, index >= 0
}

pick_strong_grip :: proc(grips: []Grip, index: int) {
	for &g, i in grips {
		g.strong = i == index
	}
}

// Nobody tests a max on a hangboard with one hand and a foot on the floor.
strong_hands :: proc(s: Settings) -> Hands {
	return .Both if s.equipment == .Hangboard else s.hands
}

// Loads are always what the fingers hold in total. On a hangboard that starts
// with your bodyweight, and you attach or take off the difference.
own_weight :: proc(s: Settings) -> f64 {
	return s.bodyweight_kg if s.equipment == .Hangboard else 0
}

// Rounds what you attach down to half a kilo.
@(private)
attachable_kg :: proc(kg: f64, s: Settings) -> f64 {
	own := own_weight(s)
	return max(0.5, own + math.floor((kg - own) * 2 + 1e-6) / 2)
}

heavy_kg :: proc(grip: Grip, s: Settings, percent: int) -> (kg: f64, ok: bool) {
	limit := max_kg(grip, strong_hands(s))
	if limit <= 0 || s.equipment == .Hangboard && s.bodyweight_kg <= 0 {
		return 0, false
	}
	return attachable_kg(limit * f64(percent) / 100, s), true
}

// How much of your bodyweight you can hold on a 20 mm edge or a smaller one.
// 1 or more is enough for heavy hangs; one hand has to hold half as much.
// 0 means that nothing is known yet.
heavy_readiness :: proc(grips: []Grip, bodyweight_kg: f64) -> (share: f64) {
	if bodyweight_kg <= 0 {
		return 0
	}
	for g in grips {
		if is_strong_style(g.style) && g.edge_mm > 0 && g.edge_mm <= READY_EDGE_MM {
			share = max(share, g.max_both_kg / bodyweight_kg, g.max_one_kg * 2 / bodyweight_kg)
		}
	}
	return
}

// Seconds until the next heavy session or test; 0 when ready now.
strong_recovery_left :: proc(logs: []Log, now: f64) -> f64 {
	ended := 0.0
	for l in logs {
		if l.kind != .No_Hang {
			ended = max(ended, l.ended)
		}
	}
	return max(recovery_left(logs, now), clamp(ended + STRONG_RECOVERY_S - now, 0, STRONG_RECOVERY_S))
}

// ---- What a session runs with

// The settings for a kind of session, and a copy of the grips in which only
// the ones it uses are on. No grip is on when it cannot be done.
run_setup :: proc(store: Store, kind: Kind, allocator := context.allocator) -> (s: Settings, grips: [dynamic]Grip) {
	s = store.settings
	grips = make([dynamic]Grip, allocator)
	append(&grips, ..store.grips[:])
	if kind == .No_Hang {
		return
	}

	for &g in grips {
		g.enabled = false
	}
	s.hands = strong_hands(s)
	at, ok := strong_grip(grips[:])
	if !ok {
		return
	}
	kg: f64
	switch kind {
	case .No_Hang:
	case .Heavy:
		s.hold_s, s.rest_s = HEAVY_HOLD_S, HEAVY_REST_S
		s.minutes = HEAVY_ROUNDS * (HEAVY_HOLD_S + HEAVY_REST_S) / 60
		kg, ok = heavy_kg(grips[at], s, s.heavy_percent)
	case .Test:
		// One round. The rest between tries is not part of it.
		s.hold_s, s.rest_s = TEST_HOLD_S, TEST_HOLD_S + 2 * TEST_CHANGE_S
		s.minutes = 0
		kg = store.test.kg
		ok = kg > 0
	}
	set_weight_kg(&grips[at], s.hands, kg)
	grips[at].enabled = ok
	return
}

// The load on a grip in a session with this setup; 0 when it goes by feel.
run_kg :: proc(grip: Grip, s: Settings, kind: Kind) -> f64 {
	if kind == .No_Hang && s.equipment == .Hangboard {
		kg, _ := target_kg(grip, s.hands, s.load_percent)
		return kg
	}
	return weight_kg(grip, s.hands)
}

// ---- The max test

// A test in progress: one weight after another, each held for 7 seconds, until
// one is too heavy.
Strength_Test :: struct {
	started:     f64, // 0 when there is none
	rested_from: f64, // when the last try ended; 0 before the first
	style:       Style,
	edge_mm:     int,
	kg:          f64, // for the next try, or for the one just done while asking
	best:        f64, // the heaviest one held
	too_heavy:   f64, // the lightest one not held; 0 when there is none
	tries:       int,
	held:        int,
	asking:      bool, // a try is done and the person has not said how it went
}

// Before anything is known: 5 kg for two hands, half of that for one.
test_step :: proc(hands: Hands) -> f64 {
	return TEST_JUMP_KG if hands == .Both else TEST_JUMP_KG / 2.0
}

// Clears the test and suggests a first weight that leaves room to warm into it.
test_prepare :: proc(store: ^Store) {
	store.test = {}
	s := store.settings
	at, ok := strong_grip(store.grips[:])
	if !ok || s.bodyweight_kg <= 0 {
		return
	}
	hands := strong_hands(s)
	kg := s.bodyweight_kg
	if known := max_kg(store.grips[at], hands); known > 0 {
		kg = known - 4 * test_step(hands)
	} else if s.equipment == .Weights {
		kg /= 2 if hands == .Both else 4
	}
	store.test.kg = attachable_kg(kg, s)
}

test_begin :: proc(store: ^Store, now: f64) -> bool {
	at, ok := strong_grip(store.grips[:])
	if !ok || store.test.kg <= 0 {
		return false
	}
	store.test.started = now
	store.test.style = store.grips[at].style
	store.test.edge_mm = store.grips[at].edge_mm
	return true
}

// The weights that make sense for the next try.
test_range :: proc(test: Strength_Test) -> (lo, hi: f64) {
	lo, hi = 0.5, MAX_KG_MAX
	if test.best > 0 {
		lo, hi = test.best + 0.5, min(test.best + TEST_JUMP_KG, MAX_KG_MAX)
	}
	if test.too_heavy > 0 {
		hi = min(hi, test.too_heavy - 0.5)
	}
	return lo, max(lo, hi)
}

test_set_kg :: proc(test: ^Strength_Test, kg: f64) {
	lo, hi := test_range(test^)
	test.kg = clamp(tidy_kg(kg), lo, hi)
}

test_tried :: proc(test: ^Strength_Test, now: f64) {
	test.asking = true
	test.rested_from = now
}

// Takes in how the try went and suggests the next weight. over is true when
// another try would tell nothing new.
test_answer :: proc(test: ^Strength_Test, held: bool, hands: Hands) -> (over: bool) {
	if !test.asking {
		return false
	}
	test.asking = false
	test.tries += 1
	if held {
		test.held += 1
		test.best = test.kg
	} else {
		test.too_heavy = test.kg
	}

	gap := test.too_heavy - test.best
	if test.tries >= TEST_TRIES || test.best >= MAX_KG_MAX || test.too_heavy > 0 && gap < 1 {
		return true
	}
	switch {
	case test.too_heavy == 0:
		test_set_kg(test, test.best + test_step(hands))
	case test.best == 0:
		test_set_kg(test, test.too_heavy - test_step(hands))
	case:
		test_set_kg(test, test.best + math.floor(gap) / 2)
	}
	return false
}

test_rest_left :: proc(test: Strength_Test, now: f64) -> f64 {
	return 0 if test.rested_from <= 0 else clamp(test.rested_from + TEST_REST_S - now, 0, TEST_REST_S)
}

// Whether the test can go on after the app was closed.
test_is_recent :: proc(test: Strength_Test, now: f64) -> bool {
	return test.started > 0 && abs(now - max(test.started, test.rested_from)) <= RESUME_WITHIN_S
}

// What to log for the test. The caller fills in the local day and minute.
// ok is false when no weight was held.
test_log :: proc(store: Store, allocator := context.allocator) -> (log: Log, ok: bool) {
	test := store.test
	if test.started <= 0 || test.best <= 0 {
		return {}, false
	}
	log = Log {
		kind          = .Test,
		started       = test.started,
		ended         = test.rested_from,
		holds         = test.held,
		planned       = test.tries,
		equipment     = store.settings.equipment,
		hands         = strong_hands(store.settings),
		bodyweight_kg = store.settings.bodyweight_kg,
		loads         = make([dynamic]Load, allocator),
	}
	append(&log.loads, Load{style = test.style, edge_mm = test.edge_mm, kg = test.best, holds = test.held})
	return log, true
}

// A test that stopped while every weight was still held shows what you can hold
// at least, not your max.
@(private)
found_limit :: proc(log: Log) -> bool {
	return log.holds < log.planned || log.planned >= TEST_TRIES
}

// Sets the max of the grip that was tested. False when the test ended too early
// to say anything new.
apply_test :: proc(grips: []Grip, log: ^Log) -> (is_max: bool) {
	if log.kind != .Test || len(log.loads) == 0 {
		return false
	}
	load := log.loads[0]
	is_max = found_limit(log^)
	for &g in grips {
		if g.style == load.style && g.edge_mm == load.edge_mm {
			if found_limit(log^) || load.kg > max_kg(g, log.hands) {
				log.max_before = max_kg(g, log.hands)
				set_max_kg(&g, log.hands, load.kg)
				is_max = true
			}
		}
	}
	return
}

// Puts back the max from before a test that has been deleted, unless a later
// test or the person has changed it since.
take_back_test :: proc(grips: []Grip, logs: []Log, log: Log) {
	if !is_latest_test(logs, log) {
		return
	}
	load := log.loads[0]
	for &g in grips {
		if g.style == load.style && g.edge_mm == load.edge_mm && max_kg(g, log.hands) == load.kg {
			set_max_kg(&g, log.hands, log.max_before)
		}
	}
}

// Whether no later test in the list was done on the same grip.
is_latest_test :: proc(logs: []Log, log: Log) -> bool {
	if log.kind != .Test || len(log.loads) == 0 {
		return false
	}
	for l in logs {
		if l.kind == .Test && l.started > log.started && l.hands == log.hands && len(l.loads) > 0 && l.loads[0].style == log.loads[0].style && l.loads[0].edge_mm == log.loads[0].edge_mm {
			return false
		}
	}
	return true
}

Max_Point :: struct {
	started: f64,
	day:     int,
	kg:      f64,
}

// Every max measured on this grip in this way, oldest first.
max_history :: proc(logs: []Log, grip: Grip, equipment: Equipment, hands: Hands, allocator := context.allocator) -> [dynamic]Max_Point {
	points := make([dynamic]Max_Point, allocator)
	for l in logs {
		if l.kind != .Test || l.equipment != equipment || l.hands != hands || len(l.loads) == 0 {
			continue
		}
		load := l.loads[0]
		if load.style != grip.style || load.edge_mm != grip.edge_mm {
			continue
		}
		before := points[len(points) - 1].kg if len(points) > 0 else 0
		if found_limit(l) || load.kg > before {
			append(&points, Max_Point{l.started, l.day, load.kg})
		}
	}
	return points
}
