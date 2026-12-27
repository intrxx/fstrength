package web

import "core:fmt"
import "core:strings"

import tr "../training"

// Heavy hangs and the max test.

// ---- Home

view_strength :: proc(logs: []tr.Log, today: int) {
	s := app.store.settings
	at, ok := tr.strong_grip(app.store.grips[:])
	if !ok {
		return
	}
	grip := app.store.grips[at]
	hands := tr.strong_hands(s)
	limit := tr.max_kg(grip, hands)

	put(`<section><h2>Max strength</h2>`)
	defer put(`</section>`)
	if limit <= 0 {
		put(`<p>Find out how much your fingers can hold. The test sets your loads and shows your progress over the months.</p>`)
		put(`%s`, button(.Go_Test, "Test your max", "wide"))
		return
	}

	put(`<p class="max"><b>%s&nbsp;kg</b><span>%s%s</span></p>`, number(limit), grip_and_hands(grip, hands), of_bodyweight(limit, s.bodyweight_kg))
	view_max_chart(logs, grip, hands, today)

	now := unix_now()
	left := tr.strong_recovery_left(logs, now)
	put(`<div class="pair"><button data-a="%d">Heavy hangs<small>%s</small></button>`, int(Action.Go_Heavy),
		fmt.tprintf("Ready %s", moment(now + left, now)) if left > 0 else "Ready")
	put(`<button data-a="%d">Test your max<small>Every 4 to 8 weeks</small></button></div>`, int(Action.Go_Test))
}

// Shown from the second test on; one dot says nothing the number does not.
view_max_chart :: proc(logs: []tr.Log, grip: tr.Grip, hands: tr.Hands, today: int) {
	points := tr.max_history(logs, grip, app.store.settings.equipment, hands, context.temp_allocator)
	if len(points) < 2 {
		return
	}
	first, last := points[0], points[len(points) - 1]
	lo, hi := first.kg, first.kg
	for p in points {
		lo, hi = min(lo, p.kg), max(hi, p.kg)
	}
	// A change of half a kilo should not look like a cliff.
	MIN_RANGE_KG :: 10
	if hi - lo < MIN_RANGE_KG {
		middle := (lo + hi) / 2
		lo, hi = middle - MIN_RANGE_KG / 2.0, middle + MIN_RANGE_KG / 2.0
	}

	put(`<div class="line" role="img" aria-label="%d max tests, from %s kg to %s kg"><svg viewBox="0 0 100 100" preserveAspectRatio="none"><polyline points="`, len(points), number(first.kg), number(last.kg))
	for p in points {
		put(`%.2f,%.2f `, (p.started - first.started) / (last.started - first.started) * 100, (hi - p.kg) / (hi - lo) * 100)
	}
	put(`"/></svg>`)
	for p in points {
		put(`<i style="left:%.2f%%;bottom:%.2f%%"></i>`, (p.started - first.started) / (last.started - first.started) * 100, (p.kg - lo) / (hi - lo) * 100)
	}
	put(`</div><p class="ends"><span>%s: %s kg</span><span>%s: %s kg</span></p>`, day_name(first.day, today), number(first.kg), day_name(last.day, today), number(last.kg))
}

// ---- Before a heavy session

view_heavy :: proc() {
	s := app.store.settings
	put(`<header><h1>Heavy hangs</h1>%s</header>`, button(.Go_Home, "Back", "quiet"))
	at, ok := tr.strong_grip(app.store.grips[:])
	if !ok {
		view_no_strong_grip()
		return
	}
	grip := app.store.grips[at]
	hands := tr.strong_hands(s)
	limit := tr.max_kg(grip, hands)
	readiness := tr.heavy_readiness(app.store.grips[:], s.bodyweight_kg)
	kg, known := tr.heavy_kg(grip, s, s.heavy_percent)

	put(`<section class="hero">`)
	switch {
	case limit <= 0:
		put(`<p class="big">No max yet</p><p>Heavy hangs are a share of the most you can hold with this grip, so test that first.</p>`)
		put(`%s</section>`, button(.Go_Test, "Test your max", "start"))
	case s.bodyweight_kg <= 0:
		put(`<p class="big">One thing first</p><p>Enter your bodyweight below. It shows whether your fingers are ready for this.</p></section>`)
	case readiness < 1:
		put(`<p class="big">Not yet</p>`)
		put(`<p>Heavy hangs open up when you can hold your bodyweight for %d seconds on an edge of %d mm or less, or half of it with one hand. `, tr.TEST_HOLD_S, tr.READY_EDGE_MM)
		if readiness > 0 {
			put(`You are at %d%%. `, int(readiness * 100))
		} else {
			put(`You have no max on such an edge yet. `)
		}
		put(`Until then, no-hangs and climbing are the safer way to get there.</p></section>`)
	case known:
		now := unix_now()
		left := tr.strong_recovery_left(app.store.logs[:], now)
		put(`<p class="big">%s</p>`, load_text(kg, s))
		put(`<p>%d%% of your max of %s&nbsp;kg. %s.</p>`, s.heavy_percent, number(limit), grip_and_hands(grip, hands))
		if left > 0 {
			put(`<p class="note">Your fingers are still recovering. They are ready for this %s.</p>`, moment(now + left, now))
		}
		put(`<button class="start%s" data-a="%d">%s<small>%d holds of %d s%s, 2 min rest, about %d min</small></button></section>`,
			" soft" if left > 0 else "", int(Action.Start_Heavy), "Start anyway" if left > 0 else "Start",
			tr.HEAVY_ROUNDS, tr.HEAVY_HOLD_S, "" if hands == .Both else " per hand",
			(tr.HEAVY_ROUNDS * (tr.HEAVY_HOLD_S + tr.HEAVY_REST_S) - tr.HEAVY_REST_S + 30) / 60)
	}

	if known && readiness >= 1 {
		put(`<section><h2>Before you start</h2><p>Warm up for 10 to 15 minutes, until hard moves feel normal. Leave it for today if a finger hurts, and let go when your grip starts to open.</p>`)
		if kg < tr.own_weight(s) {
			put(`<p class="hint">Take weight off with a pulley and a counterweight.</p>`)
		}
		put(`</section>`)
	}
	put(`<section>`)
	if known && readiness >= 1 {
		put(`<div class="field"><span>Share of your max</span><div class="segments">`)
		for percent in tr.HEAVY_PERCENTS {
			segment(.Set_Heavy_Percent, percent, fmt.tprintf("%d%%", percent), s.heavy_percent == percent)
		}
		put(`</div></div>`)
	}
	view_strong_fields(at)
	put(`</section>`)
}

// The grip and the bodyweight, which heavy hangs and the test share.
view_strong_fields :: proc(at: int) {
	stepper(.Set_Bodyweight, 0, "Your weight", "kg", app.store.settings.bodyweight_kg, 0, tr.MAX_KG_MAX, 0.5, decimals = true)
	put(`<div class="field"><span>Grip</span></div><div class="styles">`)
	for g, i in app.store.grips {
		if tr.is_strong_style(g.style) {
			put(`<button data-a="%d" data-n="%d" aria-pressed="%v">%s</button>`, int(Action.Set_Strong_Grip), i, i == at, edge_name(g.style, g.edge_mm))
		}
	}
	put(`</div>`)
}

view_no_strong_grip :: proc() {
	put(`<p class="note">This needs a half crimp, an open hand or a three-finger drag. Full crimps and two-finger pockets are not safe to load this hard. Add a grip in Setup first.</p>`)
	put(`%s`, button(.Go_Setup, "Setup", "wide"))
}

// ---- The max test

view_test :: proc() {
	test := app.store.test
	s := app.store.settings
	hands := tr.strong_hands(s)

	if test.started <= 0 {
		view_test_start()
		return
	}
	put(`<header><h1>Max test</h1></header><section class="hero">`)
	now := unix_now()
	resting := rest_seconds(now)
	if test.asking {
		put(`<p class="big">Did you hold it?</p><p>%s, for the full %d seconds%s.</p></section>`, load_text(test.kg, s), tr.TEST_HOLD_S, "" if hands == .Both else " with each hand")
		put(`<section class="choices"><button data-a="%d" data-n="1">Yes</button><button data-a="%d" data-n="0">No</button></section>`, int(Action.Answer_Try), int(Action.Answer_Try))
		if resting > 0 {
			put(`<p class="hint">Rest: <span id="rest">%s</span></p>`, minutes_seconds(resting))
		}
		return
	}

	if resting > 0 {
		put(`<p class="big" id="rest" role="timer">%s</p><p>Rest before the next try.</p>`, minutes_seconds(resting))
	} else {
		put(`<p class="big">Ready</p><p>%s</p>`, "Rested. Start the next try when you are." if test.rested_from > 0 else "Start the first try when you are.")
	}
	put(`<button class="start%s" data-a="%d">%s<small>%s, %d s%s</small></button></section>`, " soft" if resting > 0 else "", int(Action.Start_Try),
		"Next try" if test.tries > 0 else "Start", load_text(test.kg, s), tr.TEST_HOLD_S, "" if hands == .Both else " per hand")

	put(`<section>`)
	view_try_weight()
	switch {
	case test.best > 0 && test.too_heavy > 0:
		put(`<p class="hint">You held %s&nbsp;kg and not %s&nbsp;kg. Try once more in between, or stop here.</p>`, number(test.best), number(test.too_heavy))
	case test.best > 0:
		put(`<p class="hint">You held %s&nbsp;kg. Go on until one is too heavy.</p>`, number(test.best))
	case test.too_heavy > 0:
		put(`<p class="hint">That was too heavy. Go lighter.</p>`)
	}
	put(`</section><section class="actions">`)
	if test.best > 0 {
		put(`%s`, button(.Finish_Test, fmt.tprintf("Finish with %s kg", number(test.best)), "wide"))
	} else {
		put(`%s`, button(.Finish_Test, "Stop the test", "quiet"))
	}
	put(`</section>`)
}

view_test_start :: proc() {
	s := app.store.settings
	put(`<header><h1>Max test</h1>%s</header>`, button(.Go_Home, "Back", "quiet"))
	at, ok := tr.strong_grip(app.store.grips[:])
	if !ok {
		view_no_strong_grip()
		return
	}
	grip := app.store.grips[at]
	hands := tr.strong_hands(s)

	put(`<section class="hero"><p>Find the most you can hold for %d seconds. Add a little weight each try and rest 2 minutes, until one is too heavy. That takes up to %d tries and about 15 minutes.</p>`, tr.TEST_HOLD_S, tr.TEST_TRIES)
	put(`<p class="note">Warm up for 10 to 15 minutes first, until hard moves feel normal. Leave it for today if a finger hurts.</p></section><section>`)
	view_strong_fields(at)
	if grip.edge_mm == 0 || grip.edge_mm > tr.READY_EDGE_MM {
		put(`<p class="hint">Best on an edge of %d mm: only %d mm or less can show that you are ready for heavy hangs.</p>`, tr.READY_EDGE_MM, tr.READY_EDGE_MM)
	}
	if app.store.test.kg <= 0 {
		put(`<p class="note">Enter your bodyweight to start.</p></section>`)
		return
	}
	view_try_weight()
	put(`<p class="hint">Start with a weight you are sure to hold.%s</p>`, " With one hand, a try counts when both hands hold it." if hands == .One_At_A_Time else "")

	now := unix_now()
	left := tr.strong_recovery_left(app.store.logs[:], now)
	if left > 0 {
		put(`<p class="note">Your fingers are still recovering, so the result may come out low. They are ready %s.</p>`, moment(now + left, now))
	}
	put(`<button class="start%s" data-a="%d">%s<small>First try: %s</small></button></section>`, " soft" if left > 0 else "", int(Action.Start_Try),
		"Start anyway" if left > 0 else "Start", load_text(app.store.test.kg, s))
}

// On a hangboard this is what goes on the harness, and below 0 what comes off.
view_try_weight :: proc() {
	s := app.store.settings
	hands := tr.strong_hands(s)
	own := tr.own_weight(s)
	lo, hi := tr.test_range(app.store.test)
	label := "Weight for this try"
	if s.equipment == .Hangboard {
		label = "Added weight"
	}
	stepper(.Set_Try, 0, label, "kg", app.store.test.kg - own, lo - own, hi - own, tr.test_step(hands) / 2, decimals = true, signed = true)
	if app.store.test.kg < own {
		put(`<p class="hint">Less than 0 means a pulley with a counterweight.</p>`)
	}
}

view_test_done :: proc(log: tr.Log, index: int) {
	s := app.store.settings
	load := log.loads[0]
	grip := tr.Grip{style = load.style, edge_mm = load.edge_mm}
	at := -1
	for g, i in app.store.grips {
		if g.style == load.style && g.edge_mm == load.edge_mm {
			grip, at = g, i
			break
		}
	}
	limit := tr.max_kg(grip, log.hands)
	is_max := at < 0 || limit == load.kg

	put(`<section class="hero"><p class="big">%s&nbsp;kg</p>`, number(load.kg))
	if is_max {
		put(`<p>Your max: %s%s.`, grip_and_hands(grip, log.hands), of_bodyweight(load.kg, log.bodyweight_kg))
		points := tr.max_history(app.store.logs[:], grip, log.equipment, log.hands, context.temp_allocator)
		#reverse for p in points {
			if p.started < log.started {
				change := load.kg - p.kg
				more := "the same as" if change == 0 else fmt.tprintf("%s kg %s than", number(abs(change)), "more" if change > 0 else "less")
				put(` That is %s on %s.`, more, day_name(p.day, log.day))
				break
			}
		}
		put(`</p>`)
	} else {
		put(`<p>You stopped before a weight was too heavy, so your max stays at %s&nbsp;kg.</p>`, number(limit))
	}
	put(`</section>`)
	view_max_chart(app.store.logs[:], grip, log.hands, log.day)

	if at >= 0 && is_max {
		put(`<section><h2>Your loads now</h2><ul class="loads">`)
		light := f64(int(load.kg * 0.4 * 2)) / 2
		switch {
		case s.equipment == .Weights:
			on := tr.weight_kg(grip, log.hands) == light
			put(`<li><span>No-hangs, 40%%<small>%s&nbsp;kg</small></span><button data-a="%d" data-n="%d" data-v="%s" aria-pressed="%v">%s</button></li>`,
				number(light), int(Action.Set_Weight), at, number(light), on, "In use" if on else "Use this")
		case s.hands == .Both:
			kg, _ := tr.target_kg(grip, .Both, s.load_percent)
			put(`<li><span>No-hangs, %d%%<small>About %.0f&nbsp;kg on your fingers</small></span></li>`, s.load_percent, kg)
		}
		if kg, ok := tr.heavy_kg(grip, s, s.heavy_percent); ok && tr.heavy_readiness(app.store.grips[:], s.bodyweight_kg) >= 1 {
			put(`<li><span>Heavy hangs, %d%%<small>%s</small></span></li>`, s.heavy_percent, load_text(kg, s))
		} else {
			put(`<li><span>Heavy hangs<small>Not yet: first hold your bodyweight on %d&nbsp;mm or less</small></span></li>`, tr.READY_EDGE_MM)
		}
		put(`</ul></section>`)
	}
	put(`<section class="actions">%s`, button(.Go_Home, "Done", "start"))
	put(`<button class="quiet" data-a="%d" data-n="%d">Delete this test</button></section>`, int(Action.Delete_Log), index)
}

// ---- Words

// What to hang from your harness or pin: "12.5 kg" with weights, "Add 12.5 kg"
// on a hangboard. Empty when nothing is set.
load_text :: proc(kg: f64, s: tr.Settings, spoken := false) -> string {
	if kg <= 0 {
		return ""
	}
	difference := kg - tr.own_weight(s)
	before := ""
	if s.equipment == .Hangboard {
		if abs(difference) < 0.01 {
			return "bodyweight only" if spoken else "Bodyweight only"
		}
		before = "Add " if difference > 0 else "Take off "
	}
	amount := number(abs(difference))
	if spoken {
		return fmt.tprintf("%s%s %s", strings.to_lower(before, context.temp_allocator), amount, "kilo" if amount == "1" else "kilos")
	}
	return fmt.tprintf("%s%s\u00a0kg", before, amount)
}

// The load for the session that is running. Empty when it goes by feel.
run_load :: proc(grip: tr.Grip, spoken := false) -> string {
	if app.run_kind == .No_Hang && app.run_settings.equipment == .Hangboard {
		return ""
	}
	return load_text(tr.weight_kg(grip, app.run_settings.hands), app.run_settings, spoken)
}

edge_name :: proc(style: tr.Style, edge_mm: int) -> string {
	return fmt.tprintf("%s, %d mm", tr.style_names[style], edge_mm) if edge_mm > 0 else tr.style_names[style]
}

grip_and_hands :: proc(grip: tr.Grip, hands: tr.Hands) -> string {
	return fmt.tprintf("%s, %s", edge_name(grip.style, grip.edge_mm), "both hands" if hands == .Both else "one hand")
}

of_bodyweight :: proc(kg, bodyweight_kg: f64) -> string {
	return fmt.tprintf(", %.0f%% of your bodyweight", kg / bodyweight_kg * 100) if bodyweight_kg > 0 else ""
}

minutes_seconds :: proc(seconds: int) -> string {
	return fmt.tprintf("%d:%02d", seconds / 60, seconds % 60)
}

// "today at 18:30", "tomorrow at 7:05", "29 Dec at 18:30"
moment :: proc(unix, now: f64) -> string {
	at := tr.local_time(unix, int(utc_offset_min(unix)))
	today := tr.local_time(now, int(utc_offset_min(now))).day
	day := day_name(at.day, today)
	switch at.day {
	case today:     day = "today"
	case today + 1: day = "tomorrow"
	}
	return fmt.tprintf("%s at %s", day, clock(at.second / 60))
}
