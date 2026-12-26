"use strict";
// Gives the Odin module what wasm cannot reach: the page, storage, sound, the
// wake lock and frames. All decisions are made in Odin (source/web).
(() => {
	const STORE_KEY = "fstrength.v1";
	const THEME = { hold: "#ff6f4e" };
	const root = document.documentElement;
	const app = document.getElementById("app");
	const byId = (id) => document.getElementById(id);

	const wasm = new odin.WasmMemoryInterface();
	wasm.setIntSize(4);
	const str = (ptr, len) => wasm.loadString(ptr, len);
	let odinApp = null;

	// ---- Storage
	let stored = new Uint8Array();
	try {
		stored = new TextEncoder().encode(localStorage.getItem(STORE_KEY) || "");
	} catch {}

	// ---- Sound
	let audio = null;
	function audioContext() {
		if (!audio) {
			const Context = window.AudioContext || window.webkitAudioContext;
			if (!Context) return null;
			audio = new Context();
		}
		// iOS reports "interrupted" after a call or an app switch.
		if (audio.state !== "running") audio.resume().catch(() => {});
		return audio;
	}

	function tone(hz, delay, seconds, volume) {
		const ctx = audioContext();
		if (!ctx) return;
		const from = ctx.currentTime + delay;
		const osc = ctx.createOscillator();
		const gain = ctx.createGain();
		osc.type = "triangle";
		osc.frequency.value = hz;
		gain.gain.setValueAtTime(0, from);
		gain.gain.linearRampToValueAtTime(volume, from + 0.01);
		gain.gain.setValueAtTime(volume, from + seconds - 0.03);
		gain.gain.linearRampToValueAtTime(0, from + seconds);
		osc.connect(gain).connect(ctx.destination);
		osc.start(from);
		osc.stop(from + seconds);
	}

	function say(text) {
		if (!window.speechSynthesis) return;
		speechSynthesis.cancel();
		const words = new SpeechSynthesisUtterance(text);
		words.lang = "en-US";
		speechSynthesis.speak(words);
	}

	// ---- Frames and wake lock
	let running = false;
	let frame = 0;
	let wakeLock = null;

	function onFrame() {
		if (!running) return;
		frame = requestAnimationFrame(onFrame);
		odinApp.on_frame(Date.now() / 1000);
	}

	async function holdScreenAwake() {
		try {
			const lock = await navigator.wakeLock.request("screen");
			if (!running || wakeLock) return lock.release();
			wakeLock = lock;
			lock.addEventListener("release", () => { if (wakeLock === lock) wakeLock = null; });
			odinApp.on_wake_lock(1);
		} catch {
			if (running) odinApp.on_wake_lock(0);
		}
	}

	function setRunning(on) {
		on = !!on;
		if (on === running) return;
		running = on;
		if (on) {
			frame = requestAnimationFrame(onFrame);
			holdScreenAwake();
		} else {
			cancelAnimationFrame(frame);
			wakeLock?.release().catch(() => {});
			wakeLock = null;
		}
	}

	// ---- Page
	// Redrawing replaces the buttons, so put keyboard and VoiceOver focus back.
	function setHtml(ptr, len) {
		const old = document.activeElement;
		let again = "";
		if (old && app.contains(old)) {
			if (old.id) again = "#" + old.id;
			else if (old.dataset.a) {
				again = `[data-a="${old.dataset.a}"]`;
				if (old.dataset.n) again += `[data-n="${old.dataset.n}"]`;
				if (old.ariaLabel) again += `[aria-label="${CSS.escape(old.ariaLabel)}"]`;
				else if (old.dataset.v) again += `[data-v="${old.dataset.v}"]`;
			}
		}
		app.innerHTML = str(ptr, len);
		if (again) app.querySelector(again)?.focus({ preventScroll: true });
	}

	const standalone = navigator.standalone === true || matchMedia("(display-mode: standalone)").matches;
	const iPhone = /iPhone|iPad|iPod/.test(navigator.userAgent);

	const browser = {
		set_html: setHtml,
		set_text: (id, idLen, text, textLen) => {
			const el = byId(str(id, idLen));
			if (el) el.textContent = str(text, textLen);
		},
		set_level: (id, idLen, fraction) => {
			const el = byId(str(id, idLen));
			if (el) el.style.transform = `scaleY(${fraction})`;
		},
		set_screen: (ptr, len) => {
			const name = str(ptr, len);
			root.dataset.screen = name;
			document.querySelector("meta[name=theme-color]").content = THEME[name] || "#26132f";
		},
		scroll_to_top: () => window.scrollTo(0, 0),

		store_size: () => stored.length,
		store_read: (ptr, len) => wasm.loadBytes(ptr, len).set(stored.subarray(0, len)),
		store_write: (ptr, len) => {
			try {
				localStorage.setItem(STORE_KEY, str(ptr, len));
				return 1;
			} catch {
				return 0;
			}
		},

		unix_now: () => Date.now() / 1000,
		utc_offset_min: (unix) => -new Date(unix * 1000).getTimezoneOffset(),

		set_running: setRunning,
		set_audio_mode: (override) => {
			// "playback" ignores the silent switch; "ambient" mixes with music.
			if (navigator.audioSession) navigator.audioSession.type = override ? "playback" : "ambient";
		},
		tone,
		say: (ptr, len) => say(str(ptr, len)),
		hush: () => window.speechSynthesis?.cancel(),
		should_install: () => iPhone && !standalone ? 1 : 0,
	};

	app.addEventListener("click", (event) => {
		const el = event.target.closest("[data-a]");
		if (el) odinApp?.on_action(+el.dataset.a, +(el.dataset.n || 0), +(el.dataset.v || 0));
	});
	app.addEventListener("change", (event) => {
		const el = event.target.closest("[data-c]");
		if (el) odinApp?.on_action(+el.dataset.c, +el.dataset.n, Math.round(+el.value) || 0);
	});
	app.addEventListener("keydown", (event) => {
		if (event.key === "Enter" && event.target.matches("input")) event.target.blur();
	});
	document.addEventListener("visibilitychange", () => {
		if (document.hidden) odinApp?.on_hidden();
		else odinApp?.on_idle();
	});
	window.addEventListener("pagehide", () => odinApp?.on_hidden());
	setInterval(() => odinApp?.on_idle(), 5000);

	(async () => {
		// Not odin.runWasm: that shuts the module down unless it draws nonstop.
		const imports = { ...odin.setupDefaultImports(wasm, null, null), browser };
		const file = await fetch("fstrength.wasm");
		if (!file.ok) throw new Error(`fstrength.wasm: ${file.status}`);
		const { instance } = await WebAssembly.instantiate(await file.arrayBuffer(), imports);
		wasm.setExports(instance.exports);
		wasm.setMemory(instance.exports.memory);
		instance.exports._start();
		odinApp = instance.exports;
	})().catch((error) => {
		console.error(error);
		app.innerHTML = `<header><h1>fstrength</h1></header><p class="note">The app could not start. Close it and open it again.</p>`;
	});

	navigator.storage?.persist?.().catch(() => {});
	navigator.serviceWorker?.register("sw.js").catch((error) => console.warn("No offline mode:", error));
})();
