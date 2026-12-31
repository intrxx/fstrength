package web

import "core:fmt"
import "core:strings"

import tr "../training"

out: strings.Builder

// In format strings a literal percent sign is written %%.
put :: proc(format: string, args: ..any) {
	fmt.sbprintf(&out, format, ..args)
}

render :: proc() {
	if app.screen == .Done {
		// The log can be gone if it was deleted in another tab.
		if _, ok := tr.find_log(app.store.logs[:], app.logged); !ok {
			app.screen = .Home
		}
	}
	out = strings.builder_make(context.temp_allocator)
	app.shown_minute = int(unix_now()) / 60
	switch app.screen {
	case .Home:
		set_screen("home")
		view_home()
	case .Setup:
		set_screen("setup")
		view_setup()
	case .Heavy:
		set_screen("setup")
		view_heavy()
	case .Test:
		set_screen("setup")
		view_test()
	case .Session:
		step := tr.current(&app.session)
		set_screen("paused" if app.session.paused else "hold" if step.kind == .Hold else "rest")
		view_session()
	case .Done:
		set_screen("done")
		view_done()
	}
	set_html(strings.to_string(out))
	if app.screen == .Session {
		app.shown_second = -1
		refresh_session()
	}
}

// ---- Home ----------------------------------------------------------------

view_home :: proc() {
	now := unix_now()
	offset := int(utc_offset_min(now))
	local := tr.local_time(now, offset)
	logs := app.store.logs[:]
	left := tr.recovery_left(logs, now)
	today := tr.sessions_on(logs, local.day)
	steps := tr.build_plan(app.store.settings, app.store.grips[:], context.temp_allocator)

	put(`<header><h1>fstrength</h1>%s</header>`, button(.Go_Setup, "Setup", "quiet"))

	put(`<section class="hero">`)
	ready_at := clock(tr.local_time(now + left, offset).second / 60)
	switch {
	case today >= tr.SESSIONS_PER_DAY && left > 0:
		put(`<p class="big">Done for today</p><p>Your fingers can go again at %s.</p>`, ready_at)
	case today >= tr.SESSIONS_PER_DAY:
		put(`<p class="big">Done for today</p><p>Both sessions are in. See you tomorrow.</p>`)
	case left > 0:
		put(`<p class="big">Ready at %s</p><p>%s of recovery left.</p>`, ready_at, duration(left))
	case today == 1:
		put(`<p class="big">Ready</p><p>Second of two sessions today.</p>`)
	case:
		put(`<p class="big">Ready</p><p>First of two sessions today.</p>`)
	}
	view_day(now - f64(local.second), now)

	if len(steps) == 0 {
		put(`<p class="note">No grip is turned on. Turn one on in Setup to start.</p>`)
	} else {
		resting := left > 0 || today >= tr.SESSIONS_PER_DAY
		put(
			`<button class="start%s" data-a="%d">%s<small>%d holds, about %d min</small></button>`,
			" soft" if resting else "",
			int(Action.Start),
			"Start anyway" if resting else "Start",
			tr.hold_count(steps[:]),
			int(tr.plan_seconds(steps[:]) / 60 + 0.5),
		)
	}
	put(`</section>`)

	if app.store_failed {
		put(`<p class="note">This browser is not letting the app save. Your sessions will be lost when you close it.</p>`)
	}
	if app.unreadable {
		put(`<p class="note">Your saved history could not be read, so the app started fresh. The old data is still stored on this device.</p>`)
	}
	if n := len(app.deleted); n > 0 {
		label := "Session deleted." if n == 1 else fmt.tprintf("%d sessions deleted.", n)
		put(`<p class="note toast" role="status">%s %s</p>`, label, button(.Undo_Delete, "Undo", "quiet"))
	}

	view_strength(logs, local.day)

	put(`<section><h2>Grips in rotation</h2><ul class="grips">`)
	for g in app.store.grips {
		if g.enabled {
			put(`<li>`)
			draw_grip(g.style, false)
			put(`<b>%s</b><span>%s</span></li>`, tr.style_names[g.style], grip_detail(g, app.store.settings))
		}
	}
	put(`</ul></section>`)

	view_month(logs, local.day)
	view_recent(logs, local.day)

	if should_install() {
		put(`<section><h2>Put it on your Home Screen</h2><p>In Safari tap Share, then Add to Home Screen. It then opens full screen, works offline and keeps its history.</p></section>`)
	}
}

// Midnight to midnight: sessions as blocks, each followed by its recovery.
view_day :: proc(midnight, now: f64) {
	percent :: proc(unix, midnight: f64) -> f64 {
		return clamp((unix - midnight) / tr.DAY_S * 100, 0, 100)
	}
	put(`<div class="day" role="img" aria-label="Today's sessions and recovery time"><div class="track">`)
	for l in app.store.logs {
		if l.ended + tr.RECOVERY_S <= midnight || l.ended > midnight + tr.DAY_S {
			continue
		}
		from, to := percent(l.ended, midnight), percent(l.ended + tr.RECOVERY_S, midnight)
		put(`<i class="recovery" style="left:%.2f%%;width:%.2f%%"></i>`, from, to - from)
		if l.ended >= midnight {
			put(`<i class="session" style="left:%.2f%%"></i>`, from)
		}
	}
	put(`<i class="now" style="left:%.2f%%"></i></div>`, percent(now, midnight))
	put(`<ol><li>0</li><li>6</li><li>12</li><li>18</li><li>24</li></ol></div>`)
}

view_month :: proc(logs: []tr.Log, today: int) {
	DAYS :: 30
	total := 0
	for l in logs {
		if l.day > today - DAYS && l.day <= today {
			total += 1
		}
	}
	put(`<section><h2>%d %s in 30 days</h2>`, total, "session" if total == 1 else "sessions")
	put(`<div class="month" role="img" aria-label="Sessions per day over the last 30 days">`)
	for day in today - DAYS + 1 ..= today {
		n := tr.sessions_on(logs, day)
		put(`<i class="n%d"></i>`, min(n, tr.SESSIONS_PER_DAY))
	}
	put(`</div><p class="ends"><span>%s</span><span>Today</span></p></section>`, day_name(today - DAYS + 1, today))
}

view_recent :: proc(logs: []tr.Log, today: int) {
	SHOWN :: 6
	if len(logs) == 0 {
		return
	}
	put(`<section><h2>Recent sessions</h2><ul class="logs">`)
	#reverse for l, i in logs {
		if len(logs) - i == SHOWN + 1 {
			put(`</ul><details id="older"><summary>Older sessions</summary><ul class="logs">`)
		}
		put(`<li><span><b>%s, %s</b>`, day_name(l.day, today), clock(l.minute))
		put(`<small>%s</small></span>`, log_detail(l))
		put(`<button class="quiet" data-a="%d" data-n="%d" aria-label="Delete session of %s, %s">Delete</button></li>`,
			int(Action.Delete_Log), i, day_name(l.day, today), clock(l.minute))
	}
	put(`</ul>%s</section>`, "</details>" if len(logs) > SHOWN else "")
}

// ---- Session -------------------------------------------------------------

view_session :: proc() {
	s := &app.session
	step := tr.current(s)
	grip := app.run_grips[step.grip]

	put(`<div class="run"><div class="level" id="level"></div>`)
	put(`<div class="top"><span>`)
	if app.run_kind == .Test {
		put(`Try %d of up to %d`, app.store.test.tries + 1, tr.TEST_TRIES)
	} else {
		put(`Round %d of %d`, step.round + 1, tr.round_count(app.run_settings))
	}
	put(`</span><div class="pips" aria-hidden="true">`)
	for other, i in s.steps {
		if other.kind == .Hold {
			state := "done" if s.done[i] else "here" if i == s.index || i == s.index + 1 && step.kind != .Hold else ""
			put(`<i class="%s"></i>`, state)
		}
	}
	put(`</div></div>`)

	put(`<div class="count%s" id="count" role="timer"></div>`, " long" if step.duration >= 100 else "")

	heading: string
	switch {
	case s.paused:
		heading = "Paused"
	case step.kind == .Hold:
		heading = hand_name(step.hand)
	case step.kind == .Prep:
		heading = "Get ready"
	case:
		heading = "Rest"
	}
	put(`<div class="what"><p class="big" aria-live="polite">%s</p><div class="grip">`, heading)
	draw_grip(grip.style, step.hand == .Left)
	put(`<p>`)
	if step.kind != .Hold || s.paused {
		put(`<span>%s%s</span>`, "" if step.kind == .Hold else "Next: ", hand_name(step.hand))
	}
	put(`<b>%s</b>`, tr.style_names[grip.style])
	if load := run_load(grip); load != "" {
		// The hold before this one used step.index - 1, still on the floor.
		change := step.kind == .Rest && load != run_load(app.run_grips[s.steps[s.index - 1].grip])
		put(`<b class="kg">%s%s</b>`, "Change to " if change else "", load)
		if grip.edge_mm > 0 {
			put(`<span>%d mm</span>`, grip.edge_mm)
		}
	} else {
		put(`<span>%s</span>`, grip_detail(grip, app.run_settings))
	}
	put(`</p></div></div>`)

	put(`<p class="wake" id="wake" role="status">%s</p>`, wake_text())
	put(`<div class="controls">`)
	put(`%s`, button(.Back, "Back"))
	put(`%s`, button(.Toggle_Pause, "Resume" if s.paused else "Pause", "main"))
	put(`%s`, button(.Skip, "Skip"))
	if s.paused {
		put(`%s`, button(.End_Session, "End session", "end"))
	}
	put(`</div></div>`)
}

// Runs every frame, so it only touches what changes.
refresh_session :: proc() {
	s := &app.session
	step := tr.current(s)
	set_level("level", tr.remaining(s) / step.duration)
	if second := tr.display_seconds(s); second != app.shown_second {
		app.shown_second = second
		set_text("count", fmt.tprintf("%d", second))
	}
}

wake_text :: proc() -> string {
	return "This phone may lock its screen. Set a longer Auto-Lock time." if app.wake_failed else ""
}

view_done :: proc() {
	index, _ := tr.find_log(app.store.logs[:], app.logged)
	log := app.store.logs[index]
	if log.kind == .Test {
		view_test_done(log, index)
		return
	}
	ready := log.ended + tr.RECOVERY_S
	from := "again now"
	if ready > unix_now() {
		from = fmt.tprintf("for the next session from %s", clock(tr.local_time(ready, int(utc_offset_min(ready))).second / 60))
	}

	put(`<section class="hero"><p class="big">%s</p>`, "Session done" if app.ran_out else "Ended early")
	put(`<p>%d of %d holds. Your fingers are ready %s.%s</p></section>`, log.holds, log.planned, from, " Leave two days before the next heavy session." if log.kind == .Heavy else "")

	put(`<section><h2>How did the load feel?</h2><div class="choices">`)
	for feel in tr.Feel {
		if feel != .Unrated {
			put(`<button data-a="%d" data-n="%d" aria-pressed="%v">%s</button>`, int(Action.Rate), int(feel), log.feel == feel, feel_name(feel, log.kind))
		}
	}
	put(`</div><p class="advice" role="status">%s`, advice(log))
	put(`</p></section><section class="actions">%s`, button(.Go_Home, "Done", "start"))
	put(`<button class="quiet" data-a="%d" data-n="%d">Delete this session</button></section>`, int(Action.Delete_Log), index)
}

// ---- Setup ---------------------------------------------------------------

view_setup :: proc() {
	s := app.store.settings
	put(`<header><h1>Setup</h1>%s</header>`, button(.Go_Home, "Done", "quiet"))

	count := len(app.store.grips)
	put(`<section><h2>Grips</h2><p>Each round moves on to the next grip that is turned on.%s</p><ul class="edit">`, " Drag the dots to change the order." if count > 1 else "")
	for g, i in app.store.grips {
		open := app.open_grip == i
		put(`<li><div class="row">`)
		if count > 1 {
			put(`<button class="handle" id="move%d" data-m="%d" data-n="%d" aria-label="Move %s, %d of %d">`, i, int(Action.Move_Grip), i, tr.style_names[g.style], i + 1, count)
			put(`<svg viewBox="0 0 10 18" aria-hidden="true"><path d="M2 2h.01M8 2h.01M2 9h.01M8 9h.01M2 16h.01M8 16h.01"/></svg></button>`)
		}
		put(`<button class="name" data-a="%d" data-n="%d" aria-expanded="%v">`, int(Action.Open_Grip), i, open)
		draw_grip(g.style, false)
		put(`<span><b>%s</b><small>%s</small></span></button>`, tr.style_names[g.style], grip_detail(g, s))
		toggle(.Toggle_Grip, i, g.enabled, tr.style_names[g.style])
		put(`</div>`)
		if open {
			view_grip_editor(g, i)
		}
		put(`</li>`)
	}
	put(`</ul>`)
	if count < tr.MAX_GRIPS {
		put(`%s`, button(.Add_Grip, "Add a grip", "wide"))
	}
	put(`</section>`)

	put(`<section><h2>Session</h2>`)
	put(`<div class="field"><span>Train with</span><div class="segments">`)
	segment(.Set_Equipment, int(tr.Equipment.Hangboard), "Hangboard", s.equipment == .Hangboard)
	segment(.Set_Equipment, int(tr.Equipment.Weights), "Weights", s.equipment == .Weights)
	put(`</div></div>`)
	put(`<div class="field"><span>Hands</span><div class="segments">`)
	segment(.Set_Hands, int(tr.Hands.One_At_A_Time), "One at a time", s.hands == .One_At_A_Time)
	segment(.Set_Hands, int(tr.Hands.Both), "Both", s.hands == .Both)
	put(`</div></div>`)
	put(`<div class="field"><span>Rest per hand</span><div class="segments">`)
	segment(.Set_Rest, 50, "50 s", s.rest_s == 50)
	segment(.Set_Rest, 20, "20 s", s.rest_s == 20)
	put(`</div></div>`)
	stepper(.Set_Hold, 0, "Hold", "s", f64(s.hold_s), tr.HOLD_S_MIN, tr.HOLD_S_MAX, 1)
	stepper(.Set_Minutes, 0, "Length", "min", f64(s.minutes), tr.MINUTES_MIN, tr.MINUTES_MAX, 1)
	if s.equipment == .Hangboard {
		stepper(.Set_Load, 0, "Load, share of your max", "%", f64(s.load_percent), tr.LOAD_MIN, tr.LOAD_MAX, 5)
	}
	put(`<p class="hint">%s%s</p></section>`, plan_summary(s), " Open a grip above to set its weight." if s.equipment == .Weights else "")

	put(`<section><h2>Cues</h2>`)
	setting(.Toggle_Sound, "Beeps", "", s.sound)
	setting(.Toggle_Voice, "Spoken hand and grip", "", s.voice)
	setting(.Toggle_Override, "Play in silent mode", "Pauses music while a session runs", s.override_silent)
	put(`%s</section>`, button(.Test_Cues, "Test cues", "wide"))

	put(`<section class="about"><h2>Why so light?</h2>`)
	put(`<p>These are no-hangs: about 40%% of your maximum, a light stretch in the fingers and forearms, with your feet on the ground or a light weight on a portable board. Tendon and ligament cells respond to the first ten minutes of loading, then need about six hours before they respond again.</p>`)
	put(`<h3>Average gain in finger strength</h3><dl>`)
	bar("Climbing only", 0)
	bar("No-hangs", 2.5)
	bar("Max hangs", 3.2)
	bar("Both", 5.8)
	put(`</dl><p>From Crimpd app logs, in "Effects of Different Loading Programs on Finger Strength in Rock Climbers" (Gilmore, Klimek, Abrahamsson, Baar). It looked back at training people logged themselves, so read it as a good sign, not proof. Only max hangs, alone or with no-hangs, clearly beat just climbing.</p>`)
	put(`<p>That is why the app has both. In a no-hang more load is not better; the heavy hangs are for that. Stop if a finger hurts.</p></section>`)

	bar :: proc(name: string, gain: f64) {
		label := fmt.tprintf("+%.1f%%", gain) if gain > 0 else "no change"
		put(`<dt>%s</dt><dd><i style="width:%.0f%%"></i>%s</dd>`, name, gain / 5.8 * 70, label)
	}
}

view_grip_editor :: proc(g: tr.Grip, i: int) {
	put(`<div class="editor"><div class="styles">`)
	for name, style in tr.style_names {
		put(`<button data-a="%d" data-n="%d" data-v="%d" aria-pressed="%v">%s</button>`, int(Action.Set_Style), i, int(style), g.style == style, name)
	}
	put(`</div>`)
	stepper(.Set_Edge, i, "Block width" if g.style == .Pinch else "Edge depth", "mm", f64(g.edge_mm), 0, tr.EDGE_MM_MAX, 1)
	hands := app.store.settings.hands
	switch app.store.settings.equipment {
	case .Hangboard:
		stepper(.Set_Max, i, "Your max, both hands" if hands == .Both else "Your max, one hand", "kg", tr.max_kg(g, hands), 0, tr.MAX_KG_MAX, 1, decimals = true)
		if hands != .Both && tr.is_strong_style(g.style) {
			stepper(.Set_Strong_Max, i, "Your max, both hands", "kg", g.max_both_kg, 0, tr.MAX_KG_MAX, 1, decimals = true)
		}
		put(`<p class="hint">Leave the max empty to go by feel. If you hang freely, your bodyweight counts too.</p>`)
	case .Weights:
		stepper(.Set_Weight, i, "Weight, both hands" if hands == .Both else "Weight, one hand", "kg", tr.weight_kg(g, hands), 0, tr.MAX_KG_MAX, 0.5, decimals = true)
		put(`<p class="hint">Pick one that feels like a light stretch: about 40%% of the most you could hold for 5 to 10 seconds.</p>`)
		if tr.is_strong_style(g.style) {
			stepper(.Set_Strong_Max, i, "Your max, both hands" if hands == .Both else "Your max, one hand", "kg", tr.max_kg(g, hands), 0, tr.MAX_KG_MAX, 1, decimals = true)
		}
	}
	put(`<button class="quiet" data-a="%d" data-n="%d">Remove this grip</button></div>`, int(Action.Remove_Grip), i)
}

plan_summary :: proc(s: tr.Settings) -> string {
	rounds := tr.round_count(s)
	if s.hands == .Both {
		return fmt.tprintf("%d rounds: hold %d s, rest %d s.", rounds, s.hold_s, s.rest_s)
	}
	gap := tr.gap_seconds(s)
	return fmt.tprintf("%d rounds: left %d s, change over %v s, right %d s, change over %v s.", rounds, s.hold_s, gap, s.hold_s, gap)
}

// ---- Pieces --------------------------------------------------------------

button :: proc(action: Action, label: string, class := "") -> string {
	return fmt.tprintf(`<button class="%s" data-a="%d">%s</button>`, class, int(action), label)
}

segment :: proc(action: Action, value: int, label: string, on: bool) {
	put(`<button data-a="%d" data-v="%d" aria-pressed="%v">%s</button>`, int(action), value, on, label)
}

toggle :: proc(action: Action, arg: int, on: bool, label: string) {
	put(`<button class="switch" role="switch" data-a="%d" data-n="%d" aria-checked="%v" aria-label="%s"></button>`, int(action), arg, on, label)
}

setting :: proc(action: Action, label, hint: string, on: bool) {
	put(`<div class="field"><span>%s<small>%s</small></span>`, label, hint)
	toggle(action, 0, on, label)
	put(`</div>`)
}

// signed is for a value that can be 0 or less, not just missing.
stepper :: proc(action: Action, arg: int, label, unit: string, value, lo, hi, step: f64, decimals := false, signed := false) {
	a := int(action)
	put(`<div class="field"><label for="f%d-%d">%s</label><div class="stepper">`, a, arg, label)
	put(`<button data-a="%d" data-n="%d" data-v="%s" aria-label="Less">&minus;</button>`, a, arg, number(max(lo, value - step)))
	// A number field may refuse the decimal comma, depending on the phone's
	// language. A text field takes both, and bridge.js reads both.
	put(`<input id="f%d-%d" %s data-c="%d" data-n="%d" placeholder="&ndash;" value="`, a, arg, `type="text" inputmode="decimal" autocomplete="off"` if decimals else `type="number" inputmode="numeric"`, a, arg)
	if value > 0 || signed {
		put(`%s`, number(value))
	}
	put(`"><span>%s</span>`, unit)
	put(`<button data-a="%d" data-n="%d" data-v="%s" aria-label="More">+</button></div></div>`, a, arg, number(min(hi, value + step)))
}

// 12 as "12", 12.5 as "12.5".
number :: proc(value: f64) -> string {
	return strings.trim_right(strings.trim_right(fmt.tprintf("%.2f", value), "0"), ".")
}

grip_detail :: proc(g: tr.Grip, s: tr.Settings) -> string {
	load := "light stretch"
	switch s.equipment {
	case .Hangboard:
		if kg, ok := tr.target_kg(g, s.hands, s.load_percent); ok {
			load = fmt.tprintf("about %.0f kg", kg)
		}
	case .Weights:
		kg := tr.weight_kg(g, s.hands)
		load = fmt.tprintf("%s kg", number(kg)) if kg > 0 else "no weight set"
	}
	if g.edge_mm > 0 {
		return fmt.tprintf("%d mm, %s", g.edge_mm, load)
	}
	return load
}

// Light is what a no-hang should be, and too little for a heavy session.
feel_name :: proc(feel: tr.Feel, kind: tr.Kind) -> string {
	switch feel {
	case .Unrated:     return ""
	case .Light:       return "I could do more" if kind == .Heavy else "Light stretch"
	case .Some_Effort: return "Hard, but clean" if kind == .Heavy else "Some effort"
	case .Too_Hard:    return "Too hard, or it hurt"
	}
	return ""
}

feel_suffix :: proc(feel: tr.Feel, kind: tr.Kind) -> string {
	switch feel {
	case .Unrated:     return ""
	case .Light:       return ", could do more" if kind == .Heavy else ", light stretch"
	case .Some_Effort: return ", hard but clean" if kind == .Heavy else ", some effort"
	case .Too_Hard:    return ", too hard"
	}
	return ""
}

advice :: proc(log: tr.Log) -> string {
	if log.kind == .Heavy {
		switch log.feel {
		case .Unrated:
		case .Light:
			percent := app.store.settings.heavy_percent
			for more in tr.HEAVY_PERCENTS {
				if more > percent {
					return fmt.tprintf("Go up to %d%% next time.", more)
				}
			}
			return "Test your max again soon. It has probably gone up."
		case .Some_Effort:
			return "That is the right load. Stay with it."
		case .Too_Hard:
			return "Go lighter next time. If a finger hurts, leave heavy hangs until it settles, and see a physio if it does not."
		}
		return ""
	}
	switch log.feel {
	case .Unrated:
	case .Light:
		return "That is the right load. Keep it there."
	case .Some_Effort:
		return "Take a little weight off next time. It should feel like a stretch you could repeat all day."
	case .Too_Hard:
		return "Go clearly lighter next time. If a finger hurts, skip sessions until it settles, and see a physio if it does not."
	}
	return ""
}

log_detail :: proc(l: tr.Log) -> string {
	if len(l.loads) > 0 {
		load := l.loads[0]
		#partial switch l.kind {
		case .Test:
			return fmt.tprintf("Max test: %s kg, %s", number(load.kg), edge_name(load.style, load.edge_mm))
		case .Heavy:
			return fmt.tprintf("Heavy: %d of %d holds at %s kg%s", l.holds, l.planned, number(load.kg), feel_suffix(l.feel, l.kind))
		}
	}
	text := fmt.tprintf("%d of %d holds%s", l.holds, l.planned, feel_suffix(l.feel, l.kind))
	if l.equipment == .Weights {
		for load in l.loads {
			if load.kg > 0 {
				text = fmt.tprintf("%s<br>%s: %s kg", text, edge_name(load.style, load.edge_mm), number(load.kg))
			}
		}
	}
	return text
}

clock :: proc(minute: int) -> string {
	return fmt.tprintf("%02d:%02d", minute / 60, minute % 60)
}

duration :: proc(seconds: f64) -> string {
	minutes := int(seconds / 60) + 1
	if minutes >= 60 {
		return fmt.tprintf("%d h %d min", minutes / 60, minutes % 60)
	}
	return fmt.tprintf("%d min", minutes)
}

day_name :: proc(day, today: int) -> string {
	@(static, rodata)
	months := [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	switch day {
	case today:
		return "Today"
	case today - 1:
		return "Yesterday"
	}
	date := tr.date_from_day(day)
	return fmt.tprintf("%d %s", date.day, months[date.month - 1])
}

// A finger from the side on the edge, and which fingers do the work.
draw_grip :: proc(style: tr.Style, mirrored: bool) {
	put(`<svg class="pose" viewBox="0 0 120 100" aria-hidden="true"><g%s>`, ` transform="translate(120 0) scale(-1 1)"` if mirrored else "")

	switch style {
	case .Pinch:
		put(`<path class="wood" d="M50 0h22v56q0 4-4 4H54q-4 0-4-4z"/>`)
	case .Sloper:
		put(`<path class="wood" d="M96 0h24v100H96z"/><path class="wood" d="M96 42a28 28 0 0 0-28 28 28 28 0 0 0 28 28z"/>`)
	case .Half_Crimp, .Full_Crimp, .Open_Hand, .Three_Finger_Drag, .Front_Two, .Middle_Two, .Back_Two:
		put(`<path class="wood" d="M92 0h28v100H92z"/><path class="wood" d="M64 44h30v16H68q-4 0-4-4z"/>`)
	}

	switch style {
	case .Half_Crimp:
		put(`<path class="finger" d="M84 37H67L44 33 39 64 33 100"/>`)
	case .Full_Crimp:
		put(`<path class="finger" d="M84 37 69 39 50 14 34 48 30 100"/><path class="finger thumb" d="M34 66 52 46 68 26"/>`)
	case .Open_Hand:
		put(`<path class="finger" d="M84 37H64L50 56 41 78 36 100"/>`)
	case .Three_Finger_Drag, .Front_Two, .Middle_Two, .Back_Two:
		put(`<path class="finger" d="M76 37 60 40 50 60 43 80 38 100"/>`)
	case .Pinch:
		put(`<path class="finger" d="M80 26 86 48 78 72 62 100"/><path class="finger" d="M42 30 36 50 46 74 62 100"/>`)
	case .Sloper:
		put(`<path class="finger" d="M92 35 74 41 60 54 45 74 36 100"/>`)
	}

	if style != .Pinch && style != .Sloper {
		heights := [tr.Finger]int{.Index = 22, .Middle = 27, .Ring = 24, .Little = 17}
		x := 60
		for finger in tr.Finger {
			h := heights[finger]
			put(`<rect class="%s" x="%d" y="%d" width="5" height="%d" rx="2.5"/>`, "on" if finger in tr.style_fingers[style] else "off", x, 95 - h, h)
			x += 7
		}
	}
	put(`</g></svg>`)
}
