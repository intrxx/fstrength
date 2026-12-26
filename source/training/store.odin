package training

import "core:encoding/json"

// A session that was interrupted, kept so that it survives iOS closing the app.
Saved_Session :: struct {
	saved_at: f64, // 0 when there is none
	started:  f64,
	index:    int,
	elapsed:  f64,
	done:     [dynamic]int,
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
		g.max_kg = clamp(g.max_kg, 0, MAX_KG_MAX)
	}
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
	age := now - saved.saved_at
	if saved.saved_at <= 0 || age < 0 || age > RESUME_WITHIN_S {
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
	s.paused = true
	for i in saved.done {
		if i >= 0 && i < len(s.done) {
			s.done[i] = true
		}
	}
	return true
}
