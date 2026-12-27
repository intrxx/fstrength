package training

// A running session. Time comes in from outside as wall-clock seconds, so the
// timer stays right even when frames are late.
Session :: struct {
	steps:     [dynamic]Step,
	done:      [dynamic]bool,
	index:     int,
	elapsed:   f64,
	last_now:  f64,
	last_hold: f64, // when the latest completed hold ended
	paused:    bool,
	finished:  bool,
}

// iOS freezes a page when the phone locks or another app comes up. Nobody can
// follow cues they cannot hear, so a gap this long pauses instead of skipping.
FREEZE_S :: 2.0

COUNTDOWN_FROM :: 3

// After a rest longer than this you need a warning in time to get back into
// place and pick up the weight.
LONG_REST_S :: 50
WARN_AT     :: 10

Event_Kind :: enum {
	Step_Started,
	Countdown,
	Warning,
	Finished,
	Froze,
}

Event :: struct {
	kind:  Event_Kind,
	// Seconds left, for Countdown and Warning.
	value: int,
}

session_start :: proc(s: ^Session, steps: [dynamic]Step, now: f64) {
	session_destroy(s)
	s^ = {
		steps    = steps,
		done     = make([dynamic]bool, len(steps), steps.allocator),
		last_now = now,
	}
	s.finished = len(steps) == 0
}

session_destroy :: proc(s: ^Session) {
	delete(s.steps)
	delete(s.done)
	s^ = {}
}

current :: proc(s: ^Session) -> Step {
	return s.steps[min(s.index, len(s.steps) - 1)]
}

remaining :: proc(s: ^Session) -> f64 {
	return max(0, current(s).duration - s.elapsed)
}

// The number shown on screen: 10 through 1, never 0.
display_seconds :: proc(s: ^Session) -> int {
	r := remaining(s)
	n := int(r)
	return max(1, n + 1 if r > f64(n) else n)
}

session_tick :: proc(s: ^Session, now: f64, events: ^[dynamic]Event) {
	dt := now - s.last_now
	s.last_now = now
	if s.paused || s.finished || dt <= 0 {
		return
	}
	if dt > FREEZE_S {
		s.paused = true
		append(events, Event{kind = .Froze})
		return
	}

	before := display_seconds(s)
	s.elapsed += dt
	for !s.finished && s.elapsed >= current(s).duration {
		carry := s.elapsed - current(s).duration
		s.done[s.index] = true
		if current(s).kind == .Hold {
			s.last_hold = now - carry
		}
		enter_step(s, s.index + 1, carry, events)
		before = 0
	}
	if s.finished {
		return
	}
	after := display_seconds(s)
	if after < before && after <= COUNTDOWN_FROM {
		append(events, Event{kind = .Countdown, value = after})
	}
	if after <= WARN_AT && before > WARN_AT && current(s).kind == .Rest && current(s).duration > LONG_REST_S {
		append(events, Event{kind = .Warning, value = after})
	}
}

@(private)
enter_step :: proc(s: ^Session, index: int, elapsed: f64, events: ^[dynamic]Event) {
	if index >= len(s.steps) {
		s.finished = true
		append(events, Event{kind = .Finished})
		return
	}
	s.index = index
	s.elapsed = elapsed
	append(events, Event{kind = .Step_Started})
}

// Skipping does not count the current hold as done.
session_skip :: proc(s: ^Session, events: ^[dynamic]Event) {
	if !s.finished {
		enter_step(s, s.index + 1, 0, events)
	}
}

// Restarts the current step, or goes one back when it has only just begun.
// A hold that is done over counts only if it is completed again.
session_back :: proc(s: ^Session, events: ^[dynamic]Event) {
	if s.finished {
		return
	}
	target := s.index
	if s.elapsed < 2 && target > 0 {
		target -= 1
	}
	s.done[target] = false
	enter_step(s, target, 0, events)
}

session_set_paused :: proc(s: ^Session, paused: bool, now: f64) {
	s.paused = paused
	s.last_now = now
}

holds_done :: proc(s: ^Session) -> (n: int) {
	for step, i in s.steps {
		if step.kind == .Hold && s.done[i] {
			n += 1
		}
	}
	return
}
