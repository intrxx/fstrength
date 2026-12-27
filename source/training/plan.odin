package training

// One hand at a time interleaves the hands: while one works, the other rests.
Hands :: enum {
	One_At_A_Time,
	Both,
}

// No-hangs are the light sessions, done often. Heavy hangs and max tests are
// hard, and need days between them.
Kind :: enum {
	No_Hang,
	Heavy,
	Test,
}

// On a fixed hangboard your feet take weight off, so the load is a share of your
// max. A portable board has a known weight attached to it.
Equipment :: enum {
	Hangboard,
	Weights,
}

Settings :: struct {
	equipment:       Equipment,
	hands:           Hands,
	hold_s:          int,
	// Rest *per hand* between two holds: 50, or 20 for the denser variant.
	rest_s:          int,
	minutes:         int,
	load_percent:    int, // only for Hangboard
	heavy_percent:   int, // share of your max in a heavy session
	bodyweight_kg:   f64, // 0 means "not set yet"
	sound:           bool,
	voice:           bool,
	// Play cues even when the phone's silent switch is on.
	override_silent: bool,
}

PREP_S :: 10

HOLD_S_MIN  :: 5
HOLD_S_MAX  :: 15
MINUTES_MIN :: 2
MINUTES_MAX :: 10
LOAD_MIN    :: 20
LOAD_MAX    :: 50

default_settings :: proc "contextless" () -> Settings {
	return Settings {
		hands           = .One_At_A_Time,
		hold_s          = 10,
		rest_s          = 50,
		minutes         = 10,
		load_percent    = 40,
		heavy_percent   = 85,
		sound           = true,
		voice           = true,
		override_silent = true,
	}
}

Step_Kind :: enum {
	Prep,
	Hold,
	Rest,
}

Hand :: enum {
	Both,
	Left,
	Right,
}

Step :: struct {
	kind:     Step_Kind,
	duration: f64,
	// For Prep and Rest these describe the hold that comes next.
	hand:     Hand,
	grip:     int,
	round:    int,
}

round_count :: proc(s: Settings) -> int {
	return max(1, s.minutes * 60 / (s.hold_s + s.rest_s))
}

// Pause between two holds, whichever hand they use.
gap_seconds :: proc(s: Settings) -> f64 {
	if s.hands == .Both {
		return f64(s.rest_s)
	}
	return f64(s.rest_s - s.hold_s) / 2
}

// Lays the whole session out up front. Empty when no grip is enabled.
build_plan :: proc(s: Settings, grips: []Grip, allocator := context.allocator) -> [dynamic]Step {
	steps := make([dynamic]Step, allocator)

	enabled := make([dynamic]int, context.temp_allocator)
	for g, i in grips {
		if g.enabled {
			append(&enabled, i)
		}
	}
	if len(enabled) == 0 {
		return steps
	}

	both := [?]Hand{.Both}
	each := [?]Hand{.Left, .Right}
	hands := both[:] if s.hands == .Both else each[:]

	for round in 0 ..< round_count(s) {
		grip := enabled[round % len(enabled)]
		for hand in hands {
			lead := Step{kind = .Rest, duration = gap_seconds(s), hand = hand, grip = grip, round = round}
			if len(steps) == 0 {
				lead.kind = .Prep
				lead.duration = PREP_S
			}
			append(&steps, lead)
			append(&steps, Step{kind = .Hold, duration = f64(s.hold_s), hand = hand, grip = grip, round = round})
		}
	}
	return steps
}

plan_seconds :: proc(steps: []Step) -> (total: f64) {
	for s in steps {
		total += s.duration
	}
	return
}

hold_count :: proc(steps: []Step) -> (n: int) {
	for s in steps {
		n += 1 if s.kind == .Hold else 0
	}
	return
}
