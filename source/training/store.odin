package training

import "core:encoding/json"
import "core:math"

// The session in progress, kept so that it survives the app being closed.
Saved_Session :: struct {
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
	for &g in s.grips {
		g.edge_mm = clamp(g.edge_mm, 0, EDGE_MM_MAX)
		if g.max_kg > 0 {
			// It was typed in for whichever way of hanging was selected.
			if max_kg(g, c.hands) == 0 {
				set_max_kg(&g, c.hands, g.max_kg)
			}
			g.max_kg = 0
		}
		g.max_one_kg = clamp(g.max_one_kg, 0, MAX_KG_MAX)
		g.max_both_kg = clamp(g.max_both_kg, 0, MAX_KG_MAX)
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
save_session :: proc(store: ^Store, s: ^Session, started, now: f64) {
	clear(&store.saved.done)
	for done, i in s.done {
		if done {
			append(&store.saved.done, i)
		}
	}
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
	steps := build_plan(store.settings, store.grips[:])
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

// What to log for a saved session that can no longer be resumed. The caller
// fills in the local day and minute. ok is false when no hold was completed.
unfinished_log :: proc(store: ^Store) -> (log: Log, ok: bool) {
	saved := store.saved
	if saved.saved_at <= 0 {
		return {}, false
	}
	steps := build_plan(store.settings, store.grips[:], context.temp_allocator)
	for i in saved.done {
		if i >= 0 && i < len(steps) && steps[i].kind == .Hold {
			log.holds += 1
		}
	}
	log.started = saved.started
	log.ended = saved_last_hold(saved)
	log.planned = hold_count(steps[:])
	return log, log.holds > 0
}

@(private)
saved_last_hold :: proc(saved: Saved_Session) -> f64 {
	// Data saved by the first version does not have the exact time.
	return saved.last_hold if saved.last_hold > 0 else saved.saved_at
}
