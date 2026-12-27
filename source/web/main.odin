package web

import "base:runtime"
import "core:fmt"

import tr "../training"

Screen :: enum {
	Home,
	Setup,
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
	Delete_Log,
	Undo_Delete,
	Open_Grip,
	Toggle_Grip,
	Add_Grip,
	Remove_Grip,
	Set_Style,
	Set_Edge,
	Set_Max,
	Set_Weight,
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
		remember_plan()
		go(.Session)
	} else {
		if log, ok := tr.unfinished_log(&app.store); ok {
			log_session(log)
			tr.forget_session(&app.store)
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
	// Nothing here is negative or large, and int() must not see a number that is.
	act(action, int(arg), clamp(value, 0, 100_000))
}

@(export)
on_frame :: proc "c" (now: f64) {
	context = app_context
	defer free_all(context.temp_allocator)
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
	sync_store()
	tr.save_session(&app.store, &app.session, app.started, unix_now())
	save()
}

act :: proc(action: Action, arg: int, amount: f64) {
	value := int(amount + 0.5)
	if sync_store() {
		// These name an entry by its place, which may have moved.
		#partial switch action {
		case .Delete_Log, .Open_Grip, .Toggle_Grip, .Remove_Grip, .Set_Style, .Set_Edge, .Set_Max, .Set_Weight:
			render()
			return
		}
	}
	s := &app.store.settings
	grips := &app.store.grips

	// Grip buttons can outlive their grip by one tap; ignore those.
	#partial switch action {
	case .Open_Grip, .Toggle_Grip, .Remove_Grip, .Set_Style, .Set_Edge, .Set_Max, .Set_Weight:
		if arg < 0 || arg >= len(grips) {
			return
		}
	}

	switch action {
	case .Start:
		start()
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
		append(&app.deleted, app.store.logs[arg])
		ordered_remove(&app.store.logs, arg)
		if app.screen == .Done {
			app.screen = .Home
			scroll_to_top()
		}
	case .Undo_Delete:
		if is_double_tap() {
			return
		}
		for log in app.deleted {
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
	case .Set_Style:
		if value >= 0 && value < len(tr.Style) {
			grips[arg].style = tr.Style(value)
		}
	case .Set_Edge:
		grips[arg].edge_mm = value
	case .Set_Max:
		tr.set_max_kg(&grips[arg], s.hands, value)
	case .Set_Weight:
		tr.set_weight_kg(&grips[arg], s.hands, amount)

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

remember_plan :: proc() {
	app.run_settings = app.store.settings
	clear(&app.run_grips)
	append(&app.run_grips, ..app.store.grips[:])
	app.spoken_grip = -1
}

start :: proc() {
	steps := tr.build_plan(app.store.settings, app.store.grips[:])
	if len(steps) == 0 {
		delete(steps)
		return
	}
	now := unix_now()
	app.started = now
	clear(&app.events)
	tr.session_start(&app.session, steps, now)
	remember_plan()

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
	set_running(false)
	hush()
	sync_store()
	holds := tr.holds_done(&app.session)
	if holds > 0 {
		// Recovery starts at the last hold, not at the tap on End session.
		log_session({
			started = app.started,
			ended   = app.session.last_hold,
			holds   = holds,
			planned = tr.hold_count(app.session.steps[:]),
		})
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
	go(.Done if holds > 0 else .Home)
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
	kg := tr.weight_kg(grip, app.run_settings.hands)
	if app.run_settings.equipment == .Weights && kg > 0 && step.grip != app.spoken_grip {
		return fmt.tprintf("%s, %s, %s %s.", hand_name(step.hand), tr.style_names[grip.style], number(kg), "kilo" if kg == 1 else "kilos")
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
