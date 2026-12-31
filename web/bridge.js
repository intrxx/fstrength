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
	const ASIDE_KEY = "fstrength.unreadable.";
	let known = null; // the saved text as this tab last read or wrote it
	let stored = new Uint8Array();
	function storedText() {
		try {
			return localStorage.getItem(STORE_KEY);
		} catch {
			return null;
		}
	}

	function setAside() {
		try {
			for (const key of Object.keys(localStorage)) {
				if (key.startsWith(ASIDE_KEY) && localStorage.getItem(key) === known) return 1;
			}
			localStorage.setItem(ASIDE_KEY + Date.now(), known);
			return 1;
		} catch {
			return 0;
		}
	}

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

	// While the page holds the speaker, iOS keeps other apps' music paused.
	let releaseTimer = 0;
	function claimAudio(override) {
		clearTimeout(releaseTimer);
		// "playback" ignores the silent switch; "ambient" mixes with music.
		if (navigator.audioSession) navigator.audioSession.type = override ? "playback" : "ambient";
	}

	function releaseAudio(delay) {
		clearTimeout(releaseTimer);
		const release = () => {
			audio?.suspend().catch(() => {});
			if (navigator.audioSession) navigator.audioSession.type = "auto";
		};
		if (delay > 0) releaseTimer = setTimeout(release, delay * 1000);
		else release();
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
	// Finds the same control again after a redraw has replaced it.
	function selectorFor(el) {
		if (el.id) return "#" + el.id;
		if (!el.dataset.a) return "";
		let selector = `[data-a="${el.dataset.a}"]`;
		if (el.dataset.n) selector += `[data-n="${el.dataset.n}"]`;
		if (el.ariaLabel) selector += `[aria-label="${CSS.escape(el.ariaLabel)}"]`;
		else if (el.dataset.v) selector += `[data-v="${el.dataset.v}"]`;
		return selector;
	}

	// Redrawing replaces everything, so put back what the person was doing:
	// focus (also VoiceOver's), a half-typed number and opened lists.
	let redrawing = false;
	function setHtml(ptr, len) {
		const old = document.activeElement;
		const again = old && app.contains(old) ? selectorFor(old) : "";
		const typed = isDirty(old) ? old.value : null;
		const opened = [...app.querySelectorAll("details[open][id]")].map((el) => el.id);
		redrawing = true;
		app.innerHTML = str(ptr, len);
		redrawing = false;
		for (const id of opened) byId(id)?.setAttribute("open", "");
		const el = again && app.querySelector(again);
		if (!el) return;
		el.focus({ preventScroll: true });
		if (typed !== null) el.value = typed;
	}

	const isDirty = (el) => !!el?.dataset?.c && el.value !== el.defaultValue;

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

		store_load: () => {
			known = storedText();
			stored = new TextEncoder().encode(known || "");
			return stored.length;
		},
		store_changed: () => storedText() !== known ? 1 : 0,
		store_set_aside: setAside,
		store_read: (ptr, len) => wasm.loadBytes(ptr, len).set(stored.subarray(0, len)),
		store_write: (ptr, len) => {
			try {
				const text = str(ptr, len);
				localStorage.setItem(STORE_KEY, text);
				known = text;
				return 1;
			} catch {
				return 0;
			}
		},

		unix_now: () => Date.now() / 1000,
		utc_offset_min: (unix) => -new Date(unix * 1000).getTimezoneOffset(),

		set_running: setRunning,
		claim_audio: claimAudio,
		release_audio: releaseAudio,
		tone,
		say: (ptr, len) => say(str(ptr, len)),
		hush: () => window.speechSynthesis?.cancel(),
		should_install: () => iPhone && !standalone ? 1 : 0,
	};

	// Pressing a button first commits the number being typed, which redraws the
	// page. Doing that mid-press would remove the button before its click, so
	// the number waits here until the click arrives or the press is over.
	let pressing = false;
	let typedInput = null;
	const commitSoon = (ms) => setTimeout(() => { if (!pressing) commitTyped(); }, ms);
	function commitTyped() {
		const el = typedInput;
		typedInput = null;
		if (!el) return;
		el.defaultValue = el.value;
		odinApp?.on_action(+el.dataset.c, +el.dataset.n, parseFloat(el.value.replace(",", ".")) || 0);
	}

	window.addEventListener("mousedown", () => { pressing = true; }, true);
	window.addEventListener("mouseup", () => {
		pressing = false;
		commitSoon(50);
	}, true);
	app.addEventListener("change", (event) => {
		if (redrawing || !event.target.dataset.c) return;
		typedInput = event.target;
		commitSoon(0);
	});
	app.addEventListener("click", (event) => {
		let el = event.target.closest("[data-a]");
		// iOS can keep the keyboard open, and then there was no change event.
		if (isDirty(document.activeElement)) typedInput = document.activeElement;
		if (el && typedInput) {
			const selector = selectorFor(el);
			commitTyped();
			el = app.querySelector(selector);
		}
		if (el) odinApp?.on_action(+el.dataset.a, +(el.dataset.n || 0), +(el.dataset.v || 0));
	});
	app.addEventListener("keydown", (event) => {
		if (event.key === "Enter" && event.target.matches("input")) event.target.blur();
		const by = { ArrowUp: -1, ArrowDown: 1 }[event.key];
		if (by && event.target.matches("[data-m]")) {
			event.preventDefault();
			moveTo(event.target, +event.target.dataset.n + by);
		}
	});

	// ---- Dragging
	// A handle carries its action in data-m and drags the list item it is in.
	// Meanwhile the other items only slide aside; on release Odin moves the
	// entry and draws the list in its new order.
	const EDGE = 80; // dragging this close to the screen's edge scrolls the page
	let drag = null;

	function moveTo(handle, to) {
		odinApp?.on_action(+handle.dataset.m, +handle.dataset.n, to);
		byId("move" + to)?.focus({ preventScroll: true });
	}

	function startDrag(handle, event) {
		// Folding the item can hide the number being typed, so note it first. It
		// waits for the release, like during any other press.
		if (isDirty(document.activeElement)) typedInput = document.activeElement;
		pressing = true;
		const item = handle.closest("li");
		const list = item.parentElement;
		item.classList.add("lifted");
		const items = [...list.children];
		const from = items.indexOf(item);
		const listTop = list.getBoundingClientRect().top;
		const boxes = items.map((el) => {
			const { top, height } = el.getBoundingClientRect();
			return { top: top - listTop, height };
		});
		const y = event.clientY;
		drag = { pointer: event.pointerId, handle, item, list, items, boxes, from, to: from, startY: y, y, grab: y - listTop - boxes[from].top };
		handle.setPointerCapture(event.pointerId);
		requestAnimationFrame(scrollAlong);
	}

	function placeDragged() {
		const { list, items, boxes, from, y, grab } = drag;
		const { top, height } = boxes[from];
		const listBox = list.getBoundingClientRect();
		const at = Math.max(0, Math.min(y - listBox.top - grab, listBox.height - height));
		// It takes the place of every item whose middle it has covered.
		const covered = (box, i) => {
			const middle = box.top + box.height / 2;
			return i < from ? at < middle : i > from ? at + height > middle : true;
		};
		const passed = boxes.map(covered);
		const to = at < top ? passed.indexOf(true) : passed.lastIndexOf(true);
		items.forEach((el, i) => {
			const shift = i === from ? at - top : passed[i] ? Math.sign(from - i) * height : 0;
			el.style.transform = shift ? `translateY(${shift}px)` : "";
		});
		drag.to = to;
	}

	function scrollAlong() {
		if (!drag) return;
		// A change in another tab can redraw the page in the middle of a drag.
		if (!drag.handle.isConnected) return endDrag(false);
		requestAnimationFrame(scrollAlong);
		const { list, startY, y } = drag;
		const { top, bottom } = list.getBoundingClientRect();
		const low = innerHeight - EDGE;
		const up = y < EDGE && y < startY - 8 && top < EDGE;
		const down = y > low && y > startY + 8 && bottom > low;
		if (!up && !down) return;
		window.scrollBy(0, up ? -8 : 8);
		placeDragged();
	}

	function endDrag(drop) {
		const { handle, item, items, from, to } = drag;
		const moved = drop && to !== from && handle.isConnected;
		drag = null;
		pressing = false;
		item.classList.remove("lifted");
		for (const el of items) el.style.transform = "";
		commitTyped();
		if (moved) moveTo(handle, to);
	}

	app.addEventListener("pointerdown", (event) => {
		const handle = event.target.closest("[data-m]");
		if (handle && !drag && event.isPrimary && event.button === 0) startDrag(handle, event);
	});
	window.addEventListener("pointermove", (event) => {
		if (event.pointerId !== drag?.pointer) return;
		drag.y = event.clientY;
		placeDragged();
	});
	window.addEventListener("pointerup", (event) => { if (event.pointerId === drag?.pointer) endDrag(true); });
	window.addEventListener("pointercancel", (event) => { if (event.pointerId === drag?.pointer) endDrag(false); });

	document.addEventListener("visibilitychange", () => {
		if (document.hidden) {
			commitTyped();
			odinApp?.on_hidden();
		} else {
			odinApp?.on_idle();
			odinApp?.on_shown();
		}
	});
	window.addEventListener("pagehide", () => odinApp?.on_hidden());
	window.addEventListener("storage", () => odinApp?.on_idle());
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
		if (!document.hidden) odinApp.on_shown();
	})().catch((error) => {
		console.error(error);
		app.innerHTML = `<header><h1>fstrength</h1></header><p class="note">The app could not start. Close it and open it again.</p>`;
	});

	navigator.storage?.persist?.().catch(() => {});
	navigator.serviceWorker?.register("sw.js").catch((error) => console.warn("No offline mode:", error));
})();
