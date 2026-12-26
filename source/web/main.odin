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

	shown_second: int,
	shown_minute: int,
	open_grip:    int, // -1 when every grip is folded
	deleted:      Maybe(tr.Log),
	logged:       bool, // the Done screen has a log entry to rate
	wake_failed:  bool,
	store_failed: bool,
}

app: App
app_context: runtime.Context

main :: proc() {
	app_context = context
	app.open_grip = -1

	loaded := false
	if size := store_size(); size > 0 {
		data := make([]byte, int(size))
		defer delete(data)
		store_read(data)
		app.store, loaded = tr.decode_store(data)
	}
	if !loaded {
		app.store = tr.default_store()
	}

	if tr.restore_session(&app.store, &app.session, unix_now()) {
		app.started = app.store.saved.started
		go(.Session)
	} else {
		go(.Home)
	}
	free_all(context.temp_allocator)
}

@(export)
on_action :: proc "c" (action: Action, arg: i32, value: f64) {
	context = app_context
	defer free_all(context.temp_allocator)
	act(action, int(arg), int(value))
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

// Called every few seconds while no session runs, and when the app comes back.
@(export)
on_idle :: proc "c" () {
	context = app_context
	defer free_all(context.temp_allocator)
	if app.screen == .Home && int(unix_now()) / 60 != app.shown_minute {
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
		app.deleted = nil
	}
	render()
	scroll_to_top()
}

save :: proc() {
	data, ok := tr.encode_store(app.store, context.temp_allocator)
	app.store_failed = !ok || !store_write(data)
}

act :: proc(action: Action, arg, value: int) {
	s := &app.store.settings
	grips := &app.store.grips

	// Grip buttons can outlive their grip by one tap; ignore those.
	#partial switch action {
	case .Open_Grip, .Toggle_Grip, .Remove_Grip, .Set_Style, .Set_Edge, .Set_Max:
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
		if app.screen == .Session && app.session.paused {
			tr.save_session(&app.store, &app.session, app.started, unix_now())
			save()
		}
		return
	case .End_Session:
		if app.screen == .Session {
			finish()
		}
		return
	case .Rate:
		if app.logged && len(app.store.logs) > 0 && arg >= 0 && arg < len(tr.Feel) {
			app.store.logs[len(app.store.logs) - 1].feel = tr.Feel(arg)
		}
	case .Go_Home:
		go(.Home)
		return
	case .Go_Setup:
		app.open_grip = -1
		go(.Setup)
		return
	case .Delete_Log:
		if arg < 0 || arg >= len(app.store.logs) {
			return
		}
		app.deleted = app.store.logs[arg]
		ordered_remove(&app.store.logs, arg)
		if app.screen == .Done {
			app.logged = false
			app.screen = .Home
			scroll_to_top()
		}
	case .Undo_Delete:
		if log, ok := app.deleted.?; ok {
			restore_log(log)
			app.deleted = nil
		}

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
		grips[arg].max_kg = value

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
		set_audio_mode(s.override_silent)
		cue_hold()
		speak("Left hand, half crimp.")
		return
	}

	tr.sanitize(&app.store)
	save()
	render()
}

// Puts a deleted log back where it was in time order.
restore_log :: proc(log: tr.Log) {
	at := len(app.store.logs)
	for at > 0 && app.store.logs[at - 1].ended > log.ended {
		at -= 1
	}
	inject_at(&app.store.logs, at, log)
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

	// iOS only lets sound start from a tap, so make some right here.
	set_audio_mode(app.store.settings.override_silent)
	cue_tick(true)
	next := tr.current(&app.session)
	speak(fmt.tprintf("Get ready. %s", spoken_hold(next)))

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
	} else {
		set_audio_mode(app.store.settings.override_silent)
		cue_tick(true)
	}
	tr.session_set_paused(&app.session, paused, now)
	set_running(!paused)
	if paused {
		tr.save_session(&app.store, &app.session, app.started, now)
	} else {
		tr.forget_session(&app.store)
	}
	save()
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
				if step.duration >= 8 {
					speak(fmt.tprintf("Rest. Next, %s", spoken_hold(step)))
				} else {
					speak(hand_name(step.hand))
				}
			}
		case .Countdown:
			cue_tick(tr.current(&app.session).kind != .Hold)
		case .Froze:
			set_running(false)
			tr.save_session(&app.store, &app.session, app.started, unix_now())
			save()
			rerender = true
		case .Finished:
			finished = true
		}
	}
	clear(&app.events)
	if finished {
		finish()
	} else if rerender {
		render()
	}
}

// Logs whatever was completed and shows the summary.
finish :: proc() {
	set_running(false)
	hush()
	now := unix_now()
	holds := tr.holds_done(&app.session)
	planned := tr.hold_count(app.session.steps[:])
	app.logged = holds > 0
	if app.logged {
		local := tr.local_time(now, int(utc_offset_min(now)))
		append(&app.store.logs, tr.Log {
			started = app.started,
			ended   = now,
			day     = local.day,
			minute  = local.second / 60,
			holds   = holds,
			planned = planned,
		})
		if holds == planned {
			cue_finish()
			speak("Session done.")
		}
	}
	tr.forget_session(&app.store)
	save()
	go(.Done if app.logged else .Home)
}

hand_name :: proc(hand: tr.Hand) -> string {
	switch hand {
	case .Left:  return "Left hand"
	case .Right: return "Right hand"
	case .Both:  return "Both hands"
	}
	return ""
}

spoken_hold :: proc(step: tr.Step) -> string {
	return fmt.tprintf("%s, %s.", hand_name(step.hand), tr.style_names[app.store.grips[step.grip].style])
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

cue_finish :: proc() {
	beep(523, 0, 0.18, 0.6)
	beep(659, 0.18, 0.18, 0.6)
	beep(784, 0.36, 0.6, 0.6)
}
