package web

// Everything Odin cannot do from wasm by itself. Implemented in web/bridge.js.
foreign import browser "browser"

@(default_calling_convention = "contextless")
foreign browser {
	set_html :: proc(html: string) ---
	set_text :: proc(id, text: string) ---
	set_level :: proc(id: string, fraction: f64) ---
	set_screen :: proc(name: string) ---
	scroll_to_top :: proc() ---

	// Fetches the saved data and returns its size; store_read then copies it.
	store_load :: proc() -> i32 ---
	store_read :: proc(into: []byte) ---
	store_write :: proc(data: []byte) -> bool ---
	// True when another tab has saved since the last load or write.
	store_changed :: proc() -> bool ---
	// Keeps a copy of data this version cannot read.
	store_set_aside :: proc() -> bool ---

	unix_now :: proc() -> f64 ---
	utc_offset_min :: proc(unix: f64) -> i32 ---

	// Frames and the screen wake lock are only on while a session runs.
	set_running :: proc(on: bool) ---
	claim_audio :: proc(override_silent: bool) ---
	// Lets other apps have the speaker again.
	release_audio :: proc(delay: f64) ---
	tone :: proc(hz, delay, seconds, volume: f64) ---
	say :: proc(text: string) ---
	hush :: proc() ---

	// True in Safari on an iPhone when the app is not on the Home Screen yet.
	should_install :: proc() -> bool ---
}
