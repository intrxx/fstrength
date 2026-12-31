package web

import "base:runtime"
import "core:fmt"
import "core:math"

import tr "../training"

Screen :: enum {
	Home,
	Setup,
	Heavy, // before a heavy session
	Test,  // before a max test and between its tries
	Session,
	Done,
}

// Buttons carry one of these as a number, plus an argument and a value.
Action :: enum i32 {
	Start,
	Toggle_Pause,
	Skip,
	Back,
	End_Session,
	Rate,
	Go_Home,
	Go_Setup,
	Go_Heavy,
	Go_Test,
	Start_Heavy,
	Start_Try,
	Answer_Try,
	Finish_Test,
	Delete_Log,
	Undo_Delete,
	Open_Grip,
	Toggle_Grip,
	Add_Grip,
	Remove_Grip,
	Move_Grip,
	Set_Style,
	Set_Edge,
	Set_Max,
	Set_Strong_Max,
	Set_Weight,
	Set_Strong_Grip,
	Set_Bodyweight,
	Set_Heavy_Percent,
	Set_Try,
	Set_Equipment,
	Set_Hands,
	Set_Hold,
	Set_Rest,
	Set_Minutes,
	Set_Load,
	Toggle_Sound,
	Toggle_Voice,
	Toggle_Override,
	Test_Cues,
}

App :: struct {
	store:        tr.Store,
	screen:       Screen,

	session:      tr.Session,
	started:      f64,
	events:       [dynamic]tr.Event,
	// What the session was planned with. The store can change under it when
	// the app is also open in another tab.
	run_kind:     tr.Kind,
	run_settings: tr.Settings,
	run_grips:    [dynamic]tr.Grip,
	spoken_grip:  int, // the last grip the voice named, or -1

	shown_second: int,
	shown_minute: int,
	open_grip:    int, // -1 when every grip is folded

	deleted:      [dynamic]tr.Log, // what Undo brings back
	deleted_at:   f64,
	logged:       f64, // start time of the log on the Done screen
	ran_out:      bool, // the session ended by itself, not by End session

	wake_failed:  bool,
	store_failed: bool,
	unreadable:   bool, // saved data was found but could not be read
	hands_off:    bool, // ... nor copied, so it must not be written over
}

// A second tap this soon after deleting is a double tap.
DOUBLE_TAP_S :: 0.5

app: App
app_context: runtime.Context

main :: proc() {
	app_context = context
	app.open_grip = -1

	app.store = tr.default_store()
	load_store()

	if tr.restore_session(&app.store, &app.session, unix_now()) {
		app.started = app.store.saved.started
		remember_plan(app.store.saved.kind)
		go(.Session)
	} else if tr.test_is_recent(app.store.test, unix_now()) {
		go(.Test)
	} else {
		if log, ok := tr.unfinished_log(&app.store); ok {
			log_session(log)
			tr.forget_session(&app.store)
			save()
		}
		if app.store.test.started > 0 {
			log_test()
			save()
		}
		go(.Home)
	}
	free_all(context.temp_allocator)
}

// Replaces what is in memory with what is saved, if that can be read.
load_store :: proc() -> bool {
	size := int(store_load())
	if size == 0 {
		return false
	}
	data := make([]byte, size, context.temp_allocator)
	store_read(data)
	store, ok := tr.decode_store(data)
	if !ok {
		app.unreadable = true
		app.hands_off = !store_set_aside()
		return false
	}
	tr.destroy_store(&app.store)
	app.store = store
	return true
}

// Call before changing the store, so that a save never undoes another tab's.
sync_store :: proc() -> bool {
	return store_changed() && load_store()
}

@(export)
on_action :: proc "c" (action: Action, arg: i32, value: f64) {
	context = app_context
	defer free_all(context.temp_allocator)
	// int() must not see a number that is too large. Only the weight for a try
	// can be negative: that much comes off your bodyweight.
	act(action, int(arg), clamp(value, -100_000, 100_000))
}

@(export)
on_frame :: proc "c" (now: f64) {
	context = app_context
	defer free_all(context.temp_allocator)
	if app.screen == .Test {
		refresh_rest(now)
	}
	if app.screen != .Session {
		return
	}
	tr.session_tick(&app.session, now, &app.events)
	handle_events()
	if app.screen == .Session {
		refresh_session()
	}
}

// Called every few seconds, when the app comes back, and when another tab saves.
@(export)
on_idle :: proc "c" () {
	context = app_context
	defer free_all(context.temp_allocator)
	if app.screen == .Session {
		return
	}
	if sync_store() || app.screen == .Home && int(unix_now()) / 60 != app.shown_minute {
		render()
	}
}

@(export)
on_hidden :: proc "c" () {
	context = app_context
	defer free_all(context.temp_allocator)
	if app.screen == .Session && !app.session.paused {
		pause(true)
	}
	if app.screen == .Test {
		set_running(false)
	}
}

// Called when the app comes into view, also the first time.
@(export)
on_shown :: proc "c" () {
	context = app_context
	defer free_all(context.temp_allocator)
	if app.screen == .Test && app.store.test.started > 0 {
		set_running(true)
	}
}

@(export)
on_wake_lock :: proc "c" (ok: bool) {
	context = app_context
	app.wake_failed = !ok
	set_text("wake", wake_text())
}

go :: proc(screen: Screen) {
	app.screen = screen
	if screen != .Home {
		for log in app.deleted {
			tr.delete_log(log)
		}
		clear(&app.deleted)
	}
	render()
	scroll_to_top()
}

save :: proc() {
	if app.hands_off {
		app.store_failed = true
		return
	}
	data, ok := tr.encode_store(app.store, context.temp_allocator)
	app.store_failed = !ok || !store_write(data)
}

// Saves the session in progress. Done after every hold, so that a dead battery
// costs one hold at most.
checkpoint :: proc() {
	if app.run_kind == .Test {
		return // A try that was cut off is simply done again.
	}
	sync_store()
	tr.save_session(&app.store, &app.session, app.run_kind, app.started, unix_now())
	save()
}

act :: proc(action: Action, arg: int, amount: f64) {
	value := int(amount + 0.5)
	if sync_store() {
		// These name an entry by its place, which may have moved.
		#partial switch action {
		case .Delete_Log, .Open_Grip, .Toggle_Grip, .Remove_Grip, .Move_Grip, .Set_Style, .Set_Edge, .Set_Max, .Set_Strong_Max, .Set_Weight, .Set_Strong_Grip:
			render()
			return
		}
	}
	s := &app.store.settings
	grips := &app.store.grips

	// Grip buttons can outlive their grip by one tap; ignore those.
	#partial switch action {
	case .Open_Grip, .Toggle_Grip, .Remove_Grip, .Move_Grip, .Set_Style, .Set_Edge, .Set_Max, .Set_Strong_Max, .Set_Weight, .Set_Strong_Grip:
		if arg < 0 || arg >= len(grips) {
			return
		}
	}

	switch action {
	case .Start:
		start(.No_Hang)
		return
	case .Go_Heavy:
		go(.Heavy)
		return
	case .Start_Heavy:
		if app.screen == .Heavy {
			start(.Heavy)
		}
		return
	case .Go_Test:
		if app.store.test.started <= 0 {
			tr.test_prepare(&app.store)
		}
		go(.Test)
		return
	case .Start_Try:
		if app.screen != .Test || app.store.test.asking {
			return
		}
		if app.store.test.started <= 0 && !tr.test_begin(&app.store, unix_now()) {
			return
		}
		save()
		start(.Test)
		return
	case .Answer_Try:
		if app.screen != .Test || !app.store.test.asking {
			return
		}
		if tr.test_answer(&app.store.test, arg == 1, tr.strong_hands(s^)) {
			finish_test()
			return
		}
	case .Finish_Test:
		if app.screen == .Test {
			finish_test()
		}
		return
	case .Toggle_Pause:
		if app.screen == .Session {
			pause(!app.session.paused)
		}
		return
	case .Skip, .Back:
		if app.screen != .Session {
			return
		}
		if action == .Skip {
			tr.session_skip(&app.session, &app.events)
		} else {
			tr.session_back(&app.session, &app.events)
		}
		handle_events()
		if app.screen == .Session {
			checkpoint()
		}
		return
	case .End_Session:
		if app.screen == .Session {
			finish(ran_out = false)
		}
		return
	case .Rate:
		if i, ok := tr.find_log(app.store.logs[:], app.logged); ok && arg >= 0 && arg < len(tr.Feel) {
			app.store.logs[i].feel = tr.Feel(arg)
		}
	case .Go_Home:
		go(.Home)
		return
	case .Go_Setup:
		app.open_grip = -1
		go(.Setup)
		return
	case .Delete_Log:
		if arg < 0 || arg >= len(app.store.logs) || is_double_tap() {
			return
		}
		log := app.store.logs[arg]
		append(&app.deleted, log)
		ordered_remove(&app.store.logs, arg)
		tr.take_back_test(grips[:], app.store.logs[:], log)
		if app.screen == .Done {
			app.screen = .Home
			scroll_to_top()
		}
	case .Undo_Delete:
		if is_double_tap() {
			return
		}
		// The last one deleted comes back first, so that the maxes do too.
		#reverse for &log in app.deleted {
			if tr.is_latest_test(app.store.logs[:], log) {
				tr.apply_test(grips[:], &log)
			}
			tr.add_log(&app.store.logs, log)
		}
		clear(&app.deleted)

	case .Open_Grip:
		app.open_grip = -1 if app.open_grip == arg else arg
	case .Toggle_Grip:
		grips[arg].enabled = !grips[arg].enabled
	case .Add_Grip:
		if len(grips) < tr.MAX_GRIPS {
			append(grips, tr.Grip{style = .Open_Hand, edge_mm = 20, enabled = true})
			app.open_grip = len(grips) - 1
		}
	case .Remove_Grip:
		ordered_remove(grips, arg)
		app.open_grip = -1
	case .Move_Grip:
		if value < 0 || value >= len(grips) || value == arg {
			return
		}
		tr.move_grip(grips[:], arg, value)
		app.open_grip = tr.place_after_move(app.open_grip, arg, value)
	case .Set_Style:
		if value >= 0 && value < len(tr.Style) {
			grips[arg].style = tr.Style(value)
		}
	case .Set_Edge:
		grips[arg].edge_mm = value
	case .Set_Max:
		tr.set_max_kg(&grips[arg], s.hands, amount)
	case .Set_Strong_Max:
		tr.set_max_kg(&grips[arg], tr.strong_hands(s^), amount)
	case .Set_Weight:
		tr.set_weight_kg(&grips[arg], s.hands, amount)

	case .Set_Strong_Grip:
		tr.pick_strong_grip(grips[:], arg)
		if app.store.test.started <= 0 {
			tr.test_prepare(&app.store)
		}
	case .Set_Bodyweight:
		s.bodyweight_kg = amount
		tr.sanitize(&app.store)
		if app.store.test.started <= 0 {
			tr.test_prepare(&app.store)
		}
	case .Set_Heavy_Percent:
		s.heavy_percent = value
	case .Set_Try:
		tr.test_set_kg(&app.store.test, tr.own_weight(s^) + amount)

	case .Set_Equipment:
		s.equipment = .Weights if value == int(tr.Equipment.Weights) else .Hangboard
	case .Set_Hands:
		s.hands = .Both if value == int(tr.Hands.Both) else .One_At_A_Time
	case .Set_Hold:
		s.hold_s = value
	case .Set_Rest:
		s.rest_s = value
	case .Set_Minutes:
		s.minutes = value
	case .Set_Load:
		s.load_percent = value
	case .Toggle_Sound:
		s.sound = !s.sound
	case .Toggle_Voice:
		s.voice = !s.voice
	case .Toggle_Override:
		s.override_silent = !s.override_silent
	case .Test_Cues:
		claim_audio(s.override_silent)
		cue_hold()
		speak("Left hand, half crimp.")
		release_audio(CUES_FADE_S)
		return
	}

	tr.sanitize(&app.store)
	save()
	render()
}

is_double_tap :: proc() -> bool {
	now := unix_now()
	since := now - app.deleted_at
	app.deleted_at = now
	return since >= 0 && since < DOUBLE_TAP_S
}

// Fills in the local day and time and adds the log to the history.
log_session :: proc(log: tr.Log) {
	log := log
	local := tr.local_time(log.ended, int(utc_offset_min(log.ended)))
	log.day = local.day
	log.minute = local.second / 60
	tr.add_log(&app.store.logs, log)
}

remember_plan :: proc(kind: tr.Kind) {
	delete(app.run_grips)
	app.run_kind = kind
	app.run_settings, app.run_grips = tr.run_setup(app.store, kind)
	app.spoken_grip = -1
}

start :: proc(kind: tr.Kind) {
	remember_plan(kind)
	steps := tr.build_plan(app.run_settings, app.run_grips[:])
	if len(steps) == 0 {
		delete(steps)
		return
	}
	now := unix_now()
	app.started = now
	clear(&app.events)
	tr.session_start(&app.session, steps, now)

	// iOS only lets sound and speech start from a tap, so make some right here.
	claim_audio(app.store.settings.override_silent)
	cue_tick(true)
	speak_hold("Get ready. ", tr.current(&app.session))

	set_running(true)
	go(.Session)
}

pause :: proc(paused: bool) {
	now := unix_now()
	if paused {
		// Count the time up to this moment before stopping.
		tr.session_tick(&app.session, now, &app.events)
		handle_events()
		if app.screen != .Session {
			return
		}
		hush()
		release_audio(0)
	} else {
		// As in start: after a reload iOS needs this tap to allow speech again.
		step := tr.current(&app.session)
		claim_audio(app.store.settings.override_silent)
		cue_tick(true)
		speak_hold("" if step.kind == .Hold else "Next, ", step)
	}
	tr.session_set_paused(&app.session, paused, now)
	set_running(!paused)
	checkpoint()
	render()
}

handle_events :: proc() {
	rerender := false
	finished := false
	for e in app.events {
		switch e.kind {
		case .Step_Started:
			step := tr.current(&app.session)
			rerender = true
			if app.session.paused {
				continue
			}
			if step.kind == .Hold {
				cue_hold()
			} else {
				cue_release()
				checkpoint()
				if step.duration >= 8 {
					speak_hold("Rest. Next, ", step)
				} else if step.grip != app.spoken_grip {
					speak_hold("", step)
				} else {
					speak(hand_name(step.hand))
				}
			}
		case .Countdown:
			cue_tick(tr.current(&app.session).kind != .Hold)
		case .Warning:
			cue_tick(true)
			speak(fmt.tprintf("%d seconds.", e.value))
		case .Froze:
			set_running(false)
			hush()
			release_audio(0)
			checkpoint()
			rerender = true
		case .Finished:
			finished = true
		}
	}
	clear(&app.events)
	if finished {
		finish(ran_out = true)
	} else if rerender {
		render()
	}
}

// Logs whatever was completed and shows the summary.
finish :: proc(ran_out: bool) {
	if app.run_kind == .Test {
		end_try(ran_out)
		return
	}
	set_running(false)
	hush()
	sync_store()
	// Recovery starts at the last hold, not at the tap on End session.
	log, some := tr.session_log(app.session.steps[:], app.session.done[:], app.run_kind, app.run_settings, app.run_grips[:], app.started, app.session.last_hold)
	if some {
		log_session(log)
	}
	app.logged = app.started
	app.ran_out = ran_out
	if ran_out {
		cue_finish()
		speak("Session done.")
	}
	release_audio(CUES_FADE_S if ran_out else 0)
	tr.forget_session(&app.store)
	save()
	go(.Done if some else .Home)
}

// ---- Max test

// The timer of one try is over. Ended by hand, the try does not count.
end_try :: proc(ran_out: bool) {
	hush()
	sync_store()
	if ran_out {
		tr.test_tried(&app.store.test, unix_now())
		cue_release()
		speak("Rest. Did you hold it?")
	}
	save()
	app.shown_second = -1
	// Keeps the screen on, also through the rest.
	set_running(true)
	go(.Test)
}

// Runs every frame between two tries.
refresh_rest :: proc(now: f64) {
	test := app.store.test
	if test.started <= 0 || test.rested_from <= 0 {
		return
	}
	left := rest_seconds(now)
	if left == app.shown_second {
		return
	}
	was := app.shown_second
	app.shown_second = left
	if left > 0 {
		set_text("rest", minutes_seconds(left))
	} else {
		render()
		if was > 0 {
			cue_tick(true)
			speak("Rest is over.")
		}
	}
}

rest_seconds :: proc(now: f64) -> int {
	return int(math.ceil(tr.test_rest_left(app.store.test, now)))
}

// Moves the test into the history and sets the max it found.
log_test :: proc() -> bool {
	log, ok := tr.test_log(app.store)
	app.store.test = {}
	if ok {
		tr.apply_test(app.store.grips[:], &log)
		log_session(log)
		app.logged = log.started
	}
	return ok
}

finish_test :: proc() {
	set_running(false)
	hush()
	sync_store()
	app.ran_out = true
	done := log_test()
	save()
	if done {
		cue_finish()
	}
	release_audio(CUES_FADE_S)
	go(.Done if done else .Home)
}

hand_name :: proc(hand: tr.Hand) -> string {
	switch hand {
	case .Left:  return "Left hand"
	case .Right: return "Right hand"
	case .Both:  return "Both hands"
	}
	return ""
}

// Names the weight too when it is time to put it on.
spoken_hold :: proc(step: tr.Step) -> string {
	grip := app.run_grips[step.grip]
	if load := run_load(grip, spoken = true); load != "" && step.grip != app.spoken_grip {
		return fmt.tprintf("%s, %s, %s.", hand_name(step.hand), tr.style_names[grip.style], load)
	}
	return fmt.tprintf("%s, %s.", hand_name(step.hand), tr.style_names[grip.style])
}

speak_hold :: proc(before: string, step: tr.Step) {
	speak(fmt.tprintf("%s%s", before, spoken_hold(step)))
	app.spoken_grip = step.grip
}

speak :: proc(text: string) {
	if app.store.settings.voice {
		say(text)
	}
}

beep :: proc(hz, delay, seconds, volume: f64) {
	if app.store.settings.sound {
		tone(hz, delay, seconds, volume)
	}
}

cue_tick :: proc(strong: bool) {
	beep(660, 0, 0.09, 0.5 if strong else 0.2)
}

cue_hold :: proc() {
	beep(988, 0, 0.45, 0.7)
}

cue_release :: proc() {
	beep(494, 0, 0.18, 0.6)
	beep(370, 0.18, 0.35, 0.6)
}

// Long enough for the last beep and sentence to end.
CUES_FADE_S :: 4

cue_finish :: proc() {
	beep(523, 0, 0.18, 0.6)
	beep(659, 0.18, 0.18, 0.6)
	beep(784, 0.36, 0.6, 0.6)
}
