package training

// Six hours between sessions, two sessions a day.
RECOVERY_S       :: 6 * 60 * 60
SESSIONS_PER_DAY :: 2
DAY_S            :: 24 * 60 * 60

Feel :: enum {
	Unrated,
	Light,
	Some_Effort,
	Too_Hard,
}

// One grip as it was held in a session, kept with it so that changing a grip
// later does not rewrite the past.
Load :: struct {
	style:   Style,
	edge_mm: int,
	kg:      f64, // in total, 0 when it went by feel; for a test the heaviest held
	holds:   int,
}

Log :: struct {
	kind:    Kind,
	started: f64, // Unix seconds
	ended:   f64, // Unix seconds
	// Local calendar day and time when the session ended, fixed at that moment
	// so that travelling does not move old sessions to another day.
	day:     int, // days since 1970-01-01
	minute:  int, // minutes since midnight
	// In a test these count the tries that were held, and all of them.
	holds:   int,
	planned: int,
	feel:    Feel,

	// What it was done with. Sessions from before this was kept have no loads.
	equipment:     Equipment,
	hands:         Hands,
	bodyweight_kg: f64,
	loads:         [dynamic]Load,
	max_before:    f64, // for a test: the max it replaced, 0 when there was none
}

delete_log :: proc(log: Log) {
	delete(log.loads)
}

Local_Time :: struct {
	day:    int,
	second: int, // since midnight
}

// offset_min is minutes east of UTC.
local_time :: proc(unix: f64, offset_min: int) -> Local_Time {
	t := int(unix) + offset_min * 60
	day := t / DAY_S
	second := t % DAY_S
	if second < 0 {
		second += DAY_S
		day -= 1
	}
	return {day, second}
}

last_ended :: proc(logs: []Log) -> (ended: f64) {
	for l in logs {
		ended = max(ended, l.ended)
	}
	return
}

// Seconds until the tissue is ready to respond again; 0 when ready now.
recovery_left :: proc(logs: []Log, now: f64) -> f64 {
	ended := last_ended(logs)
	// A clock that was set back must not lock the timer for longer than 6 h.
	return clamp(ended + RECOVERY_S - now, 0, RECOVERY_S)
}

sessions_on :: proc(logs: []Log, day: int) -> (n: int) {
	for l in logs {
		n += 1 if l.day == day else 0
	}
	return
}

// Adds a log in time order and returns its place. A session can only be logged
// once: if it is already there, the entry with more holds stays. The list owns
// the log from here on.
add_log :: proc(logs: ^[dynamic]Log, log: Log) -> int {
	for l, i in logs {
		if l.started == log.started {
			if l.holds >= log.holds {
				delete_log(log)
				return i
			}
			delete_log(l)
			ordered_remove(logs, i)
			break
		}
	}
	at := len(logs)
	for at > 0 && logs[at - 1].ended > log.ended {
		at -= 1
	}
	inject_at(logs, at, log)
	return at
}

find_log :: proc(logs: []Log, started: f64) -> (index: int, ok: bool) {
	for l, i in logs {
		if l.started == started {
			return i, true
		}
	}
	return -1, false
}

Date :: struct {
	year, month, day: int,
}

// Days since 1970-01-01 to a calendar date (Howard Hinnant's civil_from_days).
date_from_day :: proc(day: int) -> Date {
	z := day + 719468
	era := (z if z >= 0 else z - 146096) / 146097
	doe := z - era * 146097
	yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	mp := (5 * doy + 2) / 153
	d := doy - (153 * mp + 2) / 5 + 1
	m := mp + 3 if mp < 10 else mp - 9
	y := yoe + era * 400 + (1 if m <= 2 else 0)
	return {y, m, d}
}
