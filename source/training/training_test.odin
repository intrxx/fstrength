#+build !js
package training

import "core:fmt"
import "core:strings"
import "core:testing"

@(private = "file")
run_to_end :: proc(s: ^Session, step: f64, events: ^[dynamic]Event) -> (seconds: f64) {
	now := s.last_now
	begin := now
	for !s.finished {
		now += step
		session_tick(s, now, events)
	}
	return now - begin
}

@(private = "file")
same_log :: proc(t: ^testing.T, a, b: Log, loc := #caller_location) {
	testing.expect_value(t, len(a.loads), len(b.loads), loc)
	for load, i in a.loads {
		testing.expect_value(t, load, b.loads[i], loc)
	}
	a, b := a, b
	a.loads, b.loads = nil, nil
	// Structs that hold a list cannot be compared directly.
	testing.expect_value(t, fmt.tprint(a), fmt.tprint(b), loc)
}

@(test)
one_hand_plan_gives_each_hand_10_on_50_off :: proc(t: ^testing.T) {
	grips := default_grips(); defer delete(grips)
	plan := build_plan(default_settings(), grips[:]); defer delete(plan)

	testing.expect_value(t, hold_count(plan[:]), 20)
	testing.expect_value(t, plan[0].kind, Step_Kind.Prep)
	testing.expect_value(t, plan[len(plan) - 1].kind, Step_Kind.Hold)
	// 10 s of prep plus ten full minutes, less the rest after the last hold.
	testing.expect_value(t, plan_seconds(plan[:]), f64(10 + 600 - 20))

	clock, last_end: f64 = 0, -1
	for step in plan {
		if step.kind == .Hold && step.hand == .Left {
			if last_end >= 0 {
				testing.expect_value(t, clock - last_end, 50)
			}
			last_end = clock + step.duration
		}
		clock += step.duration
	}
}

@(test)
both_hands_plan_and_dense_variant :: proc(t: ^testing.T) {
	grips := default_grips(); defer delete(grips)
	s := default_settings()
	s.hands = .Both
	plan := build_plan(s, grips[:]); defer delete(plan)
	testing.expect_value(t, hold_count(plan[:]), 10)
	testing.expect_value(t, plan[2].duration, 50)

	s.rest_s = 20
	dense := build_plan(s, grips[:]); defer delete(dense)
	testing.expect_value(t, hold_count(dense[:]), 20)

	// Every allowed setting must leave a real pause between holds.
	for hands in Hands {
		for rest in ([]int{20, 50}) {
			for hold in HOLD_S_MIN ..= HOLD_S_MAX {
				testing.expect(t, gap_seconds({hands = hands, rest_s = rest, hold_s = hold}) >= 2.5)
			}
		}
	}
}

@(test)
grips_rotate_and_disabled_ones_are_skipped :: proc(t: ^testing.T) {
	grips := default_grips(); defer delete(grips)
	grips[1].enabled = false
	plan := build_plan(default_settings(), grips[:]); defer delete(plan)
	for step in plan {
		testing.expect_value(t, step.grip, 0 if step.round % 2 == 0 else 2)
	}
	grips[0].enabled = false
	grips[2].enabled = false
	none := build_plan(default_settings(), grips[:]); defer delete(none)
	testing.expect_value(t, len(none), 0)
}

@(test)
session_runs_on_time_with_uneven_frames :: proc(t: ^testing.T) {
	grips := default_grips(); defer delete(grips)
	for frame in ([]f64{1.0 / 60, 0.1, 0.37, 1.9}) {
		s: Session
		defer session_destroy(&s)
		events: [dynamic]Event
		defer delete(events)
		session_start(&s, build_plan(default_settings(), grips[:]), 1_800_000_000)
		took := run_to_end(&s, frame, &events)
		testing.expect(t, took >= 590 && took < 590 + frame + 0.01)
		testing.expect_value(t, holds_done(&s), 20)

		starts, finishes, countdowns := 0, 0, 0
		for e in events {
			#partial switch e.kind {
			case .Step_Started: starts += 1
			case .Finished: finishes += 1
			case .Countdown: countdowns += 1
			}
		}
		testing.expect_value(t, starts, len(s.steps) - 1)
		testing.expect_value(t, finishes, 1)
		if frame < 0.5 {
			testing.expect_value(t, countdowns, 3 * len(s.steps))
		}
	}
}

@(test)
freeze_pauses_instead_of_skipping :: proc(t: ^testing.T) {
	grips := default_grips(); defer delete(grips)
	s: Session
	defer session_destroy(&s)
	events: [dynamic]Event
	defer delete(events)
	session_start(&s, build_plan(default_settings(), grips[:]), 100)
	session_tick(&s, 101, &events)
	session_tick(&s, 400, &events)
	testing.expect(t, s.paused)
	testing.expect_value(t, s.index, 0)
	testing.expect_value(t, s.elapsed, 1)
	testing.expect_value(t, events[len(events) - 1].kind, Event_Kind.Froze)

	// Time spent paused, or a clock set back, does not count.
	session_set_paused(&s, false, 900)
	session_tick(&s, 901, &events)
	testing.expect_value(t, s.elapsed, 2)
	session_tick(&s, 500, &events)
	session_tick(&s, 501, &events)
	testing.expect_value(t, s.elapsed, 3)
}

@(test)
skipped_holds_are_not_counted_and_back_repeats :: proc(t: ^testing.T) {
	grips := default_grips(); defer delete(grips)
	s: Session
	defer session_destroy(&s)
	events: [dynamic]Event
	defer delete(events)
	session_start(&s, build_plan(default_settings(), grips[:]), 0)
	session_skip(&s, &events) // prep
	session_skip(&s, &events) // first hold
	testing.expect_value(t, s.index, 2)
	testing.expect_value(t, holds_done(&s), 0)
	session_back(&s, &events)
	testing.expect_value(t, s.index, 1)
	run_to_end(&s, 0.5, &events)
	testing.expect_value(t, holds_done(&s), 20)
	session_skip(&s, &events)
	testing.expect(t, s.finished)
}

@(test)
display_counts_ten_to_one :: proc(t: ^testing.T) {
	s: Session
	defer session_destroy(&s)
	steps := make([dynamic]Step)
	append(&steps, Step{kind = .Hold, duration = 10})
	session_start(&s, steps, 0)
	testing.expect_value(t, display_seconds(&s), 10)
	s.elapsed = 0.01
	testing.expect_value(t, display_seconds(&s), 10)
	s.elapsed = 9.99
	testing.expect_value(t, display_seconds(&s), 1)
}

@(test)
store_round_trips_and_rejects_rubbish :: proc(t: ^testing.T) {
	a := default_store(); defer destroy_store(&a)
	a.settings.hands = .Both
	a.settings.voice = false
	a.grips[2].max_one_kg = 43
	a.grips[2].max_both_kg = 81
	append(&a.logs, Log{kind = .Heavy, started = 1798300000.25, ended = 1798300590.5, day = 20813, minute = 1075, holds = 19, planned = 20, feel = .Too_Hard, equipment = .Weights, hands = .Both, bodyweight_kg = 71.5})
	append(&a.logs[0].loads, Load{style = .Open_Hand, edge_mm = 20, kg = 42.5, holds = 12}, Load{style = .Pinch, edge_mm = 60, holds = 7})
	data, ok := encode_store(a); defer delete(data)
	testing.expect(t, ok)

	b, read := decode_store(data); defer destroy_store(&b)
	testing.expect(t, read)
	testing.expect_value(t, b.settings, a.settings)
	testing.expect_value(t, len(b.grips), 3)
	testing.expect_value(t, b.grips[2], a.grips[2])
	testing.expect_value(t, len(b.logs), 1)
	same_log(t, b.logs[0], a.logs[0])

	for bad in ([]string{"", "nonsense", "{", "[]", `{"version":99}`, `{"version":1,"grips":`}) {
		_, fine := decode_store(transmute([]byte)bad)
		testing.expect(t, !fine, bad)
	}

	odd, odd_ok := decode_store(transmute([]byte)string(`{"version":1,"settings":{"hold_s":0,"rest_s":7},"grips":[{"style":"Pinch","edge_mm":-4,"max_kg":9999,"enabled":true}]}`))
	defer destroy_store(&odd)
	testing.expect(t, odd_ok)
	testing.expect_value(t, odd.settings.hold_s, HOLD_S_MIN)
	testing.expect_value(t, odd.settings.rest_s, 50)
	testing.expect_value(t, odd.settings.minutes, 10)
	testing.expect_value(t, odd.grips[0], Grip{style = .Pinch, edge_mm = 0, max_one_kg = MAX_KG_MAX, enabled = true})
}

@(test)
interrupted_session_comes_back_paused :: proc(t: ^testing.T) {
	store := default_store(); defer destroy_store(&store)
	s: Session
	defer session_destroy(&s)
	events: [dynamic]Event
	defer delete(events)
	session_start(&s, build_plan(store.settings, store.grips[:]), 1000)
	now := 1000.0
	for _ in 0 ..< 140 {
		now += 0.5
		session_tick(&s, now, &events)
	}
	index, elapsed, done := s.index, s.elapsed, holds_done(&s)
	testing.expect(t, done > 0)
	save_session(&store, &s, .No_Hang, 1000, now)

	back: Session
	defer session_destroy(&back)
	testing.expect(t, restore_session(&store, &back, now + 300))
	testing.expect(t, back.paused)
	testing.expect_value(t, back.index, index)
	testing.expect_value(t, back.elapsed, elapsed)
	testing.expect_value(t, holds_done(&back), done)

	testing.expect(t, !restore_session(&store, &back, now + RESUME_WITHIN_S + 1))
	forget_session(&store)
	testing.expect(t, !restore_session(&store, &back, now + 1))
}

@(test)
recovery_and_days :: proc(t: ^testing.T) {
	logs := []Log{{ended = 1000, day = 5}, {ended = 90000, day = 6}, {ended = 95000, day = 6}}
	testing.expect_value(t, recovery_left(logs, 95000), RECOVERY_S)
	testing.expect_value(t, recovery_left(logs, 95000 + 3600), RECOVERY_S - 3600)
	testing.expect_value(t, recovery_left(logs, 95000 + RECOVERY_S), 0)
	testing.expect_value(t, recovery_left(logs, 10), RECOVERY_S)
	testing.expect_value(t, recovery_left(nil, 1_800_000_000), 0)
	testing.expect_value(t, sessions_on(logs, 6), 2)

	// 2026-12-26 23:30 UTC is already the 27th in Warsaw (UTC+1).
	unix := 1798327800.0
	testing.expect_value(t, date_from_day(local_time(unix, 0).day), Date{2026, 12, 26})
	testing.expect_value(t, date_from_day(local_time(unix, 60).day), Date{2026, 12, 27})
	testing.expect_value(t, local_time(unix, 60).second, 30 * 60)
	testing.expect_value(t, date_from_day(0), Date{1970, 1, 1})
	testing.expect_value(t, date_from_day(19782), Date{2024, 2, 29})
}

@(test)
load_target :: proc(t: ^testing.T) {
	kg, ok := target_kg({max_one_kg = 45}, .One_At_A_Time, 40)
	testing.expect(t, ok)
	testing.expect_value(t, kg, 18)
	// A max for one way of hanging says nothing about the other.
	_, unknown := target_kg({max_one_kg = 45}, .Both, 40)
	testing.expect(t, !unknown)
}

@(test)
first_version_data_still_loads :: proc(t: ^testing.T) {
	OLD :: `{"version":1,"settings":{"hands":"%s","hold_s":10,"rest_s":50,"minutes":10,"load_percent":40,"sound":true,"voice":true,"override_silent":true},"grips":[{"style":"Half_Crimp","edge_mm":17,"max_kg":90,"enabled":true}],"logs":[{"started":1000,"ended":1590,"day":0,"minute":26,"holds":20,"planned":20,"feel":"Light"}],"saved":{"saved_at":5000,"started":4900,"index":3,"elapsed":2,"done":[0,1,2]}}`
	for hands in ([]string{"Both", "One_At_A_Time"}) {
		text, _ := strings.replace(OLD, "%s", hands, 1, context.temp_allocator)
		s, ok := decode_store(transmute([]byte)text); defer destroy_store(&s)
		testing.expect(t, ok)
		testing.expect_value(t, len(s.logs), 1)
		both := hands == "Both"
		testing.expect_value(t, s.grips[0].max_both_kg, 90 if both else 0)
		testing.expect_value(t, s.grips[0].max_one_kg, 0 if both else 90)
		log, some := unfinished_log(&s); defer delete_log(log)
		testing.expect(t, some)
		testing.expect_value(t, log.ended, 5000)
		testing.expect_value(t, log.holds, 1)

		// A max that is cleared afterwards must stay cleared.
		set_max_kg(&s.grips[0], s.settings.hands, 0)
		data, _ := encode_store(s, context.temp_allocator)
		again, again_ok := decode_store(data); defer destroy_store(&again)
		testing.expect(t, again_ok)
		testing.expect_value(t, again.grips[0], Grip{style = .Half_Crimp, edge_mm = 17, enabled = true})
	}
}

@(test)
redone_hold_counts_only_when_completed_again :: proc(t: ^testing.T) {
	grips := default_grips(); defer delete(grips)
	s: Session
	defer session_destroy(&s)
	events: [dynamic]Event
	defer delete(events)
	session_start(&s, build_plan(default_settings(), grips[:]), 0)
	for now := 0.5; now <= 21; now += 0.5 {
		session_tick(&s, now, &events)
	}
	testing.expect_value(t, holds_done(&s), 1)
	testing.expect_value(t, s.last_hold, 20)
	session_back(&s, &events)
	testing.expect_value(t, holds_done(&s), 0)
	session_skip(&s, &events)
	testing.expect_value(t, holds_done(&s), 0)
}

@(test)
unfinished_session_is_logged_at_its_last_hold :: proc(t: ^testing.T) {
	store := default_store(); defer destroy_store(&store)
	_, none := unfinished_log(&store)
	testing.expect(t, !none)

	s: Session
	defer session_destroy(&s)
	events: [dynamic]Event
	defer delete(events)
	session_start(&s, build_plan(store.settings, store.grips[:]), 1000)
	save_session(&store, &s, .No_Hang, 1000, 1005)
	_, too_early := unfinished_log(&store)
	testing.expect(t, !too_early)

	// Two holds end 20 s and 50 s in; the save comes hours later.
	for now := 1000.5; now <= 1055; now += 0.5 {
		session_tick(&s, now, &events)
	}
	save_session(&store, &s, .No_Hang, 1000, 40000)
	log, ok := unfinished_log(&store); defer delete_log(log)
	testing.expect(t, ok)
	testing.expect_value(t, log.ended, 1050)
	testing.expect_value(t, log.holds, 2)
	testing.expect_value(t, log.planned, 20)
}

@(test)
logs_stay_in_order_without_duplicates :: proc(t: ^testing.T) {
	logs: [dynamic]Log
	defer delete(logs)
	testing.expect_value(t, add_log(&logs, {started = 100, ended = 200, holds = 5}), 0)
	testing.expect_value(t, add_log(&logs, {started = 500, ended = 600, holds = 5}), 1)
	testing.expect_value(t, add_log(&logs, {started = 300, ended = 400, holds = 5}), 1)
	testing.expect_value(t, len(logs), 3)
	// The same session again: more holds win, fewer do not.
	testing.expect_value(t, add_log(&logs, {started = 300, ended = 450, holds = 9}), 1)
	testing.expect_value(t, add_log(&logs, {started = 300, ended = 420, holds = 2}), 1)
	testing.expect_value(t, len(logs), 3)
	testing.expect_value(t, logs[1].holds, 9)
	index, ok := find_log(logs[:], 500)
	testing.expect(t, ok)
	testing.expect_value(t, index, 2)
}

@(test)
weights_are_kept_per_way_of_hanging :: proc(t: ^testing.T) {
	a := default_store(); defer destroy_store(&a)
	a.settings.equipment = .Weights
	set_weight_kg(&a.grips[0], .One_At_A_Time, 12.5)
	set_weight_kg(&a.grips[0], .Both, 30)
	set_weight_kg(&a.grips[1], .One_At_A_Time, 11.249)
	set_weight_kg(&a.grips[2], .One_At_A_Time, 1e30)
	sanitize(&a)
	data, ok := encode_store(a); defer delete(data)
	testing.expect(t, ok)
	b, read := decode_store(data); defer destroy_store(&b)
	testing.expect(t, read)
	testing.expect_value(t, b.settings.equipment, Equipment.Weights)
	testing.expect_value(t, weight_kg(b.grips[0], .One_At_A_Time), 12.5)
	testing.expect_value(t, weight_kg(b.grips[0], .Both), 30)
	testing.expect_value(t, weight_kg(b.grips[1], .One_At_A_Time), 11.25)
	testing.expect_value(t, weight_kg(b.grips[1], .Both), 0)
	testing.expect_value(t, weight_kg(b.grips[2], .One_At_A_Time), MAX_KG_MAX)

	// Data from before this setting existed is for a hangboard.
	old, old_ok := decode_store(transmute([]byte)string(`{"version":1,"settings":{"hold_s":10},"grips":[{"style":"Pinch","max_one_kg":40,"enabled":true}]}`))
	defer destroy_store(&old)
	testing.expect(t, old_ok)
	testing.expect_value(t, old.settings.equipment, Equipment.Hangboard)
	testing.expect_value(t, old.grips[0].max_one_kg, 40)
}
