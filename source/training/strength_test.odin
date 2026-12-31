#+build !js
package training

import "core:testing"

// A climber of 70 kg with a 20 mm half crimp who can hold 80 kg on it.
@(private = "file")
climber :: proc(equipment := Equipment.Hangboard, hands := Hands.Both) -> Store {
	s := default_store()
	s.settings.equipment = equipment
	s.settings.hands = hands
	s.settings.bodyweight_kg = 70
	s.grips[0].edge_mm = 20
	set_max_kg(&s.grips[0], strong_hands(s.settings), 80 if strong_hands(s.settings) == .Both else 40)
	return s
}

// Goes through a test with someone who can hold exactly `limit`.
@(private = "file")
climb_test :: proc(t: ^testing.T, store: ^Store, limit: f64) -> (tries: int) {
	testing.expect(t, test_begin(store, 1000))
	for {
		lo, hi := test_range(store.test)
		testing.expect(t, store.test.kg >= lo && store.test.kg <= hi)
		if store.test.best > 0 {
			testing.expect(t, store.test.kg <= store.test.best + TEST_JUMP_KG)
		}
		tries += 1
		test_tried(&store.test, 1000 + f64(tries) * 150)
		if test_answer(&store.test, store.test.kg <= limit, strong_hands(store.settings)) {
			return
		}
	}
}

@(test)
heavy_session_is_six_tens_with_two_minutes_rest :: proc(t: ^testing.T) {
	for equipment in Equipment {
		for hands in Hands {
			store := climber(equipment, hands); defer destroy_store(&store)
			s, grips := run_setup(store, .Heavy); defer delete(grips)
			plan := build_plan(s, grips[:]); defer delete(plan)
			each := 1 if s.hands == .Both else 2
			testing.expect_value(t, round_count(s), 6)
			testing.expect_value(t, hold_count(plan[:]), 6 * each)

			clock, last_end: f64 = 0, -1
			for step in plan {
				testing.expect_value(t, step.grip, 0)
				if step.kind == .Hold {
					testing.expect_value(t, step.duration, 10)
					if step.hand != .Right {
						if last_end >= 0 {
							testing.expect_value(t, clock - last_end, 120)
						}
						last_end = clock + step.duration
					}
				}
				clock += step.duration
			}
		}
	}
}

@(test)
hangboard_is_always_tested_with_both_hands :: proc(t: ^testing.T) {
	store := climber(.Hangboard, .One_At_A_Time); defer destroy_store(&store)
	s, grips := run_setup(store, .Heavy); defer delete(grips)
	testing.expect_value(t, s.hands, Hands.Both)
	// The no-hangs keep their own setting.
	light, light_grips := run_setup(store, .No_Hang); defer delete(light_grips)
	testing.expect_value(t, light, store.settings)
	testing.expect_value(t, len(light_grips), len(store.grips))
	for g, i in light_grips {
		testing.expect_value(t, g, store.grips[i])
	}
}

@(test)
heavy_load_rounds_what_you_attach_down :: proc(t: ^testing.T) {
	s := default_settings()
	s.bodyweight_kg = 71.3
	kg, ok := heavy_kg({max_both_kg = 90}, s, 85)
	testing.expect(t, ok)
	testing.expect(t, abs(kg - 71.3 - 5) < 1e-9) // 76.5 is 5.2 more than 71.3
	kg, _ = heavy_kg({max_both_kg = 74}, s, 85)
	testing.expect(t, abs(kg - 71.3 + 8.5) < 1e-9) // 62.9 is 8.4 less

	s.equipment = .Weights
	kg, ok = heavy_kg({max_one_kg = 43}, s, 90)
	testing.expect(t, ok)
	testing.expect_value(t, kg, 38.5)
	kg, _ = heavy_kg({max_one_kg = 40}, s, 85)
	testing.expect_value(t, kg, 34) // exact shares are not rounded away

	_, ok = heavy_kg({max_both_kg = 43}, s, 90)
	testing.expect(t, !ok)
	s.equipment, s.bodyweight_kg = .Hangboard, 0
	_, ok = heavy_kg({max_both_kg = 90}, s, 85)
	testing.expect(t, !ok)
}

@(test)
only_safe_grips_are_loaded_heavily :: proc(t: ^testing.T) {
	grips := []Grip{{style = .Full_Crimp, enabled = true, strong = true}, {style = .Half_Crimp}, {style = .Middle_Two, enabled = true}, {style = .Open_Hand, enabled = true}}
	at, ok := strong_grip(grips)
	testing.expect(t, ok)
	testing.expect_value(t, at, 3)
	pick_strong_grip(grips, 1)
	at, _ = strong_grip(grips)
	testing.expect_value(t, at, 1)
	testing.expect(t, !grips[0].strong)
	_, ok = strong_grip(grips[:1])
	testing.expect(t, !ok)
}

@(test)
moving_a_grip_keeps_the_heavy_one :: proc(t: ^testing.T) {
	A :: Grip{style = .Half_Crimp, enabled = true}
	B :: Grip{style = .Pinch, enabled = true}
	C :: Grip{style = .Open_Hand, enabled = true}

	down := []Grip{A, B, C}
	move_grip(down, 0, 1)
	testing.expect_value(t, down[0], B)
	testing.expect_value(t, down[1], A) // still the first that will do, so not picked
	testing.expect_value(t, down[2], C)

	up := []Grip{A, B, C}
	move_grip(up, 2, 0)
	testing.expect_value(t, up[0], C)
	testing.expect_value(t, up[1].style, A.style)
	testing.expect_value(t, up[2], B)
	at, _ := strong_grip(up)
	testing.expect_value(t, at, 1)

	pick_strong_grip(up, 0)
	move_grip(up, 0, 2)
	at, _ = strong_grip(up)
	testing.expect_value(t, at, 2)

	none := []Grip{B, {style = .Sloper}}
	move_grip(none, 0, 1)
	testing.expect_value(t, none[1], B)
	testing.expect(t, !none[0].strong && !none[1].strong)
}

@(test)
bodyweight_on_20_mm_opens_heavy_hangs :: proc(t: ^testing.T) {
	testing.expect_value(t, heavy_readiness({{style = .Half_Crimp, edge_mm = 20, max_both_kg = 70}}, 70), 1)
	testing.expect_value(t, heavy_readiness({{style = .Half_Crimp, edge_mm = 17, max_one_kg = 35}}, 70), 1)
	testing.expect_value(t, heavy_readiness({{style = .Half_Crimp, edge_mm = 20, max_both_kg = 63}}, 70), 0.9)
	// Deep, unmeasured or other holds do not show it, nor does a max alone.
	testing.expect_value(t, heavy_readiness({{style = .Half_Crimp, edge_mm = 25, max_both_kg = 90}}, 70), 0)
	testing.expect_value(t, heavy_readiness({{style = .Half_Crimp, max_both_kg = 90}}, 70), 0)
	testing.expect_value(t, heavy_readiness({{style = .Pinch, edge_mm = 20, max_both_kg = 90}}, 70), 0)
	testing.expect_value(t, heavy_readiness({{style = .Half_Crimp, edge_mm = 20, max_both_kg = 90}}, 0), 0)
}

@(test)
hard_sessions_stay_two_days_apart :: proc(t: ^testing.T) {
	HOUR :: 3600.0
	logs := []Log{{kind = .Heavy, ended = 100 * HOUR}, {kind = .No_Hang, ended = 110 * HOUR}}
	testing.expect_value(t, strong_recovery_left(logs, 111 * HOUR), 37 * HOUR)
	testing.expect_value(t, recovery_left(logs, 111 * HOUR), 5 * HOUR)
	testing.expect_value(t, strong_recovery_left(logs, 148 * HOUR), 0)
	testing.expect_value(t, strong_recovery_left(logs[1:], 111 * HOUR), 5 * HOUR)
	testing.expect_value(t, strong_recovery_left(logs, 1), STRONG_RECOVERY_S)
	testing.expect_value(t, strong_recovery_left(nil, 1_800_000_000), 0)
}

@(test)
test_gets_close_to_the_max_in_eight_tries :: proc(t: ^testing.T) {
	for equipment in Equipment {
		for limit := 20.0; limit <= 140; limit += 0.5 {
			store := climber(equipment); defer destroy_store(&store)
			set_max_kg(&store.grips[0], .Both, limit + 3)
			test_prepare(&store)
			tries := climb_test(t, &store, limit)
			testing.expect(t, tries <= TEST_TRIES)
			testing.expect(t, store.test.best <= limit)
			testing.expect(t, limit - store.test.best < 1.5, "the test stopped too far from the limit")
		}
	}
}

@(test)
first_test_works_down_from_a_weight_that_is_too_heavy :: proc(t: ^testing.T) {
	store := climber(); defer destroy_store(&store)
	set_max_kg(&store.grips[0], .Both, 0)
	test_prepare(&store)
	testing.expect_value(t, store.test.kg, 70) // just your bodyweight
	climb_test(t, &store, 61)
	testing.expect_value(t, store.test.best, 61)

	log, ok := test_log(store); defer delete_log(log)
	testing.expect(t, ok)
	testing.expect_value(t, log.kind, Kind.Test)
	testing.expect_value(t, log.loads[0], Load{style = .Half_Crimp, edge_mm = 20, kg = 61, holds = store.test.held})
	testing.expect(t, apply_test(store.grips[:], &log))
	testing.expect_value(t, store.grips[0].max_both_kg, 61)
	testing.expect_value(t, store.grips[1].max_both_kg, 0)
}

@(test)
test_needs_a_bodyweight_and_a_grip :: proc(t: ^testing.T) {
	store := climber(); defer destroy_store(&store)
	store.settings.bodyweight_kg = 0
	test_prepare(&store)
	testing.expect(t, !test_begin(&store, 1000))
	store.settings.bodyweight_kg = 70
	store.grips[0].style = .Sloper
	test_prepare(&store)
	testing.expect(t, !test_begin(&store, 1000))
	_, ok := test_log(store)
	testing.expect(t, !ok)
}

@(test)
stopping_early_does_not_lower_the_max :: proc(t: ^testing.T) {
	store := climber(); defer destroy_store(&store)
	test_prepare(&store)
	test_begin(&store, 1000)
	testing.expect_value(t, store.test.kg, 60)
	test_tried(&store.test, 1100)
	testing.expect(t, !test_answer(&store.test, true, .Both))
	testing.expect(t, !test_answer(&store.test, true, .Both), "a second tap must not count")
	testing.expect_value(t, store.test.tries, 1)
	log, ok := test_log(store); defer delete_log(log)
	testing.expect(t, ok)
	testing.expect(t, !apply_test(store.grips[:], &log))
	testing.expect_value(t, store.grips[0].max_both_kg, 80)

	// Held more than ever before and then stopped: at least that much.
	store.grips[0].max_both_kg = 50
	testing.expect(t, apply_test(store.grips[:], &log))
	testing.expect_value(t, store.grips[0].max_both_kg, 60)
}

@(test)
rest_between_tries_and_coming_back :: proc(t: ^testing.T) {
	test := Strength_Test{started = 1000}
	testing.expect_value(t, test_rest_left(test, 1001), 0)
	test_tried(&test, 1100)
	testing.expect_value(t, test_rest_left(test, 1130), 90)
	testing.expect_value(t, test_rest_left(test, 1400), 0)
	testing.expect_value(t, test_rest_left(test, 900), TEST_REST_S)
	testing.expect(t, test_is_recent(test, 1100 + RESUME_WITHIN_S))
	testing.expect(t, !test_is_recent(test, 1101 + RESUME_WITHIN_S))
	testing.expect(t, !test_is_recent({}, 10))
}

@(test)
history_only_compares_like_with_like :: proc(t: ^testing.T) {
	entry :: proc(started, kg: f64, held, tries: int, edge := 20, hands := Hands.Both, equipment := Equipment.Hangboard, kind := Kind.Test) -> Log {
		log := Log{kind = kind, started = started, ended = started + 1, holds = held, planned = tries, hands = hands, equipment = equipment}
		append(&log.loads, Load{style = .Half_Crimp, edge_mm = edge, kg = kg, holds = held})
		return log
	}
	logs := []Log {
		entry(1, 80, 4, 5),
		entry(2, 70, 2, 2), // stopped early, below the max
		entry(3, 60, 4, 5, edge = 15),
		entry(4, 40, 4, 5, hands = .One_At_A_Time),
		entry(5, 75, 4, 5, equipment = .Weights),
		entry(6, 68, 6, 6, kind = .Heavy),
		entry(7, 84, 3, 3), // stopped early, but more than ever
		entry(8, 78, 4, 6), // a real test can also be worse
		{kind = .Test, started = 9},
	}
	defer for l in logs {
		delete_log(l)
	}
	points := max_history(logs, {style = .Half_Crimp, edge_mm = 20}, .Hangboard, .Both); defer delete(points)
	testing.expect_value(t, len(points), 3)
	testing.expect_value(t, points[0].kg, 80)
	testing.expect_value(t, points[1].kg, 84)
	testing.expect_value(t, points[2].kg, 78)
}

@(test)
sessions_remember_what_was_held :: proc(t: ^testing.T) {
	store := climber(.Weights, .One_At_A_Time); defer destroy_store(&store)
	set_weight_kg(&store.grips[0], .One_At_A_Time, 14)
	s: Session
	defer session_destroy(&s)
	events: [dynamic]Event
	defer delete(events)

	settings, grips := run_setup(store, .No_Hang); defer delete(grips)
	session_start(&s, build_plan(settings, grips[:]), 0)
	for now := 0.5; now <= 81; now += 0.5 { // half crimp left and right, full crimp left
		session_tick(&s, now, &events)
	}
	log, ok := session_log(s.steps[:], s.done[:], .No_Hang, settings, grips[:], 0, s.last_hold); defer delete_log(log)
	testing.expect(t, ok)
	testing.expect_value(t, len(log.loads), 2)
	testing.expect_value(t, log.loads[0], Load{style = .Half_Crimp, edge_mm = 20, kg = 14, holds = 2})
	testing.expect_value(t, log.loads[1], Load{style = .Full_Crimp, edge_mm = 17, holds = 1})

	// A heavy session that was cut off comes back as one.
	heavy, heavy_grips := run_setup(store, .Heavy); defer delete(heavy_grips)
	session_start(&s, build_plan(heavy, heavy_grips[:]), 0)
	for now := 0.5; now <= 100; now += 0.5 {
		session_tick(&s, now, &events)
	}
	save_session(&store, &s, .Heavy, 5, 100)
	cut, cut_ok := unfinished_log(&store); defer delete_log(cut)
	testing.expect(t, cut_ok)
	testing.expect_value(t, cut.kind, Kind.Heavy)
	testing.expect_value(t, cut.holds, 2)
	testing.expect_value(t, cut.planned, 12)
	testing.expect_value(t, cut.loads[0].kg, 34)
	testing.expect_value(t, cut.bodyweight_kg, 70)

	back: Session
	defer session_destroy(&back)
	testing.expect(t, restore_session(&store, &back, 200))
	testing.expect_value(t, len(back.steps), 24)
}

@(test)
long_rests_warn_before_the_next_hold :: proc(t: ^testing.T) {
	store := climber(); defer destroy_store(&store)
	warnings :: proc(store: Store, kind: Kind) -> (n: int) {
		s: Session
		defer session_destroy(&s)
		events: [dynamic]Event
		defer delete(events)
		settings, grips := run_setup(store, kind); defer delete(grips)
		session_start(&s, build_plan(settings, grips[:]), 0)
		for now := 0.25; !s.finished; now += 0.25 {
			session_tick(&s, now, &events)
		}
		for e in events {
			n += 1 if e.kind == .Warning else 0
		}
		return
	}
	testing.expect_value(t, warnings(store, .Heavy), 5)
	testing.expect_value(t, warnings(store, .No_Hang), 0)
}

@(test)
test_in_progress_is_saved :: proc(t: ^testing.T) {
	a := climber(); defer destroy_store(&a)
	a.settings.heavy_percent = 90
	pick_strong_grip(a.grips[:], 0)
	test_prepare(&a)
	test_begin(&a, 1000)
	test_tried(&a.test, 1100)
	data, ok := encode_store(a); defer delete(data)
	testing.expect(t, ok)
	b, read := decode_store(data); defer destroy_store(&b)
	testing.expect(t, read)
	testing.expect_value(t, b.test, a.test)
	testing.expect_value(t, b.settings, a.settings)
	testing.expect(t, b.grips[0].strong)

	odd, odd_ok := decode_store(transmute([]byte)string(`{"version":1,"settings":{"heavy_percent":300,"bodyweight_kg":-4}}`)); defer destroy_store(&odd)
	testing.expect(t, odd_ok)
	testing.expect_value(t, odd.settings.heavy_percent, 85)
	testing.expect_value(t, odd.settings.bodyweight_kg, 0)
}

@(test)
deleting_a_test_takes_its_max_back :: proc(t: ^testing.T) {
	store := climber(); defer destroy_store(&store)
	measure :: proc(store: ^Store, started, kg: f64) {
		log := Log{kind = .Test, started = started, ended = started + 1, holds = 3, planned = 4, hands = .Both}
		append(&log.loads, Load{style = .Half_Crimp, edge_mm = 20, kg = kg, holds = 3})
		apply_test(store.grips[:], &log)
		add_log(&store.logs, log)
	}
	measure(&store, 10, 82.5)
	measure(&store, 20, 140) // a slip of the finger

	// The older one is not what the max came from.
	older := store.logs[0]
	ordered_remove(&store.logs, 0)
	take_back_test(store.grips[:], store.logs[:], older)
	testing.expect_value(t, store.grips[0].max_both_kg, 140)
	add_log(&store.logs, older)

	wrong := store.logs[1]
	ordered_remove(&store.logs, 1)
	take_back_test(store.grips[:], store.logs[:], wrong)
	testing.expect_value(t, store.grips[0].max_both_kg, 82.5)

	// A max that was typed in since then stays.
	store.grips[0].max_both_kg = 90
	take_back_test(store.grips[:], store.logs[:], wrong)
	testing.expect_value(t, store.grips[0].max_both_kg, 90)
	add_log(&store.logs, wrong)
}
