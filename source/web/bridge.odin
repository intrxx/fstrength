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

	store_size :: proc() -> i32 ---
	store_read :: proc(into: []byte) ---
	store_write :: proc(data: []byte) -> bool ---

	unix_now :: proc() -> f64 ---
	utc_offset_min :: proc(unix: f64) -> i32 ---

	// Frames and the screen wake lock are only on while a session runs.
	set_running :: proc(on: bool) ---
	set_audio_mode :: proc(override_silent: bool) ---
	tone :: proc(hz, delay, seconds, volume: f64) ---
	say :: proc(text: string) ---
	hush :: proc() ---

	// True in Safari on an iPhone when the app is not on the Home Screen yet.
	should_install :: proc() -> bool ---
}
