package training

import "core:encoding/json"
import "core:math"

// The session in progress, kept so that it survives the app being closed.
Saved_Session :: struct {
	kind:      Kind,
	saved_at:  f64, // 0 when there is none
	started:   f64,
	last_hold: f64, // when the latest completed hold ended
	index:     int,
	elapsed:   f64,
	done:      [dynamic]int,
}

RESUME_WITHIN_S :: 30 * 60

Store :: struct {
	version:  int,
	settings: Settings,
	grips:    [dynamic]Grip,
	logs:     [dynamic]Log,
	saved:    Saved_Session,
	test:     Strength_Test,
}

STORE_VERSION :: 1

default_store :: proc(allocator := context.allocator) -> Store {
	return Store {
		version  = STORE_VERSION,
		settings = default_settings(),
		grips    = default_grips(allocator),
		logs     = make([dynamic]Log, allocator),
		saved    = {done = make([dynamic]int, allocator)},
	}
}

destroy_store :: proc(s: ^Store) {
	delete(s.grips)
	for l in s.logs {
		delete_log(l)
	}
	delete(s.logs)
	delete(s.saved.done)
	s^ = {}
}

encode_store :: proc(s: Store, allocator := context.allocator) -> (data: []byte, ok: bool) {
	bytes, err := json.marshal(s, {use_enum_names = true}, allocator)
	return bytes, err == nil
}

// Reads saved data. Anything unreadable gives ok = false, anything out of
// range is pulled back into range.
decode_store :: proc(data: []byte, allocator := context.allocator) -> (s: Store, ok: bool) {
	s.settings = default_settings()
	if err := json.unmarshal(data, &s, allocator = allocator); err != nil || s.version != STORE_VERSION {
		destroy_store(&s)
		return {}, false
	}
	sanitize(&s)
	return s, true
}

sanitize :: proc(s: ^Store) {
	c := &s.settings
	c.hold_s = clamp(c.hold_s, HOLD_S_MIN, HOLD_S_MAX)
	c.rest_s = 20 if c.rest_s == 20 else 50
	c.minutes = clamp(c.minutes, MINUTES_MIN, MINUTES_MAX)
	c.load_percent = clamp(c.load_percent, LOAD_MIN, LOAD_MAX)
	c.bodyweight_kg = tidy_kg(c.bodyweight_kg)
	known := false
	for percent in HEAVY_PERCENTS {
		known ||= c.heavy_percent == percent
	}
	if !known {
		c.heavy_percent = HEAVY_PERCENTS[0]
	}
	s.test.kg = tidy_kg(s.test.kg)
	for &g in s.grips {
		g.edge_mm = clamp(g.edge_mm, 0, EDGE_MM_MAX)
		if g.max_kg > 0 {
			// It was typed in for whichever way of hanging was selected.
			if max_kg(g, c.hands) == 0 {
				set_max_kg(&g, c.hands, g.max_kg)
			}
			g.max_kg = 0
		}
		g.max_one_kg = tidy_kg(g.max_one_kg)
		g.max_both_kg = tidy_kg(g.max_both_kg)
		g.weight_one_kg = tidy_kg(g.weight_one_kg)
		g.weight_both_kg = tidy_kg(g.weight_both_kg)
	}
}

// Whole grams would be silly; 10 g steps cover every plate.
@(private)
tidy_kg :: proc(kg: f64) -> f64 {
	return math.round(clamp(kg, 0, MAX_KG_MAX) * 100) / 100
}

// Remembers where a session stopped.
save_session :: proc(store: ^Store, s: ^Session, kind: Kind, started, now: f64) {
	clear(&store.saved.done)
	for done, i in s.done {
		if done {
			append(&store.saved.done, i)
		}
	}
	store.saved.kind = kind
	store.saved.saved_at = now
	store.saved.started = started
	store.saved.last_hold = s.last_hold
	store.saved.index = s.index
	store.saved.elapsed = s.elapsed
}

forget_session :: proc(store: ^Store) {
	clear(&store.saved.done)
	store.saved.saved_at = 0
}

// Rebuilds an interrupted session, paused, if it is recent and still fits.
restore_session :: proc(store: ^Store, s: ^Session, now: f64) -> bool {
	saved := &store.saved
	if saved.saved_at <= 0 || abs(now - saved.saved_at) > RESUME_WITHIN_S {
		return false
	}
	settings, grips := run_setup(store^, saved.kind, context.temp_allocator)
	steps := build_plan(settings, grips[:])
	if saved.index < 0 || saved.index >= len(steps) {
		delete(steps)
		return false
	}
	session_start(s, steps, now)
	s.index = saved.index
	s.elapsed = clamp(saved.elapsed, 0, steps[saved.index].duration)
	s.last_hold = saved_last_hold(saved^)
	s.paused = true
	for i in saved.done {
		if i >= 0 && i < len(s.done) {
			s.done[i] = true
		}
	}
	return true
}

// What to log for a saved session that can no longer be resumed.
unfinished_log :: proc(store: ^Store) -> (log: Log, ok: bool) {
	saved := store.saved
	if saved.saved_at <= 0 {
		return {}, false
	}
	settings, grips := run_setup(store^, saved.kind, context.temp_allocator)
	steps := build_plan(settings, grips[:], context.temp_allocator)
	done := make([]bool, len(steps), context.temp_allocator)
	for i in saved.done {
		if i >= 0 && i < len(done) {
			done[i] = true
		}
	}
	return session_log(steps[:], done, saved.kind, settings, grips[:], saved.started, saved_last_hold(saved))
}

// Sums up a session, finished or not. The caller fills in the local day and
// minute. ok is false when no hold was completed.
session_log :: proc(steps: []Step, done: []bool, kind: Kind, s: Settings, grips: []Grip, started, ended: f64, allocator := context.allocator) -> (log: Log, ok: bool) {
	holds := make([]int, len(grips), context.temp_allocator)
	for step, i in steps {
		if step.kind == .Hold && done[i] {
			holds[step.grip] += 1
			log.holds += 1
		}
	}
	if log.holds == 0 {
		return {}, false
	}
	log.kind = kind
	log.started = started
	log.ended = ended
	log.planned = hold_count(steps)
	log.equipment = s.equipment
	log.hands = s.hands
	log.bodyweight_kg = s.bodyweight_kg
	log.loads = make([dynamic]Load, allocator)
	for n, i in holds {
		if n > 0 {
			g := grips[i]
			append(&log.loads, Load{style = g.style, edge_mm = g.edge_mm, kg = tidy_kg(run_kg(g, s, kind)), holds = n})
		}
	}
	return log, true
}

@(private)
saved_last_hold :: proc(saved: Saved_Session) -> f64 {
	// Data saved by the first version does not have the exact time.
	return saved.last_hold if saved.last_hold > 0 else saved.saved_at
}
