// The web remote of Muskey. The Mac always plays: a song of Recents or a link is played there, and the song view shows
// the song that the Mac plays, with the HUD's key row, tempo and instruments, a transport, and the notes of the notes
// window. Output picks where it is heard: the Mac, or this phone, which then gets the Mac's output as a live stream
// played with Web Audio, so every change is heard on the phone as it is on the Mac.
/**
 * Text fields as Muskey wants them, in every part of the page. The browser adds no autocorrection, spell checking,
 * capitals, autofill or writing suggestions to them, since each one holds a name, a link or a search. The Artist
 * fields of the tag editor and of Downloads complete from the Mac's artists, as iTunes did and the Mac's tag editor
 * does: typing at the end fills in the rest of the first matching artist and selects it, typing on narrows it, Delete
 * takes it away, and Return or ⇥ keeps it.
 */
(() => {
    "use strict";

    // MARK: Quiet text fields

    const NOT_TEXT = new Set(["file", "password", "checkbox", "radio", "range", "hidden", "button", "submit", "reset", "color", "image"]);

    function quiet(element) {
        if (element.localName === "input" && NOT_TEXT.has(element.type)) return;
        element.setAttribute("autocomplete", "off");
        element.setAttribute("autocorrect", "off");
        element.setAttribute("autocapitalize", "off");
        element.setAttribute("spellcheck", "false");
        element.setAttribute("writingsuggestions", "false");
    }

    function quietAll(root) {
        if (root.matches?.("input, textarea")) quiet(root);
        root.querySelectorAll?.("input, textarea").forEach(quiet);
    }

    quietAll(document);
    // The fields that the page adds later, like the tag editor's.
    new MutationObserver((records) => {
        for (const record of records) for (const node of record.addedNodes) if (node.nodeType === Node.ELEMENT_NODE) quietAll(node);
    }).observe(document.documentElement, { childList: true, subtree: true });

    // MARK: Artist completion

    const ARTIST_FIELD = 'input[data-complete="artists"]';
    /** The Mac's artists, most songs first, as `GET /api/artists` sends them, with the text that each is compared by. */
    let artists = [];
    let artistsAt = 0;
    let loadingArtists = false;

    /** Names are compared without case, diacritics and full-width forms, as LibraryCompletion compares them. */
    const nameKey = (text) => text.normalize("NFKD").replace(/\p{M}/gu, "").toLowerCase().replace(/ß/g, "ss");

    /** Asks for the artists when an Artist field gets the focus, at most every few seconds, so a new one shows soon. */
    async function loadArtists() {
        if (loadingArtists || Date.now() - artistsAt < 5000) return;
        loadingArtists = true;
        try {
            const response = await fetch("/api/artists", { cache: "no-store" });
            if (response.ok) artists = (await response.json()).map((artist) => ({ name: artist.name, key: nameKey(artist.name) }));
        } catch {
            // Without the artists, the fields work as plain fields.
        } finally {
            artistsAt = Date.now();
            loadingArtists = false;
        }
    }

    const segmenter = globalThis.Intl?.Segmenter ? new Intl.Segmenter(undefined, { granularity: "grapheme" }) : null;
    /** The letters of a name with their accents, so a selection never splits them. */
    const letters = (text) => (segmenter ? [...segmenter.segment(text)].map((part) => part.segment) : Array.from(text));

    /** Where the typed text ends in `name`, in the units that a selection counts, or -1 when it ends inside a letter. */
    function typedEnd(typed, name) {
        const target = nameKey(typed);
        if (!target) return -1;
        let prefix = "";
        for (const letter of letters(name)) {
            prefix += letter;
            const key = nameKey(prefix);
            if (key === target) return prefix.length;
            if (!target.startsWith(key)) return -1;
        }
        return -1;
    }

    /** The typed letters, each in the spelling of the name's letter, unless it has a capital or an accent that the
     * name's letter lacks. Letters that don't pair up one to one take the name's spelling only when the whole text is
     * typed plainly, as LibraryCompletion does on the Mac and the iPhone. */
    function spelling(typed, named) {
        const typedLetters = letters(typed), namedLetters = letters(named);
        if (typedLetters.length !== namedLetters.length) return typed === nameKey(typed) ? named : typed;
        return typedLetters.map((letter, i) => (letter === namedLetters[i] || nameKey(letter) === letter ? namedLetters[i] : letter)).join("");
    }

    /** The whole name when the text already is one, or else the first artist that starts with the text. */
    function completeArtist(typed) {
        const target = nameKey(typed);
        if (!target.trim()) return null;
        const exact = artists.find((artist) => artist.key === target);
        if (exact) return exact.name;
        return artists.find((artist) => artist.key.startsWith(target) && typedEnd(typed, artist.name) >= 0)?.name ?? null;
    }

    document.addEventListener("focusin", (event) => {
        if (event.target.matches?.(ARTIST_FIELD)) loadArtists();
    });

    // Before the field's own listeners, so they read the completed name. The letters typed take the name's spelling
    // while the completion shows, except a letter with a capital or an accent that the name's letter lacks, so a name
    // can be typed again with other capitals or accents.
    document.addEventListener("input", (event) => {
        const input = event.target;
        if (!input.matches?.(ARTIST_FIELD)) return;
        const { shown, typed, raw } = input.dataset;
        delete input.dataset.shown;
        // The letters of an input method wait until one is picked.
        if (event.isComposing) return;
        if (event.inputType?.startsWith("delete")) {
            // Delete took the completion away, and with it the name's spelling of the letters typed before it.
            if (shown !== undefined && input.value === typed && raw !== typed) input.value = raw;
            return;
        }
        if (event.inputType !== "insertText" && event.inputType !== "insertFromPaste") return;
        const text = input.value;
        if (input.selectionStart !== text.length || input.selectionEnd !== text.length) return;
        const name = completeArtist(text);
        const end = name ? typedEnd(text, name) : -1;
        // A whole name has nothing to add, and stays as it was typed or pasted.
        if (end < 0 || end >= name.length) return;
        const start = spelling(text, name.slice(0, end));
        input.value = start + name.slice(end);
        input.setSelectionRange(start.length, input.value.length);
        Object.assign(input.dataset, { shown: input.value, typed: start, raw: text });
    }, true);
})();

(() => {
    "use strict";

    const $ = (id) => document.getElementById(id);
    const symbol = (name) => `url(/api/symbol/${name})`;
    const mod = (n, m) => ((n % m) + m) % m;

    // MARK: Scrolling titles

    /**
     * A title or an artist on one line that is too long for its place scrolls sideways, as on the iPhone, so that it
     * can be read whole. It rests at its start for a moment, then scrolls at a steady reading speed until a copy that
     * follows it reaches the start, and rests again. Only the song that plays scrolls: the Now playing row and the
     * names beside the record. The rows of a list end in an ellipsis, since many lines scrolling at once are hard to
     * look at. Each `.song-title` and `.song-artist` on one line outside a list row is watched, also when the page adds
     * it later, and checked again when its width changes. With reduced motion, nothing scrolls and the text is cut at
     * its end.
     */
    const MARQUEE_GAP = 40, MARQUEE_SPEED = 32, MARQUEE_REST = 2500, MARQUEE_FADE = 16;
    const marqueeChecks = new Set();
    let marqueeFrame = 0;
    const marqueeSizes = new ResizeObserver((entries) => entries.forEach((entry) => checkMarquee(entry.target)));
    /** The lines that are on screen. A line out of view, like a row further down a long list, rests until it comes
     * into view, so a list of long names doesn't scroll every row. */
    const marqueeShown = new WeakSet();
    const marqueeViews = new IntersectionObserver((entries) => {
        for (const entry of entries) {
            if (entry.isIntersecting) marqueeShown.add(entry.target);
            else marqueeShown.delete(entry.target);
        }
    });
    const isMarqueeLine = (element) => element instanceof HTMLElement && element.matches(".song-title, .song-artist")
        && !element.closest(".song-row:not(#now)");
    const marqueeLines = (root) => [...root.querySelectorAll(".song-title, .song-artist")].filter(isMarqueeLine);

    /** Sets the text of a line that may scroll, leaving it alone when it already shows that text, so that a state
     * that comes every second doesn't start its scroll over. */
    function setText(element, text) {
        if ((element.dataset.marquee ?? element.textContent) === text) return;
        element.textContent = text;
    }

    function checkMarquee(element) {
        marqueeChecks.add(element);
        marqueeFrame ||= requestAnimationFrame(() => {
            marqueeFrame = 0;
            const checks = [...marqueeChecks];
            marqueeChecks.clear();
            checks.forEach(drawMarquee);
        });
    }

    function drawMarquee(element) {
        const scroll = element.querySelector(":scope > .marquee-text");
        const text = scroll ? element.dataset.marquee : element.textContent;
        const natural = scroll ? scroll.firstElementChild.offsetWidth : element.scrollWidth;
        const box = element.clientWidth;
        const long = box > 0 && natural > box + 1 && getComputedStyle(element).whiteSpace === "nowrap"
            && !matchMedia("(prefers-reduced-motion: reduce)").matches;
        if (long === Boolean(scroll)) return;
        if (!long) {
            resetMarquee(element);
            element.textContent = text;
            return;
        }
        const copy = () => Object.assign(document.createElement("span"), { textContent: text });
        const moving = Object.assign(document.createElement("span"), { className: "marquee-text" });
        const second = copy();
        second.setAttribute("aria-hidden", "true");
        moving.append(copy(), second);
        element.dataset.marquee = text;
        element.classList.add("marquee");
        element.replaceChildren(moving);
        const length = moving.firstElementChild.offsetWidth + MARQUEE_GAP;
        scrollMarquee(element, moving, length);
    }

    /** Rests, scrolls one length, and starts again where the copy was, until the line goes away or gets another text.
     * Each scroll is one animation, so nothing is drawn while the line rests. The leading edge fades in as the text
     * leaves its start and goes away as the copy reaches it. */
    async function scrollMarquee(element, moving, length) {
        const token = (element.marqueeToken = {});
        const current = () => element.marqueeToken === token && moving.isConnected;
        const duration = (length / MARQUEE_SPEED) * 1000;
        const edge = Math.min(0.5, (MARQUEE_FADE / MARQUEE_SPEED) * 1000 / duration);
        while (current()) {
            await new Promise((resolve) => setTimeout(resolve, MARQUEE_REST));
            if (!current()) return;
            if (!marqueeShown.has(element)) continue;
            element.animate([
                { "--marquee-lead": 0, offset: 0 },
                { "--marquee-lead": 1, offset: edge },
                { "--marquee-lead": 1, offset: 1 - edge },
                { "--marquee-lead": 0, offset: 1 },
            ], { duration });
            const scroll = moving.animate([{ translate: "0px 0" }, { translate: `${-length}px 0` }], { duration });
            await scroll.finished.catch(() => {});
        }
    }

    /** A line that scrolled got a new text from the page: it starts again as a plain line. */
    function resetMarquee(element) {
        if (!element.dataset.marquee) return;
        delete element.dataset.marquee;
        element.classList.remove("marquee");
        element.marqueeToken = null;
        element.getAnimations().forEach((animation) => animation.cancel());
    }

    function watchMarquee(element) {
        marqueeSizes.observe(element);
        marqueeViews.observe(element);
        checkMarquee(element);
    }

    new MutationObserver((mutations) => {
        for (const mutation of mutations) {
            const target = mutation.target instanceof HTMLElement ? mutation.target : mutation.target.parentElement;
            const line = target?.closest(".song-title, .song-artist");
            // The page's own change, not the scroll that drawMarquee set up.
            if (line && isMarqueeLine(line) && !line.querySelector(":scope > .marquee-text")) {
                resetMarquee(line);
                watchMarquee(line);
            }
            for (const node of mutation.addedNodes) {
                if (!(node instanceof HTMLElement)) continue;
                if (isMarqueeLine(node)) watchMarquee(node);
                marqueeLines(node).forEach(watchMarquee);
            }
            // A list that is drawn again drops its old rows, which stop being watched.
            for (const node of mutation.removedNodes) {
                if (!(node instanceof HTMLElement) || node.isConnected) continue;
                const lines = [...node.querySelectorAll(".song-title, .song-artist")];
                if (isMarqueeLine(node)) lines.push(node);
                for (const line of lines) {
                    marqueeSizes.unobserve(line);
                    marqueeViews.unobserve(line);
                }
            }
        }
    }).observe(document.documentElement, { childList: true, subtree: true, characterData: true });
    marqueeLines(document).forEach(watchMarquee);

    // The stems in the order of the HUD, with its symbols, and the tone of each orb in OKLCH in dark and light mode, as
    // in the iPhone app and the Mac HUD. `label` goes under a circle, and `full` names the instrument everywhere else.
    const STEMS = [
        { name: "bass", label: "Bass", symbol: "hifispeaker.fill", dark: [0.515, 0.217, 42.7], light: [0.865, 0.1996, 42.7] },
        { name: "drums", label: "Drums", symbol: "metronome.fill", dark: [0.61, 0.126, 36], light: [0.96, 0.1159, 36] },
        { name: "guitar", label: "Guitar", symbol: "guitars.fill", dark: [0.49, 0.136, 119.2], light: [0.84, 0.1251, 119.2] },
        { name: "piano", label: "Piano", symbol: "pianokeys", dark: [0.415, 0.15, 275.2], light: [0.765, 0.138, 275.2] },
        { name: "vocals", label: "Vocals", symbol: "music.mic", dark: [0.68, 0.193, 7.5], light: [1, 0.1776, 7.5] },
        { name: "winds", label: "Winds", symbol: "wind", dark: [0.53, 0.152, 95.2], light: [0.88, 0.1398, 95.2] },
        { name: "other", label: "Other", symbol: "music.quarternote.3", dark: [0.56, 0.043, 7.5], light: [0.91, 0.0396, 7.5] },
    ].map((stem) => ({ full: stem.label, ...stem, hue: stem.dark[2] }));

    // The finer stems of the Mac's accurate separation, with the names, symbols and tones of the iPhone app: hues between
    // the ones above, close to the stem that each one splits. Under its circle, a guitar's symbol already says which
    // instrument it is.
    const FINER_STEMS = [
        { name: "acoustic guitar", label: "Acoustic", full: "Acoustic guitar", symbol: "guitars", dark: [0.52, 0.12, 140], light: [0.87, 0.11, 140] },
        { name: "electric guitar", label: "Electric", full: "Electric guitar", symbol: "guitars.fill", dark: [0.49, 0.136, 119.2], light: [0.84, 0.1251, 119.2] },
        { name: "keys", label: "Keys", symbol: "pianokeys.inverse", dark: [0.45, 0.13, 300], light: [0.8, 0.12, 300] },
        { name: "strings", label: "Strings", symbol: "tuningfork", dark: [0.52, 0.11, 65], light: [0.87, 0.1, 65] },
        { name: "mallets", label: "Mallets", symbol: "bell.fill", dark: [0.55, 0.1, 205], light: [0.9, 0.09, 205] },
        { name: "sitar", label: "Sitar", symbol: "music.note", dark: [0.52, 0.11, 165], light: [0.87, 0.1, 165] },
        { name: "effects", label: "Effects", symbol: "sparkles", dark: [0.5, 0.1, 245], light: [0.85, 0.09, 245] },
    ].map((stem) => ({ full: stem.label, ...stem, hue: stem.dark[2] }));
    const ALL_STEMS = [...STEMS, ...FINER_STEMS];
    const stemNamed = (name) => ALL_STEMS.find((stem) => stem.name === name);

    /** The accurate stems in the row's order, as in the iPhone app: each finer stem in the place of the live stem that it
     * splits, with Other last. */
    const ACCURATE_ORDER = ["bass", "drums", "acoustic guitar", "electric guitar", "piano", "vocals", "winds", "keys", "strings", "mallets", "sitar", "effects", "other"];

    /** The instruments of the row: the accurate stems that the Mac's HUD shows while the song plays from them, or the
     * live stems. */
    function shownStems() {
        const accurate = state?.stems;
        return Array.isArray(accurate) ? ACCURATE_ORDER.filter((name) => accurate.includes(name)).map(stemNamed) : STEMS;
    }

    /** The instruments that Transcribe writes as tab first, as `NotesView.preferred(for:)` picks the view on the Mac. */
    const TAB_STEMS = new Set(["bass", "guitar", "acoustic guitar", "electric guitar", "sitar"]);

    /// An OKLCH colour as sRGB, with each channel clipped as the iPhone app clips it, so the colours match the app on
    /// any screen. CSS's oklch() maps a vivid colour into the screen's wider gamut instead.
    function srgb(l, c, h, alpha = 1) {
        const a = c * Math.cos((h * Math.PI) / 180), b = c * Math.sin((h * Math.PI) / 180);
        const l_ = l + 0.3963377774 * a + 0.2158037573 * b, m_ = l - 0.1055613458 * a - 0.0638541728 * b, s_ = l - 0.0894841775 * a - 1.291485548 * b;
        const L = l_ * l_ * l_, M = m_ * m_ * m_, S = s_ * s_ * s_;
        const channels = [4.0767416621 * L - 3.3077115913 * M + 0.2309699292 * S, -1.2684380046 * L + 2.6097574011 * M - 0.3413193965 * S, -0.0041960863 * L - 0.7034186147 * M + 1.707614701 * S]
            .map((x) => { const v = Math.max(0, Math.min(1, x)); return Math.round(255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * Math.pow(v, 1 / 2.4) - 0.055)); });
        return `rgb(${channels.join(" ")} / ${alpha})`;
    }

    /// The volume ring: at 100% the palette's ring (lightness 0.67, chroma 0.1), towards a dim grey at 0% and towards
    /// white with no chroma at 150%. Light mode mirrors the lightness, so a louder ring gets darker there.
    function ringColor(stem, volume, dark) {
        const v = Math.min(1.5, Math.max(0, volume));
        const lightness = v <= 1 ? 0.45 + 0.22 * v : 0.67 + (0.33 * (v - 1)) / 0.5;
        const chroma = v <= 1 ? 0.05 + 0.05 * v : 0.1 * (1 - (v - 1) / 0.5);
        return srgb(dark ? lightness : 1.12 - lightness, chroma, stem.hue);
    }

    // MARK: Keys, as DetectedKey names and moves them

    const MAJOR = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"];
    const MINOR = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "G♯", "A", "B♭", "B"];
    const LETTERS = { C: 0, D: 2, E: 4, F: 5, G: 7, A: 9, B: 11 };

    function parseKey(code) {
        const match = /^([A-G])([#b♯♭]?)(m?)$/.exec(code || "");
        if (!match) return null;
        const accidental = match[2] === "#" || match[2] === "♯" ? 1 : match[2] ? -1 : 0;
        return { pitch: mod(LETTERS[match[1]] + accidental, 12), minor: match[3] === "m" };
    }
    const transpose = (key, by) => ({ pitch: mod(key.pitch + by, 12), minor: key.minor });
    const relativeOf = (key) => ({ pitch: mod(key.pitch + (key.minor ? 3 : 9), 12), minor: !key.minor });
    const tonic = (key) => (key.minor ? MINOR : MAJOR)[key.pitch];
    const ascii = (key) => tonic(key).replace("♯", "#").replace("♭", "b") + (key.minor ? "m" : "");
    /** A shift folded into the row's columns, from −6 to 5. */
    const fold = (shift) => mod(shift + 6, 12) - 6;
    /** Steps on the circle of fifths: 1 for a fourth or a fifth, 2 for a whole step. */
    const harmony = (semitones) => {
        const steps = mod(semitones * 7, 12);
        return Math.min(steps, 12 - steps);
    };
    const signed = (n) => (n > 0 ? `+${n}` : `${n}`);
    /** A shift as the HUD writes it, with a real minus sign. */
    const shown = (n) => (n < 0 ? `−${-n}` : signed(n));
    const clock = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, "0")}`;
    const heardOf = (key, by, other) => (other ? relativeOf(transpose(key, by)) : transpose(key, by));

    /** The tonic with its sharp or flat faded, and a small m for minor, as the HUD writes a key. */
    function keyName(key) {
        const span = document.createElement("span");
        span.className = "kn";
        for (const character of tonic(key)) {
            const part = document.createElement("span");
            if ("♯♭".includes(character)) part.className = "acc";
            part.textContent = character;
            span.append(part);
        }
        if (key.minor) {
            const m = document.createElement("span");
            m.className = "m";
            m.textContent = "m";
            span.append(m);
        }
        return span;
    }

    function pill(content, className = "") {
        const span = document.createElement("span");
        span.className = `pill ${className}`;
        span.append(content);
        return span;
    }

    function icon(name) {
        const span = document.createElement("span");
        span.className = "icon";
        span.style.setProperty("--symbol", symbol(name));
        return span;
    }

    /** A cover, or a note on a plain tile when the song has none or its picture doesn't load. */
    function cover(source, large = false) {
        const placeholder = () => {
            const tile = document.createElement("span");
            tile.className = `cover empty${large ? " large" : ""}`;
            tile.append(icon("music.note"));
            return tile;
        };
        if (!source) return placeholder();
        const image = document.createElement("img");
        image.className = `cover${large ? " large" : ""}`;
        image.alt = "";
        image.decoding = "async";
        image.onerror = () => image.replaceWith(placeholder());
        image.src = source;
        return image;
    }

    // MARK: Requests

    /** A line in Muskey's log on the Mac, for what goes wrong on the phone, where nobody can read the console. A failure
     * is logged as an error, which macOS keeps on disk; `level` is "info" or "debug" for anything else. */
    function report(message, level = "error") {
        fetch("/api/log", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ message: String(message), level }) }).catch(() => {});
    }
    addEventListener("error", (event) => report(`script error: ${event.message} at ${event.filename}:${event.lineno}`));
    // The page doesn't zoom (touch-action in the CSS), but Safari on iOS zooms on its own gesture events regardless.
    for (const type of ["gesturestart", "gesturechange"]) document.addEventListener(type, (event) => event.preventDefault(), { passive: false });
    addEventListener("unhandledrejection", (event) => report(`unhandled: ${event.reason?.message || event.reason}`));

    // MARK: Installed app

    // Installed from the Home Screen. `display-mode: standalone` is false inside an installed iOS app, so
    // navigator.standalone counts too, which only iOS sets.
    const standalone = navigator.standalone === true || matchMedia("(display-mode: standalone)").matches;
    if (standalone) document.documentElement.dataset.standalone = "";

    // WebKit doesn't set env(safe-area-inset-*) until the viewport geometry changes, so an installed app's cold launch
    // reads 0 and the transport slides under the home indicator. A probe measures them instead, and the CSS keeps
    // env() for every other browser.
    const measureInset = (side) => {
        const probe = document.createElement("div");
        probe.style.cssText = `position:fixed;top:0;left:0;visibility:hidden;pointer-events:none;width:0;height:env(safe-area-inset-${side}, 0px)`;
        document.body.append(probe);
        const value = probe.offsetHeight;
        probe.remove();
        return value;
    };
    const syncInsets = () => {
        const insets = { top: measureInset("top"), bottom: measureInset("bottom") };
        for (const [side, value] of Object.entries(insets)) document.documentElement.style.setProperty(`--safe-${side}`, `${value}px`);
        return insets;
    };
    // Flipping viewport-fit for a frame counts as the geometry change that WebKit waits for. Zero can also be the
    // truth (a phone without a notch), so it only nudges and measures again.
    if (Object.values(syncInsets()).every((value) => value === 0) && standalone) {
        const meta = document.querySelector('meta[name="viewport"]');
        const original = meta?.getAttribute("content") || "";
        if (original.includes("viewport-fit=cover")) {
            meta.setAttribute("content", original.replace("viewport-fit=cover", "viewport-fit=auto"));
            requestAnimationFrame(() => meta.setAttribute("content", original));
            setTimeout(syncInsets, 120);
            setTimeout(syncInsets, 600);
        }
    }
    addEventListener("orientationchange", () => setTimeout(syncInsets, 300));
    screen.orientation?.addEventListener("change", () => setTimeout(syncInsets, 300));
    // A cold launch can give the first reading before the app has its final size.
    addEventListener("resize", syncInsets);
    addEventListener("pageshow", syncInsets);

    // The offline page of the installed app needs HTTPS, which the Mac serves only on its Tailscale name.
    if (location.protocol === "https:" && "serviceWorker" in navigator) navigator.serviceWorker.register("/sw.js").catch(() => {});

    // The tests on a simulator open the page with ?testmute, which keeps the stream at zero volume, so that the Mac
    // running the simulator stays quiet. iOS decides whether the sound may start before the volume matters.
    const testMute = (() => {
        try {
            if (new URLSearchParams(location.search).has("testmute")) sessionStorage.setItem("testmute", "1");
            return sessionStorage.getItem("testmute") === "1";
        } catch {
            return false;
        }
    })();

    /** What a person reads when the Mac didn't answer a request in time, in place of the browser's own words for it
     * ("Load failed", "Failed to fetch", "The operation was aborted"). */
    const UNREACHABLE = "The Mac doesn't answer";

    /** An error from the Mac as the start of a sentence, keeping the names that are written in lowercase. */
    const capitalized = (text) => (/^(yt-dlp|ffmpeg|i[A-Z])/.test(text) ? text : text.charAt(0).toUpperCase() + text.slice(1));

    async function api(path, body, timeout = 10000) {
        let response;
        // A Mac that sleeps answers nothing, and the browser would wait a minute before it gives up.
        const gaveUp = new AbortController();
        const timer = setTimeout(() => gaveUp.abort(), timeout);
        try {
            response = await fetch(path, body === undefined ? { cache: "no-store", signal: gaveUp.signal } : {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify(body),
                signal: gaveUp.signal,
            });
        } catch (error) {
            if (!path.startsWith("/api/state") && !offlineSince) report(`${path} unreachable: ${error.message}`);
            throw new Error(UNREACHABLE);
        } finally {
            clearTimeout(timer);
        }
        if (!response.ok) {
            let text = (await response.text().catch(() => "")).trim();
            // A proxy in front of the Mac answers with a whole page, which can't show in an error line.
            if (!text || text.startsWith("<")) text = `The Mac answered ${response.status} ${response.statusText}`.trim();
            // The pairing link was reset on the Mac: the page that asks for the new one shows.
            if (response.status === 403 && text.includes("paired")) location.replace("/");
            report(`${path} answered ${response.status}: ${text}`);
            throw new Error(capitalized(text));
        }
        return response.status === 204 ? null : response.json();
    }

    /** Asks how a job goes until it is done, showing its progress in `button`, and gives its last answer. */
    async function follow(job, button) {
        const token = {};
        if (button) button.token = token;
        while (!job.done) {
            // A job stopped from the page draws no more progress on its button.
            if (button && button.token !== token) throw new Error("Stopped");
            if (button) progress(button, job.progress);
            await new Promise((resolve) => setTimeout(resolve, 400));
            if (button && button.token !== token) throw new Error("Stopped");
            job = await api(`/api/job/${job.job}`);
        }
        if (button && button.token !== token) throw new Error("Stopped");
        if (button) progress(button, null);
        if (job.error) {
            report(`job failed: ${job.error}`);
            throw new Error(capitalized(job.error));
        }
        return job;
    }

    /** The ✕ inside a control whose download runs on the Mac, which shows while the control works. A span rather than
     * a button, since the control is a button itself. */
    function addStop(control, label, onStop) {
        control.querySelector(":scope > .stop-download")?.remove();
        const stop = document.createElement("span");
        stop.className = "stop-download";
        stop.setAttribute("role", "button");
        stop.setAttribute("aria-label", label);
        stop.title = label;
        stop.append(icon("xmark"));
        stop.addEventListener("click", (event) => {
            event.preventDefault();
            event.stopPropagation();
            onStop();
        });
        control.append(stop);
        return stop;
    }

    /** The Stop pill of an album that downloads on the Mac, which opens the menu with Keep and Delete. */
    function addStopMenu(control, onOpen) {
        control.querySelector(":scope > .stop-download")?.remove();
        const stop = document.createElement("span");
        stop.className = "stop-download stop-menu";
        stop.setAttribute("role", "button");
        stop.setAttribute("aria-haspopup", "menu");
        stop.setAttribute("aria-label", "Stop adding the album");
        stop.append("Stop", icon("chevron.down"));
        stop.addEventListener("click", (event) => {
            event.preventDefault();
            event.stopPropagation();
            onOpen();
        });
        control.append(stop);
        return stop;
    }

    /** The ✕ of a song that downloads on the Mac: the Mac stops it and deletes what it downloaded, and the control
     * shows what it showed before. */
    function stopJob(control, job) {
        return addStop(control, "Stop the download", () => {
            control.token = {};
            progress(control, null);
            if (job?.job) api(`/api/cancel/${job.job}`, {}).catch(() => {});
        });
    }

    /** A job's progress as a fill inside the button that started it, or a moving shine while its share is unknown. */
    function progress(button, share) {
        button.classList.toggle("working", share !== null);
        button.classList.toggle("unknown", share === undefined);
        button.style.setProperty("--done", share == null ? "0%" : `${Math.round(share * 100)}%`);
    }

    /** A failed action: its button turns red and reads Retry, and the error shows under it. */
    function fail(button, line, error) {
        const label = button.querySelector(".label-text") || button;
        if (!button.dataset.label) button.dataset.label = label.textContent;
        label.textContent = "Retry";
        button.classList.add("failed");
        progress(button, null);
        if (line) {
            line.textContent = error.message;
            line.hidden = false;
        }
    }

    function clearFailures() {
        for (const button of document.querySelectorAll("button.failed")) {
            const label = button.querySelector(".label-text") || button;
            if (button.dataset.label) label.textContent = button.dataset.label;
            delete button.dataset.label;
            button.classList.remove("failed");
        }
        for (const line of document.querySelectorAll(".error-line")) {
            line.textContent = "";
            line.hidden = true;
        }
        // A Mac that doesn't answer still doesn't, whatever was tapped.
        if (offlineSince) showOffline();
    }

    // MARK: State

    let songs = [];
    let state = null;
    let stateAt = 0;
    /** The song view is open. */
    let open = false;
    let shift = 0;
    let relative = false;
    let speed = 1;
    let muted = new Set();
    /** The notes transcribed for the song that plays, by instrument and loop, which Transcribe opens instead of
     * transcribing them again, as on the iPhone. */
    const transcriptions = new Map();
    /** Lock Key, Lock Tempo and Lock Instruments on the Mac: the next songs get the key, the tempo or the instruments. */
    let keeps = { keepKey: false, keepTempo: false, keepInstruments: false };
    /** Lock tempo and Lock instruments, which are buttons of their own. Lock key is a hold on the key under the title. */
    const KEEPS = [["keep-tempo", "keepTempo"], ["keep-instruments", "keepInstruments"]];
    const keepsOf = (state) => ({ keepKey: Boolean(state?.keepKey), keepTempo: Boolean(state?.keepTempo), keepInstruments: Boolean(state?.keepInstruments) });
    let sheet = null;
    /** A change made here a moment ago, which the next answers about the Mac's state don't undo. */
    let touched = 0;
    let transportAt = 0;
    /** Play or pause tapped on the phone, which the page shows until the Mac reports the same, for at most 3 seconds. */
    let tapped = null;
    /** When play or pause was last tapped on the page. */
    let pageTapAt = -Infinity;

    const original = () => parseKey(state?.key);

    // MARK: Home

    /** Recents couldn't load the last time, and load again once the Mac answers. */
    let songsFailed = false;
    let songsAskedAt = -Infinity;

    async function loadSongs() {
        loadPresets();
        songsAskedAt = performance.now();
        try {
            songs = await api("/api/songs");
            songsFailed = false;
        } catch (error) {
            songsFailed = true;
            // The songs that were listed stay while the Mac is away.
            if (songs.length) return;
            return songsEmpty(error.message);
        }
        const list = $("songs");
        drawAnalyze();
        if (!songs.length) return songsEmpty("Play a song in Muskey to list it here");
        list.replaceChildren(...songs.map((item) => {
            const row = document.createElement("button");
            row.className = "row song-row";
            row.dataset.id = item.id;
            const texts = document.createElement("div");
            texts.className = "grow";
            const title = document.createElement("div");
            title.className = "song-title";
            title.textContent = item.title;
            const artist = document.createElement("div");
            artist.className = "song-artist";
            artist.textContent = item.artist || "";
            texts.append(title, artist);
            const pills = document.createElement("div");
            pills.className = "pills";
            drawSongKey(pills, item);
            const chevron = icon("chevron.right");
            chevron.classList.add("chevron");
            row.append(cover(item.cover ? `/api/cover/${item.id}?v=${tagVersion}` : null), texts, pills, openInButton({ kind: "song", id: item.id }), chevron);
            tagRow("songs", item, row, () => playSong(item, row));
            return row;
        }));
        restoreTagForm("songs");
    }

    // MARK: Presets

    /** The presets of the Mac's library, the newest first, as in the grid of the iPhone. The Mac lists none until enough
     * songs are measured, and the section hides then. They are made and changed on the Mac and the iPhone. */
    let presets = [];

    async function loadPresets() {
        let listed;
        try {
            listed = (await api("/api/presets/shown")).reverse();
        } catch {
            // The ones that were listed stay while the Mac is away.
            return;
        }
        if (JSON.stringify(listed) === JSON.stringify(presets)) return;
        presets = listed;
        $("presets-section").hidden = !presets.length;
        $("presets").replaceChildren(...presets.map((item) => {
            const tile = document.createElement("button");
            tile.className = "preset";
            const name = document.createElement("span");
            name.className = "preset-name";
            name.textContent = item.name;
            // Without the name on it, which stands under it here.
            tile.append(cover(`/api/presets/cover?${new URLSearchParams({ id: item.id, v: item.cover, plain: "1" })}`), name);
            tile.onclick = () => playPreset(item, tile);
            return tile;
        }));
        markPreset();
    }

    /** The preset that plays has its name in honey. */
    function markPreset() {
        [...$("presets").children].forEach((tile, index) => {
            if (state?.preset === presets[index].id) tile.setAttribute("aria-current", "true");
            else tile.removeAttribute("aria-current");
        });
    }

    /** A new queue of a preset plays on the Mac, and the song view opens on its first song. The preset that plays only
     * opens the song view. */
    async function playPreset(item, tile) {
        if (tile.classList.contains("starting")) return;
        if (state?.preset === item.id) {
            if (state.playing) preferPhone();
            return openSong();
        }
        preferPhone();
        clearFailures();
        const asked = ++songAsked;
        const before = state?.title;
        tile.classList.add("starting");
        try {
            await api("/api/presets/play", { id: item.id });
            // The Mac answers before the first song plays, and the song view would open on the song before it.
            for (const until = performance.now() + 3000; asked === songAsked && performance.now() < until;) {
                await refreshState();
                if (state?.preset === item.id && state.title !== before) break;
                await new Promise((resolve) => setTimeout(resolve, 200));
            }
            if (asked === songAsked) openSong();
        } catch (error) {
            $("presets-error").textContent = error.message;
            $("presets-error").hidden = false;
            setTimeout(() => { $("presets-error").hidden = true; }, 6000);
        } finally {
            tile.classList.remove("starting");
        }
    }

    // MARK: Tags

    /**
     * Editing the tags of the Mac's songs in Recent songs and in Files. Edit in the heading makes a tap pick rows instead
     * of playing them, and the fields open under the picked rows: title, artist, album and track for one song, and the
     * album-wide fields for several, where "Mixed" stands for values that differ. ✓ or Return saves, ✕ or Escape
     * closes the fields, Tab moves to the next field, and Undo or ⌘Z puts the last save back. A song that couldn't be
     * written shows why in a red pill on its row.
     */
    const tagLists = {
        songs: { list: () => $("songs"), edit: () => $("songs-edit"), undo: () => $("songs-undo") },
        files: { list: () => $("files-list"), edit: () => $("files-edit"), undo: () => $("files-undo") },
    };
    /** The list whose rows are picked: "songs", "files" or null. */
    let tagEditing = null;
    /** The picked songs by id, with their rows. */
    const tagPicked = new Map();
    /** The open fields: the element, the songs, the value that each field started with (null when mixed), a new cover. */
    let tagForm = null;
    /** Why the last save left a song alone, by the song's id. */
    const tagFailures = new Map();
    let tagCanUndo = false;
    let tagBusy = false;
    /** Goes up after each save and undo, so the covers of the rows are asked for again instead of read from the cache. */
    let tagVersion = 0;

    const tagSongFields = [["title", "Title"], ["artist", "Artist"], ["album", "Album"], ["track", "Track"]];
    const tagAlbumFields = [["album", "Album"], ["artist", "Artist"], ["year", "Year"]];
    /** The value of the Year picker's Mixed option, which is never written. */
    const TAG_MIXED = "mixed";

    /**
     * The first four-digit year in a date tag, which holds a year, a whole date like 2019-03-01 or 20190301 (as yt-dlp
     * writes the day a video was uploaded) or other text, as the Mac reads it: a run of exactly four digits that starts
     * with 1 or 2, or the first four of eight digits that read as a day. "" when the text has none.
     */
    function tagYear(text) {
        return /(?:^|\D)([12]\d{3})(?:(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01]))?(?!\d)/.exec(String(text ?? ""))?.[1] ?? "";
    }

    /** This year back to 1900, newest first, with `extra` years among them when they're outside. */
    function tagPickableYears(...extra) {
        const years = [];
        for (let year = Math.max(new Date().getFullYear(), 1900); year >= 1900; year -= 1) years.push(String(year));
        for (const year of extra) if (year && !years.includes(year)) years.push(year);
        return years.sort((a, b) => Number(b) - Number(a));
    }

    function tagValue(tags, key) {
        if (key === "track") return tags.track ? (tags.trackCount ? `${tags.track}/${tags.trackCount}` : String(tags.track)) : "";
        return tags[key] ?? "";
    }

    function setTagEditing(kind) {
        if (tagEditing !== kind) {
            closeTagForm();
            for (const row of tagPicked.values()) row.classList.remove("tag-picked");
            tagPicked.clear();
        }
        tagEditing = kind;
        for (const [name, list] of Object.entries(tagLists)) {
            const on = name === kind;
            list.edit().textContent = on ? "Done" : "Edit";
            list.edit().setAttribute("aria-label", on ? "Stop editing tags" : "Edit tags");
            list.list().classList.toggle("tag-editing", on);
        }
    }

    function drawTagUndo() {
        const titles = tagForm?.titleHistory?.length > 0;
        for (const list of Object.values(tagLists)) list.undo().hidden = !tagCanUndo && !titles;
    }

    for (const [name, list] of Object.entries(tagLists)) {
        list.edit().onclick = () => setTagEditing(tagEditing === name ? null : name);
        list.undo().onclick = () => undoTags();
    }

    /** A row of `kind` picks its song while its list is edited, and plays it otherwise. */
    function tagRow(kind, item, row, play) {
        row.dataset.tagId = item.id;
        row.onclick = (event) => {
            if (tagEditing !== kind) return play();
            // The cover of the one picked song picks a new cover.
            if (event.target.closest?.(".tag-cover-pick") && tagForm?.coverInput) return tagForm.coverInput.click();
            pickTagRow(item.id, row);
        };
        if (tagPicked.has(item.id) && tagEditing === kind) {
            tagPicked.set(item.id, row);
            row.classList.add("tag-picked");
            if (tagForm?.ids.length === 1 && tagForm.ids[0] === item.id) markTagCover(row);
        }
        const failure = tagFailures.get(item.id);
        if (failure) {
            row.classList.add("tag-failed");
            const holder = row.querySelector(".pills") ?? row.querySelector(".grow");
            holder?.append(pill(failure, "red"));
        }
    }

    function pickTagRow(id, row) {
        if (tagPicked.has(id)) {
            tagPicked.delete(id);
            row.classList.remove("tag-picked");
        } else {
            tagPicked.set(id, row);
            row.classList.add("tag-picked");
        }
        openTagForm();
    }

    /** After a list was drawn again, the fields go back under the picked rows, which are new elements. */
    function restoreTagForm(kind) {
        if (tagEditing !== kind || !tagForm) return;
        const rows = [...tagPicked.values()].filter((row) => row.isConnected);
        if (!rows.length) return closeTagForm();
        lastInOrder(rows).after(tagForm.element);
    }

    const lastInOrder = (rows) => rows.reduce((last, row) => (last.compareDocumentPosition(row) & Node.DOCUMENT_POSITION_FOLLOWING ? row : last));

    function closeTagForm() {
        tagForm?.element.remove();
        tagForm = null;
        unmarkTagCovers();
        drawTagUndo();
    }

    async function openTagForm() {
        const ids = [...tagPicked.keys()];
        const kept = tagForm && tagForm.ids.join() === ids.join();
        if (kept) return;
        closeTagForm();
        if (!ids.length) return;
        const form = document.createElement("div");
        form.className = "row tag-form";
        form.setAttribute("role", "group");
        form.setAttribute("aria-label", "Tags");
        const current = { element: form, ids, start: {}, cover: undefined };
        tagForm = current;
        lastInOrder([...tagPicked.values()]).after(form);
        let answer;
        try {
            answer = await api(`/api/tags?songs=${ids.map(encodeURIComponent).join(",")}`);
        } catch (error) {
            if (tagForm !== current) return;
            return drawTagError(error.message);
        }
        if (tagForm !== current) return;
        const songs = answer.songs.filter((song) => song.tags?.editable);
        for (const song of answer.songs) if (!song.tags?.editable) tagFailures.set(song.id, song.error ?? "Tags can't be read");
        if (!songs.length) return drawTagError(answer.songs[0]?.error ?? "Tags can't be read");
        current.ids = songs.map((song) => song.id);
        const fields = songs.length === 1 ? tagSongFields : tagAlbumFields;
        const parts = [];
        // Several songs of an artist's Singles or Live come from several singles, so a suggestion or a cover for the
        // first one would go into all of them.
        const shelved = songs.length > 1 && songs.every((song) => tagShelfName(song.tags.album ?? "") !== null);
        // One song's cover is the cover of its row, which picks a new one. Several songs, and a file's row that shows
        // no cover, have a tile above the fields.
        const row = songs.length === 1 ? tagPicked.get(songs[0].id) : null;
        current.coverOnRow = Boolean(row?.querySelector(":scope > .cover"));
        const head = document.createElement("div");
        head.className = "tag-head";
        // The songs that show the cover: all of the artist's Singles or Live, or the whole album.
        const covered = answer.shelf ?? (answer.album?.length > songs.length ? answer.album.filter((song) => song.tags) : songs);
        const tile = (shelved && !answer.shelf) || current.coverOnRow ? null : tagCover(current, covered.filter((song) => song.tags), answer);
        if (tile) head.append(tile);
        if (songs.length > 1) {
            const count = document.createElement("span");
            count.className = "tag-count";
            count.textContent = `${songs.length} songs`;
            head.append(count);
        }
        if (head.children.length) parts.push(head);
        const inAlbum = new Set(songs.map((song) => song.tags.album ?? ""));
        if (tile && (answer.shelf || (songs.length > 1 && inAlbum.size === 1 && !inAlbum.has("")))) {
            readAlbumCovers(current, tile, covered.filter((song) => song.tags));
        }
        const block = document.createElement("div");
        block.className = "tag-block";
        let albumRow = null;
        for (const [key, label] of fields) {
            // A year is compared by the year that its date tag starts with, so 2019 and 2019-03-01 aren't Mixed.
            const values = new Set(songs.map((song) => (key === "year" ? tagYear(song.tags.year) : tagValue(song.tags, key))));
            const start = values.size === 1 ? [...values][0] : null;
            current.start[key] = start;
            const field = key === "year" ? tagYearPicker(start, label) : tagInput(key, start, label);
            const line = tagFieldRow(current, field, label);
            if (key === "album") albumRow = line;
            block.append(line);
        }
        const only = songs.length === 1 ? songs[0] : null;
        if (albumRow) albumRow.append(...(answer.playlist ? [tagPlaylistMark()] : tagReleaseMenu(current, albumRow, songs, only)));
        if (only && (await canCleanTags()) && tagForm === current) {
            // A field that a wand changed shows its text from before under it, with an arrow in the wand's place that
            // puts it back, until the form is saved or closed.
            current.originals = {};
            const input = (name) => block.querySelector(`input.tag-field[name="${name}"]`);
            for (const name of ["title", "artist"]) {
                const field = input(name);
                if (!field) continue;
                const wand = tagWand(`Clean up this ${name} (⌘Z to undo)`, async () => {
                    const names = await cleanedTags(only.id, input("title")?.value ?? "", input("artist")?.value ?? "");
                    const value = names?.[name];
                    if (!value || value === field.value || tagForm !== current) return;
                    if (!(name in current.originals)) current.originals[name] = field.value;
                    typeIntoField(field, value);
                    drawTagFieldOriginal(current, field);
                });
                const restore = tagWand(`Restore the original ${name}`, () => {
                    const original = current.originals[name];
                    if (original === undefined) return;
                    delete current.originals[name];
                    typeIntoField(field, original);
                    drawTagFieldOriginal(current, field);
                }, "arrow.uturn.backward");
                restore.classList.add("tag-restore");
                restore.hidden = true;
                field.closest(".tag-irow")?.append(wand, restore);
                field.addEventListener("input", () => drawTagFieldOriginal(current, field));
            }
        }
        parts.push(block);
        if (!shelved) tagSuggestions(current, songs, fields);
        // Several songs of one album list the whole album, which Save numbers 1…n. Songs without an album, or on an
        // artist's Singles or Live, come from several albums and have no order.
        const ordered = songs.length > 1 && !shelved;
        if (ordered) {
            const cleans = (await canCleanTags()) && tagForm === current;
            parts.push(tagOrderList(current, answer.album?.length > songs.length ? answer.album.filter((song) => song.tags) : songs, cleans));
        }
        const buttons = document.createElement("div");
        buttons.className = "tag-buttons";
        // The keys as Jump to writes them, with ↩ asked for in its text form, since iOS draws it as an emoji otherwise.
        buttons.append(tagButton("Cancel", "esc", "Cancel editing", "cancel", cancelTags), tagButton("Save", "↩\uFE0E", "Save tags", "save", saveTags));
        // Tab, ⌘Z and the arrows that move a song are the keys that no button shows.
        const hints = document.createElement("div");
        hints.className = "tag-hints";
        const keys = [["⇥", "next field"], ["⌘Z", "undo"]];
        if (ordered) keys.push(["↑ ↓", "move song"]);
        for (const [key, text] of keys) {
            const hint = document.createElement("span");
            const kbd = document.createElement("kbd");
            kbd.textContent = key;
            hint.append(kbd, ` ${text}`);
            hints.append(hint);
        }
        form.replaceChildren(...parts, buttons, hints);
        if (current.coverOnRow) markTagCover(row);
        form.onkeydown = (event) => {
            // Escape closes an open menu, the Release menu or the menu of suggested values, and leaves the fields open.
            const menu = event.key === "Escape" ? form.querySelector(".menu:popover-open") : null;
            if (menu) {
                event.preventDefault();
                event.stopPropagation();
                menu.hidePopover();
                menu.opener?.focus({ preventScroll: true });
                return;
            }
            // Return on a handle does nothing: the handle moves its song with ↑ and ↓. Return on a button, like Use
            // or an item of a menu, presses it.
            if (event.key === "Enter" && event.target.closest?.(".tag-handle")) {
                event.preventDefault();
            } else if (event.key === "Enter" && event.target.closest?.("button")) {
                return;
            } else if (event.key === "Enter" && !event.isComposing) {
                event.preventDefault();
                saveTags();
            } else if (event.key === "Escape") {
                event.preventDefault();
                cancelTags();
            }
        };
        // An image dropped or pasted on the fields becomes the cover of every picked song.
        form.ondragover = (event) => event.preventDefault();
        form.ondrop = (event) => {
            const file = [...(event.dataTransfer?.files ?? [])].find((item) => item.type.startsWith("image/"));
            if (!file) return;
            event.preventDefault();
            setTagCover(current, file);
        };
        form.onpaste = (event) => {
            const file = [...(event.clipboardData?.files ?? [])].find((item) => item.type.startsWith("image/"));
            if (!file) return;
            event.preventDefault();
            setTagCover(current, file);
        };
        form.querySelector("input.tag-field")?.focus({ preventScroll: true });
    }

    /** Cancel and Save, each half of the width, with their keys where there is a keyboard. */
    function tagButton(title, key, label, kind, action) {
        const button = document.createElement("button");
        button.type = "button";
        button.className = `tag-button ${kind}`;
        button.setAttribute("aria-label", label);
        const kbd = document.createElement("kbd");
        kbd.textContent = key;
        button.append(title, kbd);
        button.onclick = () => action();
        return button;
    }

    /** The file input that picks a new cover from the phone's photos or files. */
    function tagCoverInput(form) {
        const input = document.createElement("input");
        input.type = "file";
        input.accept = "image/*";
        input.className = "tag-cover-input";
        input.tabIndex = -1;
        input.onchange = () => input.files?.[0] && setTagCover(form, input.files[0]);
        return input;
    }

    /** The cover tile above the fields, which picks a new cover. */
    function tagCover(form, songs, answer) {
        const tile = document.createElement("label");
        tile.className = "tag-cover";
        tile.setAttribute("aria-label", "Cover");
        // Singles and Live have a mark of their own, since their songs may be picked for the albums they come from.
        form.mark = answer.shelf ? "shelfCover" : "albumCover";
        form.shelf = Boolean(answer.shelf);
        // An older Mac can't keep a picture for the album apart from the covers of its songs.
        form.pictures = answer.pictures === true;
        form.marked = songs.filter((song) => song.tags[form.mark]).map((song) => song.id);
        const picked = songs.find((song) => song.tags[form.mark]);
        form.picture = picked?.tags.albumPicture ? picked.id : null;
        form.showsPicture = form.picture !== null;
        form.target = (picked ?? songs.find((song) => song.tags.editable))?.id;
        const withCover = picked?.tags.hasCover ? picked : songs.find((song) => song.tags.hasCover);
        const url = form.picture ? `/api/cover/${form.picture}?album=1&v=${Date.now()}` : withCover ? `/api/cover/${withCover.id}?v=${Date.now()}` : null;
        tile.append(cover(url), tagCoverBadge(), tagCoverInput(form));
        return tile;
    }

    /**
     * A new image becomes the picture of the album or the shelf and its songs keep their covers: for Singles and Live, whose
     * songs each have the cover of the single they came from, and for an album whose songs carry several covers.
     */
    const takesPicture = (form) => Boolean(form.pictures && (form.shelf || form.picture || form.covers?.length > 1));

    function tagCoverBadge(symbol = "photo") {
        const badge = document.createElement("span");
        badge.className = "tag-cover-badge";
        badge.append(icon(symbol));
        return badge;
    }

    /** The different covers of an album's songs. With several of them, the tile opens the picker instead of the photos. */
    async function readAlbumCovers(form, tile, songs) {
        let covers;
        try {
            covers = await api(`/api/tags/covers?songs=${songs.map((song) => encodeURIComponent(song.id)).join(",")}`, undefined, 60000);
        } catch {
            return; // An older Mac has no covers to offer.
        }
        // The mark goes into a song's file, so a cover that only sits in files that can't be written isn't offered.
        const writable = new Map(songs.filter((song) => song.tags.editable).map((song) => [song.id, song]));
        covers = covers.map((found) => ({ id: found.songs.find((id) => writable.has(id)), songs: songs.filter((song) => found.songs.includes(song.id)) }));
        covers = covers.filter((found) => found.id !== undefined);
        // One cover is worth the picker only in place of a picture of the album's own.
        if (tagForm !== form || covers.length < (form.picture ? 1 : 2)) return;
        form.covers = covers;
        form.albumCover = (covers.find((found) => found.songs.some((song) => song.id === form.marked[0])) ?? covers[0]).id;
        if (form.cover === undefined && !form.showsPicture) tile.firstChild.replaceWith(cover(albumCoverURL(form.albumCover)));
        tile.querySelector(".tag-cover-badge").replaceWith(tagCoverBadge("photo.stack"));
        tile.setAttribute("aria-label", "Album cover");
        tile.setAttribute("role", "button");
        tile.tabIndex = 0;
        tile.onclick = (event) => {
            // The picker's Other images clicks the tile's file input, whose click comes through here too.
            if (event.target === tile.querySelector(".tag-cover-input")) return;
            event.preventDefault();
            openAlbumCovers(form);
        };
        tile.onkeydown = (event) => {
            if (event.key !== "Enter" && event.key !== " ") return;
            event.preventDefault();
            event.stopPropagation();
            openAlbumCovers(form);
        };
    }

    const albumCoverURL = (id) => `/api/cover/${encodeURIComponent(id)}?v=${tagVersion}`;

    /**
     * The different covers of an album in a cover flow. A tap on the front one, or Use cover, makes it the album's
     * cover, which Save writes as a mark in that song's file.
     */
    function openAlbumCovers(form) {
        const dialog = document.createElement("dialog");
        dialog.className = "album-covers";
        dialog.setAttribute("aria-label", "Album cover");
        const button = (symbol, label, action) => {
            const made = document.createElement("button");
            made.type = "button";
            made.className = "album-covers-round";
            made.setAttribute("aria-label", label);
            made.append(icon(symbol));
            made.onclick = action;
            return made;
        };
        const bar = document.createElement("div");
        bar.className = "album-covers-bar";
        const title = document.createElement("h2");
        title.textContent = "Album cover";
        bar.append(button("xmark", "Close album cover", () => dialog.close()), title, button("photo", "Other images", () => {
            dialog.close();
            form.element.querySelector(".tag-cover-input")?.click();
        }));
        const flow = document.createElement("div");
        flow.className = "album-covers-flow";
        flow.tabIndex = 0;
        flow.setAttribute("role", "listbox");
        flow.setAttribute("aria-label", "Covers");
        const names = (found) =>
            found.songs.length === 1
                ? [tagValue(found.songs[0].tags, "title"), tagValue(found.songs[0].tags, "artist")]
                : [`${found.songs.length} songs`, found.songs.slice(0, 4).map((song) => tagValue(song.tags, "title")).join(", ")];
        const sleeves = form.covers.map((found, index) => {
            const slot = document.createElement("div");
            slot.className = "album-covers-slot";
            slot.setAttribute("role", "option");
            slot.setAttribute("aria-label", names(found).join(", "));
            slot.append(cover(albumCoverURL(found.id), true));
            slot.onclick = () => (index === front ? use() : stand(index, true));
            flow.append(slot);
            return slot;
        });
        const caption = document.createElement("div");
        caption.className = "album-covers-caption";
        const name = document.createElement("strong");
        const detail = document.createElement("span");
        caption.append(name, detail);
        const useButton = document.createElement("button");
        useButton.type = "button";
        useButton.className = "album-covers-use";
        useButton.onclick = () => use();
        const current = document.createElement("div");
        current.className = "album-covers-current";
        current.append(icon("checkmark"), "Current cover");
        useButton.textContent = "Use cover";
        const foot = document.createElement("div");
        foot.className = "album-covers-foot";
        foot.append(useButton, current);
        dialog.append(bar, flow, caption, foot);

        const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
        const start = Math.max(0, form.covers.findIndex((found) => found.id === form.albumCover));
        let front = -1;
        const stand = (index, moving) => {
            const slot = sleeves[Math.min(sleeves.length - 1, Math.max(0, index))];
            flow.scrollTo({ left: slot.offsetLeft + slot.offsetWidth / 2 - flow.clientWidth / 2, behavior: moving && !still ? "smooth" : "instant" });
        };
        const use = () => {
            const found = form.covers[front];
            if (!found) return;
            form.albumCover = found.id;
            // A new image that isn't saved yet goes, and so does the album's picture.
            form.cover = undefined;
            form.showsPicture = false;
            form.coverURL = undefined;
            const input = form.element.querySelector(".tag-cover-input");
            if (input) input.value = "";
            form.element.querySelector(".tag-cover")?.firstChild.replaceWith(cover(albumCoverURL(found.id)));
            dialog.close();
        };
        const draw = () => {
            const middle = flow.scrollLeft + flow.clientWidth / 2;
            let nearest = 0;
            let least = Infinity;
            sleeves.forEach((slot, index) => {
                const away = (slot.offsetLeft + slot.offsetWidth / 2 - middle) / slot.offsetWidth;
                if (Math.abs(away) < least) [least, nearest] = [Math.abs(away), index];
                const turn = Math.max(-1, Math.min(1, away));
                // The sleeves beside the front one lean back, slide under it and darken.
                slot.firstChild.style.transform = still
                    ? `scale(${1 - Math.abs(turn) * 0.14})`
                    : `perspective(900px) translateX(${-away * 34}%) translateZ(${-Math.abs(turn) * 120}px) rotateY(${-turn * 52}deg)`;
                slot.firstChild.style.filter = `brightness(${1 - Math.min(1, Math.abs(away)) * 0.35})`;
                slot.style.zIndex = String(100 - Math.round(Math.abs(away) * 10));
            });
            if (nearest === front) return;
            front = nearest;
            sleeves.forEach((slot, index) => slot.setAttribute("aria-selected", String(index === front)));
            [name.textContent, detail.textContent] = names(form.covers[front]);
            const used = form.covers[front].id === form.albumCover && form.cover === undefined && !form.showsPicture;
            useButton.hidden = used;
            current.hidden = !used;
        };
        flow.onscroll = () => requestAnimationFrame(draw);
        const resized = new ResizeObserver(() => {
            stand(front < 0 ? start : front, false);
            draw();
        });
        dialog.onkeydown = (event) => {
            // The page's keys belong to the fields under the picker.
            event.stopPropagation();
            const step = { ArrowLeft: -1, ArrowUp: -1, ArrowRight: 1, ArrowDown: 1 }[event.key];
            if (step) {
                event.preventDefault();
                stand(front + step, true);
            } else if (event.key === "Enter" && event.target === flow) {
                event.preventDefault();
                use();
            }
        };
        dialog.onclick = (event) => event.target === dialog && dialog.close();
        dialog.onclose = () => {
            resized.disconnect();
            dialog.remove();
            form.element.querySelector(".tag-cover")?.focus({ preventScroll: true });
        };
        document.body.append(dialog);
        dialog.showModal();
        flow.focus({ preventScroll: true });
        // The first call places the flow on the album's cover, once the dialog has a size.
        resized.observe(flow);
    }

    /**
     * The cover of the one picked song's row, with a badge: a tap on it picks a new cover instead of putting the row
     * back, and shows the picked image until the fields close. Rows are made again on every redraw, so a redraw marks
     * the new row too.
     */
    function markTagCover(row) {
        const form = tagForm;
        const image = row?.querySelector(":scope > .cover");
        if (!form?.coverOnRow || !image || row.querySelector(".tag-cover-pick")) return;
        const pick = document.createElement("span");
        pick.className = "tag-cover-pick";
        pick.setAttribute("aria-label", "Cover");
        image.replaceWith(pick);
        pick.original = image;
        pick.append(form.coverURL ? tagCoverImage(form.coverURL) : image, tagCoverBadge());
        if (!form.coverInput) form.coverInput = tagCoverInput(form);
        form.element.append(form.coverInput);
    }

    /** Puts back the covers of rows that `markTagCover` marked. */
    function unmarkTagCovers() {
        for (const pick of document.querySelectorAll(".tag-cover-pick")) pick.replaceWith(pick.original);
    }

    function tagCoverImage(url) {
        const image = document.createElement("img");
        image.className = "cover";
        image.alt = "";
        image.src = url;
        return image;
    }

    /** Scales an image to at most 1000 pixels as a JPEG, which the Mac makes square and writes into the songs. */
    async function setTagCover(form, file) {
        try {
            const bitmap = await createImageBitmap(file);
            const scale = Math.min(1, 1000 / Math.max(bitmap.width, bitmap.height));
            const canvas = document.createElement("canvas");
            canvas.width = Math.round(bitmap.width * scale);
            canvas.height = Math.round(bitmap.height * scale);
            canvas.getContext("2d").drawImage(bitmap, 0, 0, canvas.width, canvas.height);
            // The Mac takes requests of up to 1 MiB, and the cover goes as base64 inside one.
            let quality = 0.88;
            let url = canvas.toDataURL("image/jpeg", quality);
            for (let tries = 0; url.length > 900000 && tries < 6; tries += 1) {
                quality -= 0.12;
                url = canvas.toDataURL("image/jpeg", quality);
            }
            if (url.length > 900000) throw new Error("too big");
            if (tagForm !== form) return;
            form.cover = url.slice(url.indexOf(",") + 1);
            form.coverURL = url;
            const tile = form.element.querySelector(".tag-cover") ?? document.querySelector(".tag-cover-pick");
            tile?.firstChild.replaceWith(tagCoverImage(url));
            if (form.covers) form.element.querySelector(".tag-cover")?.focus({ preventScroll: true });
        } catch {
            drawTagError("That image can't be read");
        }
    }

    /** Whether the Mac offers the wands that clean up titles and artists, asked once. */
    let tagCleanAvailable = null;
    async function canCleanTags() {
        if (tagCleanAvailable === null) {
            try {
                tagCleanAvailable = (await api("/api/tags/clean")).available === true;
            } catch {
                return false;
            }
        }
        return tagCleanAvailable;
    }

    /** The title and the artist that the Mac's language model reads from the typed ones, or null. */
    async function cleanedTags(song, title, artist) {
        try {
            const answer = await api("/api/tags/clean", { song, title, artist }, 30000);
            return answer.title ? answer : null;
        } catch (error) {
            report(`tags clean: ${error.message}`);
            return null;
        }
    }

    /**
     * `cleanedTags` for several songs at once, `[{song, title, artist}]`, which the Mac asks about in the few calls of
     * an album add. An answer for each song, null where nothing changes, or null when the Mac didn't answer.
     */
    async function cleanedTagList(songs) {
        try {
            return (await api("/api/tags/clean", { songs }, 120000)).songs ?? null;
        } catch (error) {
            report(`tags clean: ${error.message}`);
            return null;
        }
    }

    /** The text that a wand replaced in a field of one song, muted under it, while the field holds other text. */
    function drawTagFieldOriginal(form, field) {
        const row = field.closest(".tag-irow");
        if (!row) return;
        const original = form.originals?.[field.name];
        const shown = original !== undefined && original.trim() !== field.value.trim();
        let line = row.querySelector(":scope > .tag-original");
        if (shown && !line) {
            line = document.createElement("span");
            line.className = "tag-original";
            row.append(line);
        }
        if (shown) {
            line.textContent = original || "Empty";
            line.setAttribute("aria-label", `Original ${field.name}: ${original}`);
        } else {
            line?.remove();
        }
        row.classList.toggle("has-original", shown);
        const wand = row.querySelector(".tag-wand:not(.tag-restore)");
        const restore = row.querySelector(".tag-restore");
        if (wand) wand.hidden = shown;
        if (restore) restore.hidden = !shown;
    }

    /** The wand that cleans up a title or an artist, with a spinner while the Mac answers, or the arrow that puts one back. */
    function tagWand(label, action, symbol = "wand.and.sparkles") {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "tag-wand";
        button.title = label;
        button.setAttribute("aria-label", label);
        button.append(icon(symbol));
        button.onclick = async (event) => {
            event.preventDefault();
            if (button.classList.contains("working")) return;
            button.classList.add("working");
            try {
                await action();
            } finally {
                button.classList.remove("working");
            }
        };
        return button;
    }

    /** Writes a value into a field as typing would, so the browser's Undo takes it back. */
    function typeIntoField(field, value) {
        field.focus({ preventScroll: true });
        field.select();
        if (!document.execCommand?.("insertText", false, value)) {
            field.value = value;
            field.dispatchEvent(new Event("input", { bubbles: true }));
        }
    }

    /**
     * A row of the fields, like an inspector's: the name in a column on the left and the value beside it. The row is
     * tinted while its value differs from the song's.
     */
    function tagFieldRow(form, field, label) {
        const row = document.createElement("div");
        row.className = "tag-irow";
        row.dataset.field = field.name;
        const box = document.createElement("label");
        box.className = "tag-ibox";
        const name = document.createElement("span");
        name.className = "tag-iname";
        name.textContent = label;
        box.append(name, field.localName === "select" ? tagPickBox(field) : field);
        row.append(box);
        const draw = () => row.classList.toggle("changed", tagFieldChanged(form, field));
        field.addEventListener("input", draw);
        field.addEventListener("change", draw);
        return row;
    }

    function tagInput(key, start, label) {
        const input = document.createElement("input");
        input.className = "tag-field";
        input.name = key;
        input.value = start ?? "";
        input.placeholder = start === null ? "Mixed" : "";
        input.setAttribute("aria-label", label);
        input.autocomplete = "off";
        input.spellcheck = false;
        if (key === "track") input.inputMode = "numeric";
        if (key === "artist") input.dataset.complete = "artists";
        return input;
    }

    /** A field's value as Save writes it: the trimmed text, or the picked year, "" for None. */
    const tagFieldValue = (field) => (field.localName === "select" ? field.value : field.value.trim());

    /**
     * Whether a field holds something other than what the songs hold. A text field that stands for different values
     * changes once something is typed, and the Year picker once a year or None is picked instead of Mixed.
     */
    function tagFieldChanged(form, field) {
        const start = form.start[field.name];
        const value = tagFieldValue(field);
        if (start !== null) return value !== start;
        return field.localName === "select" ? value !== TAG_MIXED : value !== "";
    }

    /**
     * The Year picker: None, then this year back to 1900, newest first, which iPhone Safari shows as the wheel. It
     * starts at the year that the songs' date tags hold, or at Mixed while those differ, which can't be picked again.
     */
    function tagYearPicker(start, label) {
        const select = document.createElement("select");
        select.className = "tag-field tag-year";
        select.name = "year";
        select.setAttribute("aria-label", label);
        const option = (value, text) => new Option(text, value, value === (start ?? TAG_MIXED), value === (start ?? TAG_MIXED));
        if (start === null) {
            const mixed = option(TAG_MIXED, "Mixed");
            mixed.disabled = true;
            select.append(mixed);
        }
        select.append(option("", "None"));
        for (const year of tagPickableYears(start)) select.append(option(year, year));
        select.value = start ?? TAG_MIXED;
        return select;
    }

    /** Adds `year` to the Year picker in its place, for a suggested year outside the years that it lists. */
    function tagYearOption(select, year) {
        if (!/^\d{4}$/.test(year) || [...select.options].some((option) => option.value === year)) return;
        const before = [...select.options].find((option) => /^\d{4}$/.test(option.value) && Number(option.value) < Number(year));
        select.add(new Option(year, year), before ?? null);
    }

    /**
     * The select of the Year picker lies invisible over the text that shows its value, with a small chevron after it,
     * so the year reads like the other fields' values and None can show a suggested year dimmed in its place.
     */
    function tagPickBox(select) {
        const box = document.createElement("span");
        box.className = "tag-pick";
        const text = document.createElement("span");
        text.className = "tag-pick-text";
        text.setAttribute("aria-hidden", "true");
        box.append(text, tagGlyph("chevron.up.chevron.down"), select);
        select.drawText = () => {
            const suggested = select.value === "" ? select.suggested : "";
            text.textContent = suggested || select.selectedOptions[0]?.textContent || "";
            text.classList.toggle("dim", Boolean(suggested) || select.value === "" || select.value === TAG_MIXED);
        };
        select.addEventListener("input", select.drawText);
        select.addEventListener("change", select.drawText);
        select.drawText();
        return box;
    }

    /** Small glyphs drawn in the text's colour: the tag of suggested values and the chevrons of pickers and menus. */
    const tagGlyphs = {
        tag: '<g transform="rotate(45 8 8)"><path d="M2.5 8 6 4.5h7.5v7H6z"/><circle cx="6.7" cy="8" r="1.1"/></g>',
        "chevron.down": '<path d="M4.5 6.25 8 9.75l3.5-3.5"/>',
        "chevron.up.chevron.down": '<path d="M5.25 6 8 3.25 10.75 6M5.25 10 8 12.75 10.75 10"/>',
    };

    function tagGlyph(name) {
        const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
        svg.setAttribute("viewBox", "0 0 16 16");
        svg.setAttribute("aria-hidden", "true");
        svg.setAttribute("class", `tag-glyph tag-glyph-${name.replaceAll(".", "-")}`);
        svg.innerHTML = tagGlyphs[name];
        return svg;
    }

    /**
     * The shelf that an album tag names in the library, as the Mac and the iPhone group them: "singles" or "live"
     * for an album of exactly that name, "" for none or a placeholder like "Unknown Album" (the library then picks
     * Singles or Live), and null for a real album.
     */
    function tagShelfName(album) {
        const name = album.trim().toLowerCase();
        if (name === "singles" || name === "live") return name;
        return name === "" || name === "unknown album" ? "" : null;
    }

    /** A title or an album name that says it was played live, as the library reads it on the Mac and the iPhone. */
    const livePatterns = [
        /[([][^)\]]*\b(live|concert|unplugged)\b[^)\]]*[)\]]/i,
        /\s[-–—]\s*(live|unplugged)(\s*$|\s*[,([]|\s+(at|from|in|on|@|version|session|acoustic|recording)\b|\s+\d)/i,
        /\blive\s+(at|from|@)\s/i,
        /\b(live session|live concert|full concert|in concert|tiny desk|mtv unplugged)\b/i,
        /^\s*(live|unplugged)\s*$/i,
    ];
    const tagIsLive = (text) => livePatterns.some((pattern) => pattern.test(text));

    const releaseMarks = [
        ["album", "Album", "square.stack"],
        ["single", "Single", "music.note"],
        ["live", "Live", "music.mic"],
    ];
    const textMeasure = document.createElement("canvas").getContext("2d");
    function textWidth(text, element) {
        const style = getComputedStyle(element);
        textMeasure.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`;
        return textMeasure.measureText(text).width;
    }

    /**
     * The Release menu at the end of the Album row: Album, Single or Live, with the icon of the pick, and its name while
     * the row has room for it beside the text. The only song of an album takes a mark, which keeps its album's name, and
     * a pick that the song shows as without a mark removes the mark. Other songs take Singles or Live as their album,
     * and Album gives them their album back, or asks for one when they have none. Mixed while the songs differ.
     */
    function tagReleaseMenu(form, row, songs, only) {
        const input = row.querySelector("input");
        const marking = Boolean(only?.alone && ["m4a", "mp4", "mp3"].includes(only.tags.format));
        if (marking) {
            form.lone = only.lone ?? "single";
            form.startShelf = only.tags.shelf ?? null;
            form.release = form.startShelf ?? form.lone;
        }
        const title = (mark) => (mark === "single" && songs.length > 1 ? "Singles" : releaseMarks.find(([m]) => m === mark)[1]);
        // Where the library shows the songs: an album named Singles or Live puts them there, and no album puts them on
        // Singles, or on Live when their titles say so.
        const current = () => {
            if (marking) return form.release;
            const value = input.value.trim();
            if (form.start.album === null && value === "") return null;
            const shelf = tagShelfName(value);
            if (shelf === "singles" || shelf === "live") return shelf === "live" ? "live" : "single";
            if (shelf === "") {
                const live = songs.map((song) => tagIsLive(song.tags.title ?? ""));
                return live.every(Boolean) ? "live" : live.some(Boolean) ? null : "single";
            }
            return "album";
        };
        const button = document.createElement("button");
        button.type = "button";
        button.className = "tag-release";
        button.id = "album-shelf";
        button.setAttribute("aria-haspopup", "menu");
        button.setAttribute("aria-expanded", "false");
        const glyph = icon("square.stack");
        const name = document.createElement("span");
        name.className = "tag-release-name";
        button.append(glyph, name);
        const menu = document.createElement("div");
        menu.className = "menu tag-release-menu";
        menu.popover = "auto";
        menu.setAttribute("role", "menu");
        menu.setAttribute("aria-label", "Release");
        menu.opener = button;
        const items = releaseMarks.map(([mark, , symbolName]) => {
            const item = document.createElement("button");
            item.type = "button";
            item.setAttribute("role", "menuitemradio");
            item.dataset.mark = mark;
            const text = document.createElement("span");
            text.className = "grow";
            text.textContent = title(mark);
            const check = icon("checkmark");
            check.classList.add("check");
            item.append(icon(symbolName), text, check);
            item.onclick = () => {
                menu.hidePopover();
                pick(mark);
            };
            return item;
        });
        menu.append(...items);

        const pick = (mark) => {
            if (marking) {
                form.release = mark;
                return draw();
            }
            const value = input.value.trim();
            if (mark !== "album") {
                input.value = mark === "live" ? "Live" : "Singles";
            } else if (tagShelfName(value)) {
                const start = form.start.album ?? "";
                input.value = tagShelfName(start) === null ? start : "";
            }
            input.dispatchEvent(new Event("input", { bubbles: true }));
            // Songs without an album stay on Singles, so Album opens the field for the album's name.
            if (mark === "album" && form.start.album !== null && tagShelfName(input.value) === "") input.focus();
        };

        function draw() {
            const mark = current();
            const shown = mark ? title(mark) : "Mixed";
            glyph.style.setProperty("--symbol", symbol(mark ? releaseMarks.find(([m]) => m === mark)[2] : "square.dashed"));
            name.textContent = shown;
            button.setAttribute("aria-label", `Release: ${shown}`);
            for (const item of items) item.setAttribute("aria-checked", String(item.dataset.mark === mark));
            // The name shows while the row has room for the widest one beside the text and the suggested values.
            const label = row.querySelector(".tag-iname");
            const suggest = [...row.querySelectorAll(".tag-suggest > :not([hidden])")].reduce((sum, element) => sum + element.offsetWidth + 6, 0);
            const room = row.clientWidth - 18 - (label?.offsetWidth ?? 0) - 12 - suggest - textWidth(input.value || input.placeholder, input);
            const widest = Math.max(...["Album", "Mixed", title("single")].map((text) => textWidth(text, name)));
            button.classList.toggle("bare", room < 20 + 13 + 5 + widest + 8);
        }

        button.onclick = () => {
            const box = button.getBoundingClientRect();
            menu.style.top = `${box.bottom + 6}px`;
            menu.style.right = `${document.documentElement.clientWidth - box.right}px`;
            menu.showPopover();
            // Above the button when the menu doesn't fit under it.
            const height = menu.getBoundingClientRect().height;
            if (box.bottom + 6 + height > innerHeight - 8) menu.style.top = `${Math.max(8, box.top - 6 - height)}px`;
        };
        menu.addEventListener("toggle", (event) => {
            const open = event.newState === "open";
            button.setAttribute("aria-expanded", String(open));
            if (open) items.find((item) => item.getAttribute("aria-checked") === "true")?.focus();
        });
        // A scroll moves the button away from the menu, so the menu closes.
        addEventListener("scroll", () => menu.matches(":popover-open") && menu.hidePopover(), { capture: true, passive: true });
        input.addEventListener("input", draw);
        new ResizeObserver(draw).observe(row);
        requestAnimationFrame(draw);
        draw();
        // The suggested values arrive later, and take room from the name.
        row.redraw = draw;
        return [button, menu];
    }

    /**
     * Playlist in the place of the Release menu, for the songs of a playlist. It can't be changed, so it shows as a value
     * rather than a button: a playlist is neither an album, a single nor a live recording.
     */
    function tagPlaylistMark() {
        const mark = document.createElement("span");
        mark.className = "tag-release fixed";
        mark.id = "album-shelf";
        mark.setAttribute("aria-label", "Release: Playlist");
        const name = document.createElement("span");
        name.className = "tag-release-name";
        name.textContent = "Playlist";
        mark.append(icon("music.note.list"), name);
        return mark;
    }

    const tagSources = { fileName: "File name", page: "Web page", noiseblend: "Noiseblend", model: "Language model", cleaned: "Cleaned title" };

    function tagSuggested(set, key) {
        if (key === "track") return set.track ? `${set.track}${set.trackCount ? `/${set.trackCount}` : ""}` : "";
        return String(set[key] ?? "");
    }

    /** The sources of suggestions, surest first: a field shows the value of the first one that has a value for it. */
    const tagSourceOrder = ["noiseblend", "model", "cleaned", "page", "fileName"];

    /**
     * The suggestions of TagSuggest inside their fields: the surest value dimmed where the value goes while the field is
     * empty, with Use, and a menu of every suggested value. Several songs take the album and year of the first song's
     * suggestions, since one song's match can name a guest artist.
     */
    async function tagSuggestions(form, songs, fields) {
        let found;
        try {
            found = await api(`/api/tags/suggest?song=${encodeURIComponent(songs[0].id)}`);
        } catch {
            return;
        }
        if (tagForm !== form || !found?.length) return;
        const keys = songs.length === 1 ? fields.map(([key]) => key) : ["album", "year"];
        for (const key of keys) {
            const field = form.element.querySelector(`.tag-field[name="${key}"]`);
            const values = tagAlternatives(found, key);
            if (field && values.length) tagSuggestIn(form, field, values);
        }
    }

    /**
     * Every value that the suggestions give one field, once each, in the order of their surest source, with the names
     * of the sources that give it, as the Mac lists them. A year is the year that the suggested date starts with.
     */
    function tagAlternatives(found, key) {
        const rank = (item) => {
            const index = tagSourceOrder.indexOf(item.source);
            return index < 0 ? tagSourceOrder.length : index;
        };
        const values = [];
        for (const item of [...found].sort((a, b) => rank(a) - rank(b))) {
            const text = tagSuggested(item.set ?? {}, key).trim();
            const value = key === "year" ? tagYear(text) : text;
            if (!value) continue;
            const source = tagSources[item.source] ?? String(item.source);
            const known = values.find((entry) => entry.value === value);
            if (!known) values.push({ value, sources: [source] });
            else if (!known.sources.includes(source)) known.sources.push(source);
        }
        return values;
    }

    /**
     * The suggested values of one field, at the end of its row. While the field is empty, the surest value shows dimmed
     * where the value goes, with a split pill: Use fills it in, and the chevron beside it opens the menu of every
     * suggested value, or Use alone when the sources agree. A field that holds a value, or Mixed, shows a tag instead,
     * which opens the same menu while a source gives another value. Both are drawn again as the field's value changes.
     */
    function tagSuggestIn(form, field, values) {
        const row = field.closest(".tag-irow");
        const box = field.closest(".tag-ibox");
        const label = (field.getAttribute("aria-label") ?? field.name).toLowerCase();
        const picker = field.localName === "select";
        const placeholder = field.placeholder;
        const button = (className, text) => {
            const element = document.createElement("button");
            element.type = "button";
            element.className = className;
            element.setAttribute("aria-label", text);
            return element;
        };
        const holder = document.createElement("span");
        holder.className = "tag-suggest";
        holder.dataset.suggest = field.name;
        const split = document.createElement("span");
        split.className = "tag-split";
        const use = button("tag-use", `Use the suggested ${label}`);
        use.textContent = "Use";
        use.title = `From ${values[0].sources.join(" · ")}`;
        use.onclick = () => setTagField(field, values[0].value);
        const more = button("tag-more", "More suggested values");
        more.append(tagGlyph("chevron.down"));
        split.append(use, more);
        const tag = button("tag-values", "Suggested values");
        tag.title = "Suggested values";
        tag.append(tagGlyph("tag"));
        for (const opener of [more, tag]) tagMenuOpener(form, opener, field, values);
        holder.append(split, tag);
        box.after(holder);
        const draw = () => {
            const value = tagFieldValue(field);
            const mixed = picker ? value === TAG_MIXED : value === "" && form.start[field.name] === null;
            const empty = value === "" && !mixed;
            split.hidden = !empty;
            more.hidden = values.length < 2;
            tag.hidden = empty || values.every((entry) => entry.value === value);
            if (picker) {
                field.suggested = empty ? values[0].value : "";
                field.drawText();
            } else {
                field.placeholder = empty ? values[0].value : placeholder;
            }
            row.redraw?.();
        };
        field.addEventListener("input", draw);
        field.addEventListener("change", draw);
        draw();
    }

    /**
     * Puts `value` in a field as typing or picking would, so the tint, the Release menu and the suggested values
     * follow it.
     */
    function setTagField(field, value) {
        if (field.localName === "select") tagYearOption(field, value);
        field.value = value;
        field.dispatchEvent(new Event("input", { bubbles: true }));
        field.dispatchEvent(new Event("change", { bubbles: true }));
    }

    /** A chevron or a tag that opens the menu of a field's suggested values, and closes it when it's open. */
    function tagMenuOpener(form, opener, field, values) {
        opener.setAttribute("aria-haspopup", "menu");
        opener.setAttribute("aria-expanded", "false");
        // A press outside an open menu closes it before the click, so the click would open it again.
        let wasOpen = false;
        opener.addEventListener("pointerdown", () => {
            const menu = form.suggestMenu;
            wasOpen = Boolean(menu?.matches(":popover-open") && menu.opener === opener);
        });
        opener.onclick = () => {
            if (wasOpen) {
                wasOpen = false;
                return;
            }
            openTagSuggestMenu(form, opener, field, values);
        };
    }

    /** The one menu of suggested values of the fields, filled for the field whose chevron or tag opens it. */
    function tagSuggestMenu(form) {
        if (form.suggestMenu) return form.suggestMenu;
        const menu = document.createElement("div");
        menu.className = "menu tag-suggest-menu";
        menu.popover = "auto";
        menu.setAttribute("role", "menu");
        menu.setAttribute("aria-label", "Suggested values");
        // A scroll moves the field away from the menu, so the menu closes. A scroll inside the menu leaves it open.
        const close = (event) => !menu.contains(event.target) && menu.matches(":popover-open") && menu.hidePopover();
        menu.addEventListener("beforetoggle", (event) => {
            const open = event.newState === "open";
            menu.opener?.setAttribute("aria-expanded", String(open));
            if (open) addEventListener("scroll", close, { capture: true, passive: true });
            else removeEventListener("scroll", close, { capture: true });
        });
        menu.addEventListener("keydown", (event) => {
            const items = [...menu.querySelectorAll("button")];
            const index = items.indexOf(document.activeElement);
            const next = { ArrowDown: index + 1, ArrowUp: index - 1, Home: 0, End: items.length - 1 }[event.key];
            if (next === undefined) return;
            event.preventDefault();
            items[Math.max(0, Math.min(items.length - 1, next))]?.focus({ preventScroll: true });
        });
        form.element.append(menu);
        form.suggestMenu = menu;
        return menu;
    }

    /**
     * Opens the menu under `opener` with one item for each suggested value, its sources under it and a checkmark on the
     * value that the field holds. Values go in as text, never as markup.
     */
    function openTagSuggestMenu(form, opener, field, values) {
        const menu = tagSuggestMenu(form);
        if (menu.matches(":popover-open")) menu.hidePopover();
        const current = tagFieldValue(field);
        const items = values.map((entry) => {
            const item = document.createElement("button");
            item.type = "button";
            item.setAttribute("role", "menuitemradio");
            item.setAttribute("aria-checked", String(entry.value === current));
            const text = document.createElement("span");
            text.className = "grow tag-suggest-item";
            const value = document.createElement("span");
            value.className = "tag-suggest-value";
            value.textContent = entry.value;
            const sources = document.createElement("span");
            sources.className = "tag-suggest-sources";
            sources.textContent = entry.sources.join(" · ");
            text.append(value, sources);
            const check = icon("checkmark");
            check.classList.add("check");
            item.append(text, check);
            item.onclick = () => {
                setTagField(field, entry.value);
                // The chevron goes away with the empty field, so the keys carry on from the field's tag. The focus
                // leaves the menu before it closes, so the browser doesn't put it back in a field.
                const row = field.closest(".tag-irow");
                const next = [opener, row?.querySelector(".tag-values")].find((element) => element?.isConnected && element.getClientRects().length > 0);
                next?.focus({ preventScroll: true });
                menu.hidePopover();
            };
            return item;
        });
        menu.replaceChildren(...items);
        menu.opener = opener;
        const box = opener.getBoundingClientRect();
        const page = document.documentElement.clientWidth;
        // The menu takes the width of its longest value, then lines up with the opener's right edge, as far as the
        // page's margins let it.
        menu.style.top = `${box.bottom + 6}px`;
        menu.style.right = "16px";
        menu.showPopover();
        const { width, height } = menu.getBoundingClientRect();
        menu.style.right = `${Math.max(8, Math.min(page - box.right, page - 16 - width))}px`;
        // Above the opener when the menu doesn't fit under it.
        if (box.bottom + 6 + height > innerHeight - 8) menu.style.top = `${Math.max(8, box.top - 6 - height)}px`;
        (items.find((item) => item.getAttribute("aria-checked") === "true") ?? items[0])?.focus({ preventScroll: true });
    }

    /**
     * The songs in track order, which a drag by a handle, or ↑ and ↓ on a focused handle, puts in a new order. Save
     * then numbers them 1…n in that order, as the Mac's table does after a drag.
     */
    function tagOrderList(form, songs, cleans = false) {
        const key = (song) => [song.tags.disc ?? 1, song.tags.track ?? 9999];
        const sorted = [...songs].sort((a, b) => key(a)[0] - key(b)[0] || key(a)[1] - key(b)[1] || (a.tags.title ?? "").localeCompare(b.tags.title ?? ""));
        form.order = sorted.map((song) => song.id);
        form.startOrder = form.order.join("\n");
        form.ordered = false;
        const wrap = document.createElement("div");
        wrap.className = "tag-order";
        const heading = document.createElement("div");
        heading.className = "tag-order-heading";
        heading.textContent = "Track order";
        form.titles = {};
        // The title of each song before the first wand that changed it, until Save or Cancel.
        form.originals = {};
        form.titleHistory = [];
        if (cleans) {
            // The wand above the handles cleans up the title of every song in one request, as one step of ⌘Z.
            heading.classList.add("with-wand");
            heading.prepend(tagWand("Clean up the titles of every song (⌘Z to undo)", async () => {
                const items = [...wrap.querySelectorAll(".tag-order-row")];
                const answers = await cleanedTagList(items.map((item) => ({ song: item.dataset.id, title: tagRowTitle(form, item), artist: item.dataset.artist ?? "" })));
                if (!answers || tagForm !== form) return;
                const before = tagTitleSnapshot(form);
                let changed = false;
                items.forEach((item, index) => {
                    if (setCleanedTitle(form, item, answers[index]?.title)) changed = true;
                });
                if (!changed) return;
                form.titleHistory.push(before);
                drawTagTitles(form);
                drawTagUndo();
            }));
        }
        const list = document.createElement("ol");
        list.className = "tag-order-list";
        const live = document.createElement("div");
        live.className = "tag-live";
        live.setAttribute("aria-live", "polite");
        for (const song of sorted) list.append(tagOrderRow(form, list, live, song, cleans));
        numberTagOrder(list);
        wrap.append(heading, list, live);
        return wrap;
    }

    /** The title of a song of the album's list as it is typed or cleaned up now. */
    const tagRowTitle = (form, item) => form.titles[item.dataset.id] ?? item.dataset.title;

    /** The titles and their originals, which ⌘Z puts back. */
    const tagTitleSnapshot = (form) => ({ titles: { ...form.titles }, originals: { ...form.originals } });

    /** Writes a cleaned-up title into a row, keeping the title from before the first cleanup. True when it changed. */
    function setCleanedTitle(form, item, title) {
        const id = item.dataset.id;
        const current = tagRowTitle(form, item);
        if (!title || title === current) return false;
        if (!(id in form.originals)) form.originals[id] = current;
        form.titles[id] = title;
        return true;
    }

    /** Cleans up the title of a song of the album's list, which Save writes, as one step of ⌘Z. */
    async function cleanTagRow(form, item) {
        const names = await cleanedTags(item.dataset.id, tagRowTitle(form, item), item.dataset.artist ?? "");
        if (tagForm !== form) return;
        const before = tagTitleSnapshot(form);
        if (!setCleanedTitle(form, item, names?.title)) return;
        form.titleHistory.push(before);
        drawTagTitles(form);
        drawTagUndo();
    }

    /** Puts back the title that a wand replaced in a row, as one step of ⌘Z. */
    function restoreTagRow(form, item) {
        const id = item.dataset.id;
        const original = form.originals[id];
        if (original === undefined) return;
        form.titleHistory.push(tagTitleSnapshot(form));
        if (original === item.dataset.title) delete form.titles[id];
        else form.titles[id] = original;
        delete form.originals[id];
        drawTagTitles(form);
        drawTagUndo();
    }

    /**
     * The titles of the album's list as typed or cleaned up, tinted where they differ from the song's. A title that a
     * wand changed shows its text from before under it, muted, with an arrow in the wand's place that puts it back.
     */
    function drawTagTitles(form) {
        for (const item of form.element.querySelectorAll(".tag-order-row")) {
            const title = tagRowTitle(form, item);
            const field = item.querySelector(".tag-order-title");
            if (field.value !== title) field.value = title;
            item.classList.toggle("changed", title !== item.dataset.title);
            const original = form.originals[item.dataset.id];
            const shown = original !== undefined && original.trim() !== title.trim();
            let line = item.querySelector(".tag-original");
            if (shown && !line) {
                line = document.createElement("span");
                line.className = "tag-original";
                item.querySelector(".tag-order-text").append(line);
            }
            if (shown) {
                line.textContent = original || "Empty";
                line.setAttribute("aria-label", `Original title: ${original}`);
            } else {
                line?.remove();
            }
            item.classList.toggle("has-original", shown);
            const wand = item.querySelector(".tag-wand:not(.tag-restore)");
            const restore = item.querySelector(".tag-restore");
            if (wand) wand.hidden = shown;
            if (restore) restore.hidden = !shown;
        }
    }

    function tagOrderRow(form, list, live, song, cleans = false) {
        const item = document.createElement("li");
        item.className = "tag-order-row";
        item.dataset.id = song.id;
        const title = song.tags.title || "Untitled";
        const handle = document.createElement("button");
        handle.type = "button";
        handle.className = "tag-handle";
        handle.setAttribute("aria-label", `Move ${title}`);
        handle.append(icon("line.3.horizontal"));
        const number = document.createElement("span");
        number.className = "tag-order-number";
        // The title can be typed into, and the title from before a cleanup shows under it while it is edited.
        const text = document.createElement("span");
        text.className = "tag-order-text";
        const name = document.createElement("input");
        name.className = "tag-order-title";
        name.value = song.tags.title ?? "";
        name.placeholder = "Untitled";
        name.autocomplete = "off";
        name.spellcheck = false;
        name.setAttribute("aria-label", "Title");
        // Typing into a title is one step of ⌘Z each time it gets the focus, as on the iPhone.
        name.addEventListener("focus", () => (name.dataset.remembered = ""));
        name.addEventListener("input", () => {
            if (!name.dataset.remembered) {
                form.titleHistory.push(tagTitleSnapshot(form));
                name.dataset.remembered = "1";
                drawTagUndo();
            }
            if (name.value === item.dataset.title) delete form.titles[song.id];
            else form.titles[song.id] = name.value;
            drawTagTitles(form);
        });
        name.addEventListener("keydown", (event) => {
            if (event.key === "Enter") name.blur();
        });
        text.append(name);
        item.dataset.title = song.tags.title ?? "";
        item.dataset.artist = song.tags.artist ?? "";
        item.append(handle, number, text);
        if (cleans) {
            const restore = tagWand("Restore the original title", () => restoreTagRow(form, item), "arrow.uturn.backward");
            restore.classList.add("tag-restore");
            restore.hidden = true;
            item.append(tagWand("Clean up this title (⌘Z to undo)", () => cleanTagRow(form, item)), restore);
        }
        handle.onpointerdown = (event) => dragTagRow(event, form, list, live, item, handle);
        handle.onkeydown = (event) => {
            if (event.key !== "ArrowUp" && event.key !== "ArrowDown") return;
            event.preventDefault();
            event.stopPropagation();
            moveTagRow(form, list, live, item, event.key === "ArrowUp" ? -1 : 1);
            handle.focus({ preventScroll: true });
        };
        return item;
    }

    function numberTagOrder(list) {
        [...list.children].forEach((row, index) => {
            row.querySelector(".tag-order-number").textContent = String(index + 1);
        });
    }

    /** The list's order after a move: numbered again, and said aloud for a screen reader. */
    function settleTagOrder(form, list, live, item) {
        form.order = [...list.children].map((row) => row.dataset.id);
        // A song moved back to where it was leaves the track numbers alone.
        form.ordered = form.order.join("\n") !== form.startOrder;
        numberTagOrder(list);
        const rows = [...list.children];
        live.textContent = "";
        clearTimeout(live.timer);
        live.timer = setTimeout(() => {
            live.textContent = `${item.querySelector(".tag-order-title").value || "Untitled"}, ${rows.indexOf(item) + 1} of ${rows.length}`;
        }, 300);
        item.scrollIntoView({ block: "nearest" });
    }

    /** Moves rows with `change`, then lets each one travel from where it was. */
    function flipTagRows(list, change) {
        const rows = [...list.children];
        const before = new Map(rows.map((row) => [row, row.getBoundingClientRect().top]));
        change();
        if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;
        for (const row of rows) {
            const offset = before.get(row) - row.getBoundingClientRect().top;
            if (offset) row.animate([{ translate: `0 ${offset}px` }, { translate: "0 0" }], { duration: 200, easing: "ease-out" });
        }
    }

    function placeTagRow(list, item, before) {
        if ("moveBefore" in Element.prototype) list.moveBefore(item, before);
        else list.insertBefore(item, before);
    }

    function moveTagRow(form, list, live, item, offset) {
        const rows = [...list.children];
        const target = rows.indexOf(item) + offset;
        if (target < 0 || target >= rows.length) return;
        flipTagRows(list, () => placeTagRow(list, item, offset < 0 ? rows[target] : rows[target].nextElementSibling));
        settleTagOrder(form, list, live, item);
    }

    /** The row that a drag at `y` goes before, or null for the end of the list. */
    function tagDropSpot(list, item, y) {
        for (const row of list.children) {
            if (row === item) continue;
            const box = row.getBoundingClientRect();
            if (y < box.top + box.height / 2) return row;
        }
        return null;
    }

    /** A line in the gap where the row lands, while it is dragged. No line where it was picked up. */
    function drawTagMarker(list, item, spot) {
        if (spot === item.nextElementSibling) {
            delete list.dataset.drop;
            return;
        }
        const rows = [...list.children].filter((row) => row !== item);
        const top = list.getBoundingClientRect().top;
        const y = spot ? spot.getBoundingClientRect().top - 3 : rows.at(-1).getBoundingClientRect().bottom + 1;
        list.dataset.drop = "";
        list.style.setProperty("--drop-y", `${y - top}px`);
    }

    /** A drag by a row's handle: the row follows the pointer, a line shows where it lands, and Escape puts it back. */
    function dragTagRow(event, form, list, live, item, handle) {
        if (event.button !== 0 || list.dataset.dragging) return;
        event.preventDefault();
        const pointer = event.pointerId;
        handle.setPointerCapture(pointer);
        const startY = event.clientY;
        const startScroll = scrollY;
        let spot = item.nextElementSibling;
        list.dataset.dragging = "";
        item.classList.add("lifted");
        document.documentElement.classList.add("tag-dragging");
        const move = (moved) => {
            if (moved.pointerId !== pointer) return;
            item.style.translate = `0 ${moved.clientY - startY + (scrollY - startScroll)}px`;
            spot = tagDropSpot(list, item, moved.clientY);
            drawTagMarker(list, item, spot);
        };
        const end = (ended, cancel) => {
            if (ended && ended.pointerId !== pointer) return;
            handle.removeEventListener("pointermove", move);
            handle.removeEventListener("pointerup", up);
            handle.removeEventListener("pointercancel", cancelled);
            handle.removeEventListener("lostpointercapture", lost);
            document.removeEventListener("keydown", escape, true);
            document.documentElement.classList.remove("tag-dragging");
            delete list.dataset.drop;
            delete list.dataset.dragging;
            const moves = !cancel && spot !== item.nextElementSibling && spot !== item;
            flipTagRows(list, () => {
                item.style.translate = "";
                if (moves) placeTagRow(list, item, spot);
            });
            item.classList.remove("lifted");
            if (moves) settleTagOrder(form, list, live, item);
            else if (cancel) live.textContent = "Move cancelled";
        };
        const up = (ended) => end(ended, false);
        const cancelled = (ended) => end(ended, true);
        const lost = (ended) => end(ended, true);
        const escape = (key) => {
            if (key.key !== "Escape") return;
            key.preventDefault();
            key.stopPropagation();
            end(null, true);
        };
        handle.addEventListener("pointermove", move);
        handle.addEventListener("pointerup", up);
        handle.addEventListener("pointercancel", cancelled);
        handle.addEventListener("lostpointercapture", lost);
        document.addEventListener("keydown", escape, true);
    }

    function drawTagError(message) {
        if (!tagForm) return;
        let line = tagForm.element.querySelector(".tag-error");
        if (!line) {
            line = document.createElement("div");
            line.className = "tag-error";
            // Above Cancel and Save, once the fields are there.
            const buttons = tagForm.element.querySelector(".tag-buttons");
            if (buttons) buttons.before(line);
            else tagForm.element.append(line);
        }
        line.textContent = message;
    }

    function cancelTags() {
        closeTagForm();
        for (const row of tagPicked.values()) row.classList.remove("tag-picked");
        tagPicked.clear();
    }

    async function saveTags() {
        if (!tagForm || tagBusy) return;
        const form = tagForm;
        const set = {};
        // A year that nobody picked stays as the file holds it, a whole date included. A picked one is written as its
        // four digits, and None as "", which removes the date.
        for (const field of form.element.querySelectorAll(".tag-field")) {
            if (!tagFieldChanged(form, field)) continue;
            const value = tagFieldValue(field);
            if (field.name === "track") {
                const [number, count] = value.split("/").map((part) => parseInt(part, 10) || 0);
                set.track = number ?? 0;
                if (value.includes("/")) set.trackCount = count ?? 0;
            } else {
                set[field.name] = value;
            }
        }
        const picture = form.cover !== undefined && takesPicture(form);
        if (form.cover !== undefined && !picture) set.cover = form.cover;
        if (form.release !== undefined) {
            const mark = form.release === form.lone ? null : form.release;
            if (mark !== form.startShelf) set.shelf = mark ?? "";
        }
        const ordered = form.ordered === true;
        const titles = Object.entries(form.titles ?? {}).map(([id, title]) => [id, title.trim()]).filter(([id, title]) => {
            const item = form.element.querySelector(`.tag-order-row[data-id="${CSS.escape(id)}"]`);
            return item && title !== item.dataset.title;
        });
        // The picked cover is a mark in one song's file, and the other songs of the album lose theirs. The picture of the
        // album goes beside the mark. A new image for every song leaves the mark where it is.
        const marks = [];
        if (picture) {
            for (const id of form.marked) if (id !== form.target) marks.push({ songs: [id], set: { [form.mark]: false } });
            marks.push({ songs: [form.target], set: { ...(form.marked.includes(form.target) ? {} : { [form.mark]: true }), albumPicture: form.cover } });
        } else if (form.covers && form.cover === undefined) {
            const shown = form.covers.find((found) => found.id === form.albumCover);
            const kept = form.marked.length === 1 && shown.songs.some((song) => song.id === form.marked[0]);
            if (!kept && (form.marked.length || shown !== form.covers[0])) {
                for (const id of form.marked) if (id !== shown.id) marks.push({ songs: [id], set: { [form.mark]: false } });
                if (!form.marked.includes(shown.id)) marks.push({ songs: [shown.id], set: { [form.mark]: true } });
            }
            // The picture goes with a mark that moves. Under a mark that stays, it is taken away here.
            if (form.picture && !form.showsPicture && (kept || form.picture === shown.id)) marks.push({ songs: [form.picture], set: { albumPicture: "" } });
        }
        if (!Object.keys(set).length && !ordered && !titles.length && !marks.length) return cancelTags();
        tagBusy = true;
        form.element.classList.add("saving");
        try {
            // One request, so the fields and the new order are one step of the Mac's Undo.
            const body = {};
            body.edits = [];
            if (Object.keys(set).length) body.edits.push({ songs: form.ids, set, album: form.ids.length > 1 });
            for (const [id, title] of titles) body.edits.push({ songs: [id], set: { title } });
            body.edits.push(...marks);
            if (!body.edits.length) delete body.edits;
            if (ordered) body.order = form.order;
            const answer = await api("/api/tags", body, 120000);
            afterTags(answer);
        } catch (error) {
            if (tagForm === form) drawTagError(error.message);
        } finally {
            tagBusy = false;
            form.element.classList.remove("saving");
        }
    }

    async function undoTags() {
        // Titles that a wand cleaned up go back first, before the last save.
        if (tagForm?.titleHistory?.length) {
            const last = tagForm.titleHistory.pop();
            tagForm.titles = last.titles;
            tagForm.originals = last.originals;
            drawTagTitles(tagForm);
            drawTagUndo();
            return;
        }
        if (!tagCanUndo || tagBusy) return;
        tagBusy = true;
        try {
            afterTags(await api("/api/tags/undo", {}, 120000));
        } catch (error) {
            report(`tags undo: ${error.message}`);
        } finally {
            tagBusy = false;
        }
    }

    /** What a save or an undo did: the lists are drawn again, with the songs that failed marked. */
    function afterTags(answer) {
        tagVersion += 1;
        tagCanUndo = answer.canUndo;
        drawTagUndo();
        tagFailures.clear();
        for (const failed of answer.failed ?? []) tagFailures.set(failed.id, failed.error);
        cancelTags();
        loadSongs();
        if (!$("files").hidden) loadFiles(scrollY);
    }

    document.addEventListener("keydown", (event) => {
        const active = document.activeElement;
        const typing = active && (active.matches("input, textarea, select") || active.isContentEditable);
        // Escape with a menu of the fields open closes only the menu, which the browser does.
        if (event.key === "Escape" && tagForm && !typing) return tagForm.element.querySelector(":popover-open") ? undefined : cancelTags();
        if (event.key.toLowerCase() !== "z" || !(event.metaKey || event.ctrlKey) || event.shiftKey || event.altKey || typing) return;
        if (!tagCanUndo && !tagForm?.titleHistory?.length) return;
        event.preventDefault();
        undoTags();
    });

    // MARK: Analyze

    /** Analyze in the heading of Recent songs: the run that asks the Mac for keys one song at a time. */
    let analyzeRun = null;
    /** Songs that a run asked about, which aren't asked again while the page is open, even without a key. */
    const keysAsked = new Set();
    const keyMissing = (item) => !parseKey(item.key) && !keysAsked.has(item.id);

    /** The key pill of a recent song, a faint dot while it has none, or a spinner while Analyze reads it. */
    /** The key whose name is the widest in the font of the lists, measured once. */
    let widestKey = null;
    function widestKeyName() {
        if (widestKey) return widestKey;
        const probe = document.createElement("span");
        probe.className = "key-press";
        probe.style.cssText = "position:absolute;visibility:hidden;left:-9999px";
        document.body.append(probe);
        let best = { pitch: 8, minor: true }, width = 0;
        for (const minor of [false, true]) {
            for (let pitch = 0; pitch < 12; pitch++) {
                probe.replaceChildren(keyName({ pitch, minor }));
                const w = probe.getBoundingClientRect().width;
                if (w > width) { width = w; best = { pitch, minor }; }
            }
        }
        probe.remove();
        widestKey = best;
        return best;
    }

    /** A song's key in a list: no background, in a column as wide as the widest key, so every key starts on one line. */
    function keyPress(key, className = "") {
        const span = document.createElement("span");
        span.className = `key-press ${className}`;
        const widest = keyName(widestKeyName());
        widest.classList.add("tpl");
        widest.setAttribute("aria-hidden", "true");
        span.append(widest, keyName(key));
        return span;
    }

    function drawSongKey(pills, item, fresh = false) {
        const key = parseKey(item.key);
        if (key) {
            pills.replaceChildren(keyPress(key, fresh ? "fresh" : ""));
            return;
        }
        if (keysAsked.has(item.id) && analyzeRun?.reading !== item.id) return pills.replaceChildren();
        const mark = document.createElement("span");
        mark.className = analyzeRun?.reading === item.id ? "key-reading" : "key-waiting";
        mark.setAttribute("role", "img");
        mark.setAttribute("aria-label", "Key not found yet");
        pills.replaceChildren(mark);
    }

    function redrawSongKey(item, fresh = false) {
        const pills = $("songs").querySelector(`[data-id="${CSS.escape(item.id)}"] .pills`);
        if (pills) drawSongKey(pills, item, fresh);
    }

    /** Analyze shows while a recent song has no key, and turns into "3 of 12" with a ✕ while it runs. */
    function drawAnalyze() {
        const button = $("songs-analyze");
        if (analyzeRun) {
            const fill = document.createElement("span");
            fill.className = "fill";
            fill.style.width = `${(analyzeRun.done / Math.max(analyzeRun.total, 1)) * 100}%`;
            const text = document.createElement("span");
            text.className = "text";
            text.textContent = `${analyzeRun.done} of ${analyzeRun.total}`;
            button.replaceChildren(fill, text, icon("xmark"));
            button.setAttribute("aria-label", "Stop analysis");
            button.hidden = false;
            return;
        }
        button.replaceChildren("Analyze");
        button.setAttribute("aria-label", "Analyze keys");
        button.hidden = !songs.some(keyMissing);
    }

    $("songs-analyze").onclick = () => {
        if (analyzeRun) {
            analyzeRun.stopped = true;
            const reading = songs.find((item) => item.id === analyzeRun.reading);
            analyzeRun = null;
            if (reading) redrawSongKey(reading);
            return drawAnalyze();
        }
        analyzeSongs();
    };

    /** Asks the Mac for the key of each recent song without one, one at a time; the Mac listens to a song it has no key for. */
    async function analyzeSongs() {
        const run = { total: songs.filter(keyMissing).length, done: 0, reading: null, stopped: false };
        analyzeRun = run;
        drawAnalyze();
        for (;;) {
            const item = songs.find(keyMissing);
            if (!item || run.stopped) break;
            // Recents can list more songs while the run goes on.
            run.total = run.done + songs.filter(keyMissing).length;
            run.reading = item.id;
            redrawSongKey(item);
            drawAnalyze();
            try {
                const found = await api("/api/key", { song: item.id }, 60000);
                item.key = found.key ?? item.key;
                item.bpm = item.bpm ?? found.bpm;
            } catch (error) {
                // A Mac that went away ends the run; a song that is no longer there is left without a key.
                if (error.message === UNREACHABLE) break;
            }
            keysAsked.add(item.id);
            if (run.stopped) return redrawSongKey(item, true);
            run.reading = null;
            run.done += 1;
            redrawSongKey(item, true);
            drawAnalyze();
        }
        if (analyzeRun === run) analyzeRun = null;
        drawAnalyze();
    }

    /** Recents without songs: a line that says why. */
    function songsEmpty(text) {
        const empty = document.createElement("div");
        empty.className = "empty";
        empty.textContent = text;
        $("songs").replaceChildren(empty);
    }

    /** The name of the Mac that answered last on this phone, for the pill while it doesn't answer. */
    const MAC_KEY = "muskey:mac";
    function rememberedMac() {
        try {
            return localStorage.getItem(MAC_KEY) || "Mac";
        } catch {
            return "Mac";
        }
    }
    function rememberMac(name) {
        try {
            if (name && localStorage.getItem(MAC_KEY) !== name) localStorage.setItem(MAC_KEY, name);
        } catch {}
    }

    /** The line in the song view while the Mac doesn't answer, which stays until the Mac answers again. */
    function showOffline() {
        $("song-error").textContent = UNREACHABLE;
        $("song-error").hidden = false;
    }

    /** A song of Recents plays on the Mac, and the song view opens on it once it plays. */
    async function playSong(item, row) {
        if (row.classList.contains("working")) return;
        preferPhone();
        clearFailures();
        const artist = row.querySelector(".song-artist");
        const asked = ++songAsked;
        try {
            await follow(await api("/api/play", { song: item.id }), row);
            await refreshState();
            if (asked === songAsked) openSong();
        } catch (error) {
            if (error.message === "Stopped") return;
            progress(row, null);
            row.classList.add("failed");
            artist.dataset.artist = artist.textContent;
            artist.textContent = error.message;
            setTimeout(() => {
                row.classList.remove("failed");
                artist.textContent = artist.dataset.artist;
            }, 6000);
        }
    }

    /** When the Mac stopped answering: it sleeps, Muskey quit, or the network is gone. The song view then stops its
     * playhead and says so, and everything comes back with the next answer. */
    let offlineSince = 0;
    let missed = 0;
    /** The newest request for the state, and the newest one whose answer showed. An answer to a request older than
     * the one that showed is dropped, or it would move the playhead back. Answers that come later than the next request
     * still show, so that a network slower than the polls doesn't drop every answer. */
    let stateAsked = 0;
    let stateShown = 0;
    /** Requests for the state that haven't come back, so that the polls don't pile up on a slow network. */
    let stateWaiting = 0;

    async function refreshState() {
        const asked = performance.now();
        const mine = ++stateAsked;
        stateWaiting++;
        try {
            // The song view asks with view=song, which loads the stems model on the Mac for a tap on an instrument. The
            // Mac answers this at once, so 5 seconds without an answer already count as a miss.
            const next = await api(open ? "/api/state?view=song" : "/api/state", undefined, 5000).finally(() => stateWaiting--);
            if (mine < stateShown) return;
            stateShown = mine;
            // An answer to a request sent before the last play, pause or seek doesn't know about it yet.
            if (asked < transportAt && state && next.title === state.title) {
                next.playing = state.playing;
                next.position = macPosition();
            } else if (tapped && performance.now() < tapped.until && next.title === state?.title && next.playing !== tapped.playing) {
                // A player can take a second to pause or play, and macOS reports it half a second later still, so the
                // phone keeps what was tapped there until the Mac agrees or the time is up.
                next.playing = tapped.playing;
                next.position = macPosition();
            } else if (tapped && next.playing === tapped.playing) {
                tapped = null;
            }
            if (asked < bpmAt && state && next.title === state.title) next.bpm = state.bpm;
            // The same for a Like or a Dislike that the Mac hasn't answered yet.
            if ((judging || asked < judgedAt) && state && next.title === state.title && next.preset === state.preset) next.verdict = state.verdict;
            state = next;
            if (output === "phone" && state.recordingDenied) {
                // Another app plays the song, and Muskey can't record it, so the phone would play silence.
                player.stop();
                output = "mac";
                drawOutput();
                // The Mac forgets this phone at once, so a song tapped next can play on it.
                api("/api/leave", {}).catch(() => {});
                failIcon($("output-button"), new Error("Muskey isn't allowed to record the sound of other apps. Allow it on the Mac in System Settings > Privacy & Security > Screen & System Audio Recording"));
            }
            // A pause that the Mac never made, or a play from the Mac, brings the phone's sound back.
            if (state.playing) player.release();
            stateAt = performance.now();
            watchRewinds();
        } catch {
            if (mine < stateShown) return;
            // Two answers in a row have to be missing, since one can be lost on a weak network.
            if (++missed < 2 || offlineSince) return;
            offlineSince = performance.now();
            // The pill shows also when the Mac never answered since the page opened, with the name it had last time.
            $("mac").hidden = false;
            if (!state) $("mac-name").textContent = rememberedMac();
            $("mac").classList.add("offline");
            document.documentElement.classList.add("offline");
            showOffline();
            if (!songs.length) songsEmpty(UNREACHABLE);
            return;
        }
        missed = 0;
        if (offlineSince) {
            offlineSince = 0;
            document.documentElement.classList.remove("offline");
            $("song-error").hidden = true;
        }
        // Recents that couldn't load while the Mac was away load now, and again every 10 seconds while they fail.
        if (songsFailed && performance.now() - songsAskedAt > 10000) loadSongs();
        $("mac").hidden = false;
        $("mac").classList.remove("offline");
        $("mac-name").textContent = state.mac;
        rememberMac(state.mac);
        drawNow();
        markPreset();
        drawWork();
        drawNowPlaying();
        // A recording that starts on the Mac takes the song view's place, as it takes the HUD's.
        if (open && state.mic) openRecord();
        if (open) drawSong();
        drawRecord();
        if (state.mic && !recordPoll) pollRecord();
    }

    // MARK: Rewinds

    /** The Mac's output steps back in the song with a backspin once stems or lyrics are ready. The phone asks every
     * 200 ms while that is coming, since the usual 1.5 s would spin the record long after the scratch is heard. */
    let rewindsSeen = null;
    let askSoonUntil = 0;
    let askSoon = null;
    function watchRewinds() {
        if (state.rewindSoon) askSoonUntil = performance.now() + 2000;
        if (open && performance.now() < askSoonUntil && !askSoon) askSoon = setTimeout(() => { askSoon = null; refreshState(); }, 200);
        const rewinds = state.rewinds || 0;
        if (rewindsSeen != null && rewinds > rewindsSeen && open) {
            // The phone plays the Mac's sound a little later, so the record spins back when the scratch is heard here.
            const wait = (output === "phone" ? player.lag() : 0) - (state.rewindAgo || 0);
            if (wait > -1) setTimeout(spinBack, Math.max(0, wait * 1000));
        }
        rewindsSeen = rewinds;
    }

    /** Turns the disc back fast, slowing to a stop like the HUD's record, with "Rewinding" over the dimmed cover. */
    let discBack = 0;
    let rewindingTimer = null;
    function spinBack() {
        const record = $("cover-wrap");
        const disc = record.querySelector(".disc");
        record.classList.add("rewinding");
        clearTimeout(rewindingTimer);
        rewindingTimer = setTimeout(() => record.classList.remove("rewinding"), 1500);
        if (matchMedia("(prefers-reduced-motion: reduce)").matches || !disc.animate) return;
        // The turn back adds to the spin, so the disc carries on from the angle where the backspin left it.
        const from = discBack % 360;
        discBack = from - 468;
        disc.animate([{ rotate: `${from}deg` }, { rotate: `${discBack}deg` }], { duration: 900, easing: "cubic-bezier(0.12, 0.8, 0.3, 1)" });
        disc.style.rotate = `${discBack}deg`;
    }

    // MARK: Now Playing on the phone

    /** What the phone shows on its lock screen and in Control Center while it plays the Mac's sound: the song, its
     * cover and its position. The buttons there play, pause and move the song on the Mac. */
    let sessionSong = null;
    function drawNowPlaying() {
        const session = navigator.mediaSession;
        if (!session || typeof MediaMetadata !== "function" || !state) return;
        const song = `${state.title}\n${state.artist}\n${Boolean(state.cover)}`;
        if (song !== sessionSong) {
            sessionSong = song;
            // The cover of the song that plays now, whatever the query says: the query only makes a new song a new URL.
            const artwork = state.cover
                ? [{ src: new URL(`/api/nowcover?song=${encodeURIComponent(state.title || "")}`, location.href).href, sizes: "512x512", type: "image/jpeg" }]
                : [{ src: new URL("/icon-512.png", location.href).href, sizes: "512x512", type: "image/png" }];
            try {
                session.metadata = state.title ? new MediaMetadata({ title: state.title, artist: state.artist || "", artwork }) : null;
            } catch {
                // A browser that refuses the artwork shows the page's title instead.
            }
        }
        session.playbackState = !state.title ? "none" : state.playing ? "playing" : "paused";
        const duration = songDuration();
        const position = macPosition();
        if (!session.setPositionState || !(duration > 0) || position == null) return;
        try {
            const heard = position - (output === "phone" ? player.lag() : 0);
            session.setPositionState({ duration, position: Math.min(duration, Math.max(0, heard)), playbackRate: state.speed || 1 });
        } catch {
            // A position past the end, or a rate of 0, is refused, and the last one stays.
        }
    }

    /** Play or pause from this phone: the sound on the phone stops at once and the glyphs change at once, and the Mac
     * catches up. A player like Spotify can take a second to pause, and its last second would otherwise still play here. */
    function setPlaying(playing, fromPage = true) {
        if (!state) return;
        if (fromPage) pageTapAt = performance.now();
        if (playing) player.release();
        else player.hold();
        tapped = { playing, until: performance.now() + 3000 };
        state.position = macPosition();
        state.playing = playing;
        stateAt = performance.now();
        drawTransport();
        drawNowPlaying();
        return transport({ action: playing ? "play" : "pause" });
    }

    /** A button on the lock screen or in Control Center, sent to the Mac like the same button on the page. Chromium
     * sends Play or Pause by itself when the page's sound stops or starts, which would undo a tap on the page and then
     * play and pause in a loop, so those two are left out for a moment after a tap. */
    function sessionAction(action, seconds) {
        if (!state) return;
        if (action === "play" || action === "pause") {
            if (performance.now() - pageTapAt < 1500) return report(`media session: ${action} ignored after a tap on the page`, "debug");
            return setPlaying(action === "play", false);
        }
        // The lock screen's scrubber stays where it was dragged to, instead of going back until the Mac answers.
        if (seconds != null) {
            state.position = seconds;
            stateAt = performance.now();
        }
        drawNowPlaying();
        transport(seconds == null ? { action } : { action, seconds });
    }
    if (navigator.mediaSession) {
        const handlers = {
            play: () => sessionAction("play"),
            pause: () => sessionAction("pause"),
            seekbackward: () => sessionAction("back"),
            seekforward: () => sessionAction("forward"),
            seekto: (details) => details.seekTime != null && sessionAction("seek", Math.max(0, details.seekTime)),
        };
        for (const [name, handler] of Object.entries(handlers)) {
            try {
                navigator.mediaSession.setActionHandler(name, handler);
            } catch {
                // The browser doesn't offer this button.
            }
        }
    }

    /** The player, the key and the tempo that the Mac plays. The song view leaves out the two that its rows show. */
    function nowPills(target, full = true) {
        target.replaceChildren();
        if (state.app) target.append(pill(state.app));
        if (state.listening) target.append(pill("Listening", "listening"));
        if (!full) return;
        const key = parseKey(state.key);
        if (key) {
            const heardKey = heardOf(key, state.shift, state.relative);
            const content = document.createElement("span");
            content.style.display = "inline-flex";
            content.style.gap = "4px";
            content.append(keyName(heardKey));
            if (state.shift) {
                const badge = document.createElement("span");
                badge.className = "shift";
                badge.textContent = shown(state.shift);
                content.append(badge);
            }
            target.append(pill(content, state.shift || state.relative ? "honey" : ""));
        }
        if (state.bpm) target.append(pill(`${Math.round(state.bpm * state.speed)} BPM`, state.speed < 0.999 ? "slower" : state.speed > 1.001 ? "faster" : ""));
    }

    let nowCover;
    function drawNow() {
        if (state?.mic) {
            // A recording shows on the Now playing row, which opens it.
            $("now").disabled = false;
            $("now-chevron").hidden = false;
            $("now-open-in").hidden = true;
            setText($("now-title"), "Recording");
            setText($("now-artist"), state.mic.device || "");
            const pills = $("now-pills");
            const heard = state.mic.paused ? "Paused" : KIND_TITLES[state.mic.heard] ?? "Waiting";
            pills.replaceChildren(pill(`${recordClock(state.mic.seconds)} · ${heard}`, "recording"));
            const key = parseKey(state.mic.key);
            if (key) pills.append(pill(keyName(key)));
            if (nowCover !== "mic") {
                nowCover = "mic";
                $("now-cover").replaceChildren(cover(null));
            }
            return;
        }
        const playing = Boolean(state?.title);
        $("now").disabled = !playing;
        $("now-chevron").hidden = !playing;
        $("now-open-in").hidden = !playing;
        setText($("now-title"), playing ? state.title : "Nothing playing");
        setText($("now-artist"), playing ? state.artist || "" : "");
        if (playing) nowPills($("now-pills"));
        else $("now-pills").replaceChildren();
        const source = state?.cover ? `/api/nowcover?song=${encodeURIComponent(state.title || "")}` : null;
        if (source !== nowCover) {
            nowCover = source;
            $("now-cover").replaceChildren(cover(source));
        }
    }

    // MARK: Open in

    /** The ↗ of a row, which opens the Open in sheet of its song, album or artist. A span, since the row is a button,
     * and a tap on it leaves the row's own tap alone. `ask` names the item for `/api/links`. */
    function openInButton(ask) {
        const button = document.createElement("span");
        button.className = "open-in-button";
        button.setAttribute("role", "button");
        button.setAttribute("aria-label", "Open in");
        button.append(icon("arrow.up.right"));
        button.addEventListener("click", (event) => {
            event.preventDefault();
            event.stopPropagation();
            showOpenIn(ask);
        });
        return button;
    }

    let openInAsked = 0;
    let openInTimer = null;

    /** The sheet with the item on other sites: the song, its album and its artist, as the Mac names them. While
     * Noiseblend looks for their pages on the Mac, the sheet asks again a few times and shows the pages in place of the
     * searches. */
    async function showOpenIn(ask) {
        const asked = ++openInAsked;
        clearTimeout(openInTimer);
        $("open-in-list").replaceChildren();
        $("open-in-error").hidden = true;
        $("open-in").hidden = false;
        await loadOpenIn(ask, asked, 0);
    }

    function closeOpenIn() {
        openInAsked++;
        clearTimeout(openInTimer);
        $("open-in").hidden = true;
    }

    async function loadOpenIn(ask, asked, tries) {
        let answer;
        try {
            answer = await api(`/api/links?${new URLSearchParams(ask)}`);
        } catch (error) {
            // Links that were shown stay when a later ask fails.
            if (asked !== openInAsked || $("open-in-list").childElementCount) return;
            $("open-in-error").textContent = error.message;
            $("open-in-error").hidden = false;
            return;
        }
        if (asked !== openInAsked) return;
        drawOpenIn(answer.sections ?? []);
        if (answer.pending && tries < 3) openInTimer = setTimeout(() => loadOpenIn(ask, asked, tries + 1), 1500);
    }

    function drawOpenIn(sections) {
        $("open-in-list").replaceChildren(...sections.map((section) => {
            const group = document.createElement("div");
            const label = document.createElement("div");
            label.className = "settings-label";
            label.textContent = section.title;
            const card = document.createElement("div");
            card.className = "card";
            card.append(...section.links.filter((link) => /^https?:\/\//.test(link.url)).map((link) => {
                const row = document.createElement("a");
                row.className = "row open-row out-row";
                row.href = link.url;
                row.target = "_blank";
                row.rel = "noopener noreferrer";
                const name = document.createElement("span");
                name.className = "grow";
                name.textContent = link.title;
                row.append(icon(link.search ? "magnifyingglass" : "arrow.up.right"), name);
                return row;
            }));
            group.append(label, card);
            return group;
        }));
    }

    $("open-in-close").onclick = closeOpenIn;
    $("open-in").addEventListener("click", (event) => {
        if (event.target === $("open-in")) closeOpenIn();
    });
    $("open-in-song").onclick = () => showOpenIn({ kind: "now" });
    $("now-open-in").addEventListener("click", (event) => {
        event.preventDefault();
        event.stopPropagation();
        showOpenIn({ kind: "now" });
    });

    // MARK: Song view

    function show(view) {
        for (const name of ["home", "files", "song", "record"]) $(name).hidden = view !== name;
        scrollTo(0, 0);
        drawInstall();
    }

    let songCover;
    function openSong() {
        if (!state?.title) return;
        open = true;
        closeSheet();
        clearFailures();
        shift = state.shift;
        relative = state.relative;
        ringRelatives = ringRelative = relative;
        speed = state.speed;
        muted = new Set(state.mutedStems || []);
        volumes = { ...(state.stemVolumes || {}) };
        keeps = keepsOf(state);
        touched = 0;
        songCover = undefined;
        shared = null;
        pickedEnd = null;
        setDock(0, false);
        drawSong();
        drawAll();
        if ($("song").hidden) {
            leftAt = scrollY;
            offerGestures();
        }
        show("song");
        if (history.state?.song !== true) history.pushState({ song: true }, "");
        measureDock();
        startFrames();
    }

    /** How far the list that opened the song was scrolled. */
    let leftAt = 0;

    /** Back to the view that opened the song: the home view or the files of the Mac. */
    function closeSong() {
        open = false;
        // The home view's card wasn't asked about while the song showed.
        if (Date.now() - work.askedAt > 4000) work.askedAt = 0;
        closeSheet();
        setDock(0, false);
        // The list that opened the song is where it was left, not back at its top.
        const scroll = leftAt;
        leftAt = 0;
        if (history.state?.files === true) {
            show("files");
            return scrollTo(0, scroll);
        }
        show("home");
        scrollTo(0, scroll);
        loadSongs();
    }

    // The marks of the sites whose links Muskey opens, drawn here rather than fetched.
    const SOURCE_MARKS = {
        spotify: `<svg viewBox="0 0 26 26" aria-hidden="true"><rect width="26" height="26" fill="#1ed760"/><g fill="none" stroke="#000" stroke-linecap="round"><path d="M6.6 9.6c4.4-1.4 9.4-1 13 1.1" stroke-width="2.3"/><path d="M7.4 13.3c3.7-1.1 7.8-.7 10.8 1" stroke-width="1.9"/><path d="M8.2 16.7c3-.8 6.2-.5 8.5.9" stroke-width="1.6"/></g></svg>`,
        youtube: `<svg viewBox="0 0 26 26" aria-hidden="true"><rect width="26" height="26" fill="#ff0033"/><path d="M10.4 8.6v8.8l7.2-4.4z" fill="#fff"/></svg>`,
    };
    // The ring's colour for each source; another app's comes from its icon.
    const SOURCE_RINGS = { spotify: "#1ed760", youtube: "#ff0033", file: "rgb(228 88 96)", link: "rgb(228 88 96)" };

    /** The badge on the cover and the colour of its ring, drawn again only when the source changes. */
    function drawSource() {
        const wrap = $("cover-wrap");
        const badge = $("source-badge");
        wrap.classList.toggle("listening", Boolean(state.listening));
        const kind = state.source || "";
        const key = kind === "app" ? `app:${state.sourceApp}` : kind;
        if (badge.dataset.key === key) return;
        badge.dataset.key = key;
        badge.replaceChildren();
        wrap.style.setProperty("--ring", SOURCE_RINGS[kind] || "rgb(228 88 96)");
        if (SOURCE_MARKS[kind]) {
            badge.innerHTML = SOURCE_MARKS[kind];
        } else if (kind === "app" && state.sourceApp) {
            const image = document.createElement("img");
            image.alt = "";
            image.onload = () => {
                const color = iconColor(image);
                if (color && badge.dataset.key === key) wrap.style.setProperty("--ring", color);
            };
            image.onerror = () => {
                badge.hidden = true;
            };
            image.src = `/api/appicon/${encodeURIComponent(state.sourceApp)}`;
            badge.append(image);
        }
        badge.hidden = !badge.firstChild;
    }

    /** The most colourful tone of an app's icon, for its ring: each pixel counts by how saturated it is. */
    function iconColor(image) {
        try {
            const canvas = document.createElement("canvas");
            canvas.width = canvas.height = 24;
            const context = canvas.getContext("2d", { willReadFrequently: true });
            context.drawImage(image, 0, 0, 24, 24);
            const pixels = context.getImageData(0, 0, 24, 24).data;
            let r = 0, g = 0, b = 0, total = 0;
            for (let i = 0; i < pixels.length; i += 4) {
                if (pixels[i + 3] < 200) continue;
                const max = Math.max(pixels[i], pixels[i + 1], pixels[i + 2]), min = Math.min(pixels[i], pixels[i + 1], pixels[i + 2]);
                const weight = max ? ((max - min) / max) ** 2 : 0;
                r += pixels[i] * weight;
                g += pixels[i + 1] * weight;
                b += pixels[i + 2] * weight;
                total += weight;
            }
            return total > 1 ? `rgb(${Math.round(r / total)} ${Math.round(g / total)} ${Math.round(b / total)})` : null;
        } catch {
            return null;
        }
    }

    function drawSong() {
        drawRecordingSong();
        drawOpenInSong();
        const song = `${state.title}\n${state.artist}`;
        if (song !== zoomSong) {
            zoomSong = song;
            zoom = 1;
            zoomAnimation = null;
            autoZoomed = false;
        }
        // The Song title setting picks one of these places, and the others stay hidden.
        const title = state.title || "Nothing playing", artist = state.artist || "";
        for (const id of ["song-title", "bar-title", "disc-title", "groove-title"]) setText($(id), title);
        for (const id of ["song-artist", "bar-artist", "disc-artist", "groove-artist"]) setText($(id), artist);
        // The song that a skip asked for came, and the record and the title come in with it.
        if (flight?.sent && song !== flight.song) land(flight);
        drawSource();
        const source = state.cover ? `/api/nowcover?song=${encodeURIComponent(state.title || "")}` : null;
        if (source !== songCover) {
            songCover = source;
            drawCover(source);
        }
        drawVerdict();
        drawTranscribePill();
        if ((state.separating ?? null) !== drawnSeparating || stemsKey() !== drawnStems) drawStems();
        syncAccurate();
        if ((state.bpm ?? null) !== drawnBPM) drawSpeed();
        drawSaveAndNotes();
        drawTransport();
        drawOutput();
        // The Mac's state wins, unless a change was just made here and the Mac hasn't applied it yet.
        if (Date.now() - touched > 3000) {
            const stems = new Set(state.mutedStems || []);
            const levels = state.stemVolumes || {};
            const sameLevels = shownStems().every((s) => Math.abs((levels[s.name] ?? 1) - volumeOf(s.name)) < 0.001);
            const kept = keepsOf(state);
            const changed = shift !== state.shift || relative !== state.relative || Math.abs(speed - state.speed) > 0.001
                || stems.size !== muted.size || [...stems].some((name) => !muted.has(name)) || drawnKey !== (state.key ?? null) || !sameLevels
                || Object.keys(kept).some((name) => kept[name] !== keeps[name]);
            shift = state.shift;
            relative = state.relative;
            speed = state.speed;
            muted = stems;
            volumes = { ...levels };
            keeps = kept;
            if (changed) drawAll();
        }
    }

    /** The cover as the record's label, as the whole disc for the On cover title, and as the colours of the glow. */
    function drawCover(source) {
        $("song-cover").replaceChildren(cover(source, true));
        const record = $("cover-wrap");
        record.style.setProperty("--cover", source ? `url("${source}")` : "none");
        record.classList.toggle("no-cover", !source);
        const glow = $("glow");
        glow.classList.remove("on");
        if (!source) return;
        const image = new Image();
        image.onload = () => {
            const colors = coverColors(image);
            if (songCover !== source || !colors) return;
            glow.style.setProperty("--c1", colors[0]);
            glow.style.setProperty("--c2", colors[1]);
            glow.classList.add("on");
        };
        image.src = source;
    }

    /** The cover's most colourful tone and its average tone, for the glow behind the record. */
    function coverColors(image) {
        const tones = coverTones(image);
        if (!tones) return null;
        const css = ([r, g, b]) => `rgb(${r} ${g} ${b})`;
        return [css(tones.vivid), css(tones.average)];
    }

    /** The cover's most colourful tone and its average tone, as sRGB channels from 0 to 255. Each pixel counts by the
     * square of its saturation times its brightness, so a grey cover falls back to its average. */
    function coverTones(image) {
        try {
            const canvas = document.createElement("canvas");
            canvas.width = canvas.height = 16;
            const context = canvas.getContext("2d", { willReadFrequently: true });
            context.drawImage(image, 0, 0, 16, 16);
            const pixels = context.getImageData(0, 0, 16, 16).data;
            const vivid = [0, 0, 0, 0], plain = [0, 0, 0, 0];
            for (let i = 0; i < pixels.length; i += 4) {
                const [r, g, b] = [pixels[i], pixels[i + 1], pixels[i + 2]];
                const max = Math.max(r, g, b), min = Math.min(r, g, b);
                const weight = max ? ((max - min) / max) ** 2 * (max / 255) : 0;
                vivid[0] += r * weight;
                vivid[1] += g * weight;
                vivid[2] += b * weight;
                vivid[3] += weight;
                plain[0] += r;
                plain[1] += g;
                plain[2] += b;
                plain[3] += 1;
            }
            const tone = ([r, g, b, total]) => [Math.round(r / total), Math.round(g / total), Math.round(b / total)];
            const average = tone(plain);
            return { vivid: vivid[3] > 2 ? tone(vivid) : average, average };
        } catch {
            return null;
        }
    }

    function drawAll() {
        drawKeys();
        drawSpeed();
        drawStems();
        drawKeeps();
        drawSaveAndNotes();
    }

    /** The locks: Lock key as the red key under the title, and Lock tempo and Lock instruments at the end of the
     *  Tempo and Instruments heads. Those two show while what they lock is changed, which is when the reset button
     *  shows, or while they are on, so they can be turned off with nothing changed. */
    function drawKeeps() {
        for (const [id, name] of KEEPS) $(id).setAttribute("aria-pressed", String(keeps[name]));
        drawKeyRow();
        $("keep-tempo").hidden = $("speed-reset").hidden && !keeps.keepTempo;
        $("keep-instruments").hidden = $("play-all").hidden && !keeps.keepInstruments;
    }

    // MARK: Key

    /** The song's key that the ring shows, which a new song or a listen changes. */
    let drawnKey = null;
    const SVG = "http://www.w3.org/2000/svg";

    function svgElement(name, attributes = {}) {
        const element = document.createElementNS(SVG, name);
        for (const [attribute, value] of Object.entries(attributes)) element.setAttribute(attribute, value);
        return element;
    }

    /** A key's name for the ring, with its sharp or flat faded and a small m for minor, as the HUD writes it. */
    function ringName(face, key) {
        const name = document.createElement("span");
        face.append(name);
        for (const character of tonic(key)) {
            const part = document.createElement("span");
            if ("♯♭".includes(character)) part.className = "acc";
            part.textContent = character;
            name.append(part);
        }
        if (key.minor) {
            const m = document.createElement("span");
            m.className = "m";
            m.textContent = "m";
            name.append(m);
        }
    }

    /**
     * The ring shows the relatives instead of the song's mode, after a flick on it or once a relative key is picked.
     * A tap picks a key in the mode that the ring shows.
     */
    let ringRelatives = false;
    let ringRelative = false;

    /**
     * A key's slice of the ring as its card draws it, around the middle of the band at 132 with up pointing outwards:
     * a twelfth of the ring between the radii 113 and 151.
     */
    const CARD_SLICE = cardSlice(1, 1);

    /** A key's slice as a card draws it, `width` of a twelfth of the ring wide and `thickness` of the band, which is
     * narrower and thinner while the ring opens for the record (`openRing`). */
    function cardSlice(width, thickness) {
        const half = (Math.PI / 12) * width, middle = 132;
        const outer = (middle + 19 * thickness).toFixed(2), inner = (middle - 19 * thickness).toFixed(2);
        const at = (radius, angle) => `${(radius * Math.sin(angle)).toFixed(2)} ${(middle - radius * Math.cos(angle)).toFixed(2)}`;
        return `M${at(outer, -half)}A${outer} ${outer} 0 0 1 ${at(outer, half)}L${at(inner, half)}A${inner} ${inner} 0 0 0 ${at(inner, -half)}Z`;
    }

    /** SwiftUI's spring(duration: 0.42, bounce: 0.28), which the HUD's keys flip with, as a CSS easing. */
    const FLIP_SPRING = (() => {
        const damping = 0.72, omega = (2 * Math.PI) / 0.42, damped = omega * Math.sqrt(1 - damping * damping), length = 0.75;
        const points = [];
        for (let i = 0; i <= 60; i++) {
            const t = (length * i) / 60;
            const x = 1 - Math.exp(-damping * omega * t) * (Math.cos(damped * t) + ((damping * omega) / damped) * Math.sin(damped * t));
            points.push(x.toFixed(4));
        }
        const easing = CSS.supports?.("transition-timing-function", "linear(0, 1)") ? `linear(${points.join(", ")})` : "cubic-bezier(0.3, 1.35, 0.6, 1)";
        return { duration: length * 1000, easing };
    })();
    /** The keys flip one after another, clockwise from the top, like on the HUD. */
    const FLIP_STAGGER = 22;

    /**
     * The circle of fifths, as the HUD's ring draws it: the song's key at the top with a dot, and a fifth up for each
     * step clockwise. The selected key is filled, keys a fourth or a fifth from it are red, keys a whole step from it
     * are sage, and the relative of the selected key is outlined. A song without a key shows the shifts in semitones.
     *
     * `flip` is true after a flick: every key turns over to the other mode, one after another clockwise from the top.
     */
    function drawKeys(flip = false) {
        drawnKey = state?.key ?? null;
        const key = original();
        if (relative !== ringRelative) ringRelatives = ringRelative = relative;
        if (!key) ringRelatives = false;
        const ring = $("fifths");
        const labels = $("ring-labels");
        ring.replaceChildren();
        labels.replaceChildren();
        const c = 153, r = 132, band = 19;
        const point = (radius, angle) => [c + Math.sin(angle) * radius, c - Math.cos(angle) * radius];
        const at = (radius, angle) => point(radius, angle).map((n) => n.toFixed(2)).join(" ");
        const slice = (mid, from, to) => {
            const half = Math.PI / 12;
            return `M${at(to, mid - half)}A${to} ${to} 0 0 1 ${at(to, mid + half)}L${at(from, mid + half)}A${from} ${from} 0 0 0 ${at(from, mid - half)}Z`;
        };
        const selected = fold(shift);
        /** The classes of a key at an offset, in the mode that the ring shows or in the other one. */
        const look = (offset, second) => {
            const inColumn = offset === selected;
            const classes = [];
            if (offset === 0 && !second) classes.push("orig");
            if (key ? inColumn && relative === second : inColumn) classes.push("sel");
            else if (inColumn) classes.push("partner");
            else {
                const steps = harmony(offset - shift);
                if (steps === 1) classes.push("h1");
                else if (steps === 2) classes.push("h2");
            }
            return classes;
        };
        const face = (offset, second, side) => {
            const element = document.createElement("span");
            element.className = ["face", side, ...look(offset, second)].join(" ");
            const shape = svgElement("svg", { class: "slice", viewBox: "-41 -24 82 48", "aria-hidden": "true" });
            shape.append(svgElement("path", { d: CARD_SLICE }));
            element.append(shape);
            const text = document.createElement("span");
            text.className = "text";
            element.append(text);
            if (key) {
                const transposed = transpose(key, offset);
                ringName(text, second ? relativeOf(transposed) : transposed);
            } else text.textContent = shown(offset);
            if (key && offset === 0 && !second) text.append(Object.assign(document.createElement("i"), { className: "odot" }));
            return element;
        };
        const shownSide = ringRelatives;
        const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;
        // One unit of the ring's 306 wide drawing, in pixels, for the push outwards while a key flips.
        const unit = (labels.offsetWidth || 306) / 306;
        for (let step = 0; step < 12; step++) {
            const angle = (step * Math.PI) / 6;
            const offset = fold(step * 7);
            const inColumn = offset === selected;
            // The slices of the SVG only catch the taps and the flicks; the keys that show are drawn over them.
            const slot = svgElement("g", { class: "rk", role: "button" });
            slot.append(svgElement("path", { d: slice(angle, r - band, r + band) }));
            if (key) {
                const transposed = transpose(key, offset);
                const name = shownSide ? relativeOf(transposed) : transposed;
                slot.setAttribute("aria-label", `${tonic(name)} ${name.minor ? "minor" : "major"}`);
            } else slot.setAttribute("aria-label", `${shown(offset)} semitones`);
            slot.setAttribute("aria-pressed", String(look(offset, shownSide).includes("sel")));
            slot.dataset.offset = String(inColumn ? shift : offset);
            slot.dataset.step = String(step);
            ring.append(slot);

            // Each key is a card in HTML, turned to face outwards, since Safari draws SVG flat when it turns in 3D.
            const [x, y] = point(r, angle);
            const card = document.createElement("span");
            card.className = "rs";
            card.style.left = `${((x / 306) * 100).toFixed(3)}%`;
            card.style.top = `${((y / 306) * 100).toFixed(3)}%`;
            const turn = `${step * 30}deg`;
            card.style.setProperty("--turn", turn);
            card.append(face(offset, shownSide, "face-front"));
            if (key) card.append(face(offset, !shownSide, "face-back"));
            labels.append(card);
            if (!flip) continue;
            const delay = step * FLIP_STAGGER;
            if (reduceMotion) {
                card.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 200, delay, easing: "ease-out", fill: "backwards" });
                continue;
            }
            // The card turns over on the line that touches the ring at its place, with its side nearest to the eye
            // swinging outwards, as if pushed from the middle of the disc, and lifts out a little on the way.
            const depth = `${(unit * 150).toFixed(0)}px`;
            const lift = `${(-7 * unit).toFixed(1)}px`;
            const place = `translate(-50%, -50%) rotate(${turn})`;
            card.style.zIndex = "1";
            card.animate(
                [
                    { transform: `${place} translateY(0px) perspective(${depth}) rotateX(-180deg)` },
                    { transform: `${place} translateY(${lift}) perspective(${depth}) rotateX(-90deg)`, offset: 0.5 },
                    { transform: `${place} translateY(0px) perspective(${depth}) rotateX(0deg)` },
                ],
                { duration: FLIP_SPRING.duration, easing: FLIP_SPRING.easing, delay, fill: "backwards" },
            ).finished.then(() => card.style.removeProperty("z-index"), () => {});
        }
        // The key row under the title, with the lock on its key.
        drawKeeps();
    }

    // MARK: Like and Dislike

    /** A Like or a Dislike is on its way to the Mac, and when the last one was answered. */
    let judging = false;
    let judgedAt = 0;

    /** Like and Dislike show while the Mac plays a song of a blend that it can judge. */
    function drawVerdict() {
        for (const [id, verdict] of [["like", "liked"], ["dislike", "excluded"]]) {
            $(id).hidden = !state?.judges;
            $(id).setAttribute("aria-pressed", String(state?.verdict === verdict));
        }
    }

    /** Likes or dislikes the song that plays in its blend, or takes that back. A disliked song never plays in the blend again,
     * and the Mac goes on with other songs. The button shows it at once, and goes back when the Mac refuses. */
    async function judge(verdict, button) {
        if (judging || !state?.judges) return;
        const { title, preset, verdict: before } = state;
        judging = true;
        navigator.vibrate?.(10);
        button.classList.remove("failed");
        state.verdict = before === verdict ? undefined : verdict;
        drawVerdict();
        try {
            await api("/api/presets/judge", { verdict });
        } catch (error) {
            if (state?.title === title && state.preset === preset) state.verdict = before;
            drawVerdict();
            failIcon(button, error);
        } finally {
            judging = false;
            judgedAt = performance.now();
        }
        refreshState();
    }

    $("like").onclick = () => judge("liked", $("like"));
    $("dislike").onclick = () => judge("excluded", $("dislike"));

    // MARK: Key row

    /** Lock key moves the next songs to the key that plays, so it turns on only once the key changed, and off at any time. */
    const canKeepKey = () => keeps.keepKey || Boolean(state?.key && (shift !== 0 || relative));

    function toggleKeepKey() {
        keeps = { ...keeps, keepKey: !keeps.keepKey };
        drawKeeps();
        live({ keepKey: keeps.keepKey });
    }

    /**
     * The row under the title: Key down, the key that plays and Key up, as on the iPhone. The key turns honey once it
     * changed, with the shift in a small badge on its top right edge, and red with a stronger red ring while Lock key is on.
     */
    function drawKeyRow() {
        const key = original();
        const changed = shift !== 0 || relative;
        $("key-row").hidden = $("key-steps").hidden = !state?.title;
        $("key-down").disabled = shift <= -12;
        $("key-up").disabled = shift >= 12;
        const circle = $("key-circle");
        circle.classList.toggle("changed", changed);
        circle.classList.toggle("locked", keeps.keepKey);
        const heard = key ? heardOf(key, shift, relative) : null;
        const face = $("key-face");
        if (heard) face.replaceChildren(keyName(heard));
        else face.replaceChildren(shown(shift));
        const badge = $("key-shift");
        badge.hidden = !heard || shift === 0;
        badge.textContent = shown(shift);
        const spoken = heard ? [longKeyName(heard), ...(shift ? [shown(shift)] : [])] : [`${shown(shift)} semitones`];
        if (keeps.keepKey) spoken.push("Locked");
        circle.setAttribute("aria-description", spoken.join(", "));
    }

    /**
     * Key down and Key up step a semitone as the finger lands, and a hold of 450 ms turns that step into an octave from
     * where the press found the key, or puts the key back and shakes when the octave would go past an octave from the
     * song's key. The key in the middle sets the song back to its key on a double tap, as the second tap lands, and turns
     * Lock key on or off on a hold; a tap alone does nothing. The faint row comes up while a finger is on any of its
     * buttons, and fades back 3 seconds after the last finger lifts.
     */
    function keyRowGestures() {
        const row = $("key-steps");
        let sleep = 0;
        const touched = (down) => {
            clearTimeout(sleep);
            if (down) row.classList.add("awake");
            else sleep = setTimeout(() => row.classList.remove("awake"), 3000);
        };
        const shake = (element) => {
            element.classList.remove("shake");
            void element.offsetWidth;
            element.classList.add("shake");
        };
        // Runs `press` as a finger lands and `hold` once it stays down 450 ms. The returned function says, on the click
        // after the lift, whether a press came before it; a click with none, from Enter, Space or a screen reader, acts
        // as a tap. A press that slid off never gets its click, so it counts only while its lift is under a second old.
        const presses = (button, press, hold) => {
            let timer = 0;
            let down = false;
            let pressed = false;
            let liftedAt = 0;
            button.addEventListener("pointerdown", (event) => {
                if (!event.isPrimary || event.button > 0 || button.disabled) return;
                down = true;
                pressed = true;
                liftedAt = 0;
                touched(true);
                press(event);
                clearTimeout(timer);
                timer = setTimeout(hold, 450);
            });
            const end = () => {
                clearTimeout(timer);
                if (!down) return;
                down = false;
                liftedAt = performance.now();
                touched(false);
            };
            for (const type of ["pointerup", "pointercancel", "pointerleave"]) button.addEventListener(type, end);
            button.addEventListener("contextmenu", (event) => event.preventDefault());
            return () => {
                const was = pressed && (liftedAt === 0 || performance.now() - liftedAt < 1000);
                pressed = false;
                return was;
            };
        };
        for (const [id, direction] of [["key-down", -1], ["key-up", 1]]) {
            const button = $(id);
            let from = null;
            const wasPressed = presses(
                button,
                () => {
                    from = shift;
                    setKey(shift + direction, relative);
                },
                () => {
                    if (from === null) return;
                    const target = from + 12 * direction;
                    if (Math.abs(target) > 12) {
                        setKey(from, relative);
                        return shake(button);
                    }
                    navigator.vibrate?.(10);
                    setKey(target, relative);
                },
            );
            button.addEventListener("click", () => {
                if (!wasPressed()) setKey(shift + direction, relative);
            });
        }
        const circle = $("key-circle");
        // The lift of a hold and a quick tap after it can read as two taps, so taps within a second of a hold don't count.
        let heldAt = -Infinity;
        let landedAt = -Infinity;
        let tappedAt = -Infinity;
        const reset = () => {
            if (shift === 0 && !relative) return;
            navigator.vibrate?.(10);
            setKey(0, false);
        };
        const wasPressed = presses(
            circle,
            () => {
                const now = performance.now();
                landedAt = now;
                if (now - tappedAt < 350 && now - heldAt > 1000) {
                    tappedAt = -Infinity;
                    landedAt = -Infinity;
                    reset();
                }
            },
            () => {
                heldAt = performance.now();
                landedAt = -Infinity;
                if (!canKeepKey()) return shake(circle);
                navigator.vibrate?.(10);
                toggleKeepKey();
            },
        );
        circle.addEventListener("pointerdown", () => circle.classList.add("down"));
        for (const type of ["pointerup", "pointercancel", "pointerleave"]) circle.addEventListener(type, () => circle.classList.remove("down"));
        circle.addEventListener("click", () => {
            // Enter or Space, which a screen reader sends too, resets at once.
            if (!wasPressed()) return reset();
            // A quick tap that isn't the second of a double tap is the first of the next one.
            const now = performance.now();
            tappedAt = now - landedAt < 300 ? now : -Infinity;
        });
    }

    /**
     * A tap on a key picks it. A flick up or down on any key turns every name over to the other mode, which the next
     * tap then picks from. On a song without a key, the ring has no other mode and a flick does nothing.
     */
    function ringGestures() {
        const ring = $("fifths");
        let start = null;
        let flicked = 0;
        let pressed = null;
        // A touch held still opens the key's menu, and its end picks nothing.
        let holdTimer = 0;
        let held = false;
        const release = () => {
            pressed?.classList.remove("down");
            pressed = null;
            clearTimeout(holdTimer);
        };
        ring.addEventListener("pointerdown", (event) => {
            const slot = event.target.closest(".rk");
            if (!event.isPrimary || !slot) return;
            start = { x: event.clientX, y: event.clientY, id: event.pointerId };
            held = false;
            pressed = $("ring-labels").children[Number(slot.dataset.step)];
            pressed?.classList.add("down");
            clearTimeout(holdTimer);
            holdTimer = setTimeout(() => {
                if (!start) return;
                held = true;
                const { x, y } = start;
                start = null;
                release();
                navigator.vibrate?.(10);
                openKeyMenu(x, y);
            }, 450);
        });
        ring.addEventListener("pointermove", (event) => {
            if (!start || event.pointerId !== start.id) return;
            const dx = event.clientX - start.x, dy = event.clientY - start.y;
            if (Math.hypot(dx, dy) >= 10) clearTimeout(holdTimer);
            if (Math.abs(dy) < 18 || Math.abs(dy) < Math.abs(dx) * 1.4) return;
            start = null;
            flicked = Date.now();
            release();
            if (!original()) return;
            ringRelatives = !ringRelatives;
            drawKeys(true);
        });
        const end = (event) => {
            if (start && event.pointerId === start.id) start = null;
            release();
        };
        ring.addEventListener("pointerup", end);
        ring.addEventListener("pointercancel", end);
        // A right click, and a long press where the browser sends one, opens the menu too.
        ring.addEventListener("contextmenu", (event) => {
            event.preventDefault();
            if (held) return;
            held = true;
            start = null;
            release();
            openKeyMenu(event.clientX, event.clientY);
        });
        ring.addEventListener("click", (event) => {
            const slot = event.target.closest(".rk");
            if (held) {
                held = false;
                return;
            }
            if (!slot || Date.now() - flicked < 500) return;
            setKey(Number(slot.dataset.offset), ringRelatives);
        });
    }

    /** The key's menu, under a long press on the ring. */
    let keyMenu = null;

    /** "A minor", as a menu row writes a key under its name. */
    const longKeyName = (key) => `${tonic(key)} ${key.minor ? "minor" : "major"}`;

    /**
     * A menu that a long press opens beside the finger: the key's menu and the tempo's menu. It opens while the finger
     * is still down, and a popover that closes by itself would close again when that finger lifts outside it. So this
     * one closes on the next touch outside it, or on Escape.
     */
    function holdMenu(label) {
        const menu = document.createElement("div");
        menu.className = "menu key-menu";
        menu.popover = "manual";
        menu.setAttribute("role", "menu");
        menu.setAttribute("aria-label", label);
        const outside = (event) => {
            if (!menu.contains(event.target)) menu.hidePopover();
        };
        const escape = (event) => {
            if (event.key !== "Escape") return;
            event.preventDefault();
            event.stopPropagation();
            menu.hidePopover();
        };
        menu.addEventListener("toggle", (event) => {
            if (event.newState === "open") {
                addEventListener("pointerdown", outside, true);
                addEventListener("keydown", escape, true);
            } else {
                removeEventListener("pointerdown", outside, true);
                removeEventListener("keydown", escape, true);
            }
        });
        menu.addEventListener("keydown", (event) => {
            const items = [...menu.querySelectorAll("button:not(:disabled)")];
            const index = items.indexOf(document.activeElement);
            const next = { ArrowDown: index + 1, ArrowUp: index - 1, Home: 0, End: items.length - 1 }[event.key];
            if (next === undefined) return;
            event.preventDefault();
            items[Math.max(0, Math.min(items.length - 1, next))]?.focus({ preventScroll: true });
        });
        document.body.append(menu);
        return menu;
    }

    /** Opens a menu of `holdMenu` beside the finger, inside the page's margins, and above it when it doesn't fit under it. */
    function showHoldMenu(menu, x, y) {
        menu.style.left = "8px";
        menu.style.top = "8px";
        menu.showPopover();
        const { width, height } = menu.getBoundingClientRect();
        const page = document.documentElement.clientWidth;
        menu.style.left = `${Math.max(8, Math.min(x - width / 2, page - 8 - width))}px`;
        menu.style.top = `${y + 16 + height > innerHeight - 8 ? Math.max(8, y - 16 - height) : y + 16}px`;
        menu.querySelector("button:not(:disabled)")?.focus({ preventScroll: true });
    }

    /** A row of a menu of `holdMenu`, with its value under its name. A row that opens or closes a list leaves the menu open. */
    function holdMenuItem(menu, symbolName, title, value, enabled, action, staysOpen = false) {
        const item = document.createElement("button");
        item.type = "button";
        item.setAttribute("role", "menuitem");
        item.disabled = !enabled;
        const text = document.createElement("span");
        text.className = "grow key-menu-text";
        const name = document.createElement("span");
        name.textContent = title;
        text.append(name);
        if (value) {
            const under = document.createElement("span");
            under.className = "key-menu-value";
            under.textContent = value;
            text.append(under);
        }
        if (symbolName) item.append(icon(symbolName));
        else item.classList.add("no-icon");
        item.append(text);
        item.onclick = () => {
            if (!staysOpen) menu.hidePopover();
            action();
            navigator.vibrate?.(10);
        };
        return item;
    }

    /** A row of the key's menu. A row that opens or closes the list of keys leaves the menu open. */
    const keyMenuItem = (...row) => holdMenuItem(keyMenu, ...row);

    /**
     * An octave up or down, while the key stays within an octave of the song's key as on the Mac, the relative of the
     * key that plays (which a flick on the ring also picks), and the song's key.
     */
    function openKeyMenu(x, y) {
        if (!state) return;
        keyMenu ??= holdMenu("Key");
        if (keyMenu.matches(":popover-open")) keyMenu.hidePopover();
        drawKeyMenu(false);
        showHoldMenu(keyMenu, x, y);
    }

    /**
     * The rows of the key's menu, or the twelve keys that its Key row opens in its place. The keys are named in the mode
     * that the key that plays is named in, from C up, and a pick keeps the exact shift of the key that plays, so +12
     * picked again stays +12.
     */
    function drawKeyMenu(keys) {
        const key = original();
        const line = () => {
            const element = document.createElement("div");
            element.className = "menu-line";
            element.setAttribute("role", "separator");
            return element;
        };
        if (keys && key) {
            const current = fold(shift);
            const back = keyMenuItem("chevron.left", "Key", null, true, () => drawKeyMenu(false), true);
            const rows = [];
            for (let offset = -6; offset <= 5; offset++) rows.push({ offset, key: heardOf(key, offset, relative) });
            rows.sort((a, b) => a.key.pitch - b.key.pitch);
            const items = rows.map((row) => {
                const item = keyMenuItem(null, longKeyName(row.key), shown(row.offset), true, () => setKey(row.offset === current ? shift : row.offset, relative));
                item.setAttribute("role", "menuitemradio");
                item.setAttribute("aria-checked", String(row.offset === current));
                const check = icon("checkmark");
                check.classList.add("check");
                item.append(check);
                return item;
            });
            keyMenu.replaceChildren(back, line(), ...items);
        } else {
            const rows = [];
            if (key) {
                const open = keyMenuItem("pianokeys", "Key", longKeyName(heardOf(key, shift, relative)), true, () => drawKeyMenu(true), true);
                open.setAttribute("aria-haspopup", "menu");
                open.append(icon("chevron.right"));
                rows.push(open, line());
            }
            rows.push(
                keyMenuItem("arrow.up", "Octave up", null, Math.abs(shift + 12) <= 12, () => setKey(shift + 12, relative)),
                keyMenuItem("arrow.down", "Octave down", null, Math.abs(shift - 12) <= 12, () => setKey(shift - 12, relative)),
            );
            if (key) rows.push(keyMenuItem("arrow.left.arrow.right", "Relative key", longKeyName(relativeOf(heardOf(key, shift, relative))), true, () => setKey(shift, !relative)));
            // The next songs are moved to the key that plays, as a hold on the key under the title does.
            const lock = keyMenuItem("lock.fill", "Lock key", null, canKeepKey(), toggleKeepKey);
            lock.setAttribute("role", "menuitemcheckbox");
            lock.setAttribute("aria-checked", String(keeps.keepKey));
            const check = icon("checkmark");
            check.classList.add("check");
            lock.append(check);
            const reset = keyMenuItem("arrow.counterclockwise", "Reset key", key ? longKeyName(key) : null, shift !== 0 || relative, () => setKey(0, false));
            rows.push(line(), lock, reset);
            keyMenu.replaceChildren(...rows);
        }
        // A list that grew past the page's bottom moves up into it.
        if (keyMenu.matches(":popover-open")) {
            const { top, height } = keyMenu.getBoundingClientRect();
            if (top + height > innerHeight - 8) keyMenu.style.top = `${Math.max(8, innerHeight - 8 - height)}px`;
            keyMenu.querySelector(keys ? "[aria-checked=true]" : "button:not(:disabled)")?.focus({ preventScroll: true });
        }
    }

    function setKey(newShift, newRelative) {
        const previousRelative = relative;
        shift = Math.max(-12, Math.min(12, newShift));
        relative = Boolean(newRelative);
        clearFailures();
        drawKeys();
        if (sheet && (sheet.state.shift !== shift || sheet.state.relative !== relative)) sheet.set({ shift, relative });
        const key = original();
        // A number keeps the mode on the Mac, and a key's name moves to its mode.
        live({ key: key && relative !== previousRelative ? ascii(heardOf(key, shift, relative)) : signed(shift) });
    }

    // MARK: Tempo

    /** Muskey Player plays a song faster too, and another player's song can only be slowed down. */
    const fastest = () => (state?.app === "Muskey Player" ? 1.5 : 1);
    /** A speed as a multiple of the song's tempo: 0.9x, 1x, 1.25x. */
    const times = (value) => `${Number(value.toFixed(2))}x`;

    /** The song's tempo that the stepper shows. */
    let drawnBPM = null;

    /** The tempo in BPM inside the stepper, or the speed when the song's BPM isn't known, and the speed above it. */
    function drawSpeed() {
        const bpm = state?.bpm;
        drawnBPM = bpm ?? null;
        const tone = speed < 0.999 ? "slower" : speed > 1.001 ? "faster" : "";
        $("speed-reset").hidden = Math.abs(speed - 1) < 0.001;
        drawKeeps();
        const speedPill = $("speed-pill");
        speedPill.hidden = !bpm;
        speedPill.textContent = times(speed);
        speedPill.className = `pill ${tone}`;
        $("bpm-value").textContent = bpm ? String(Math.round(bpm * speed)) : times(speed);
        $("bpm-unit").hidden = !bpm;
        const value = $("speed-value");
        value.dataset.tone = tone;
        value.setAttribute("aria-valuetext", bpm ? `${Math.round(bpm * speed)} BPM, ${times(speed)}` : times(speed));
        for (const button of $("wide-step").querySelectorAll("button[data-step]")) {
            button.disabled = Number(button.dataset.step) < 0 ? speed <= 0.5 + 0.001 : speed >= fastest() - 0.001;
        }
    }

    /** When the BPM was last doubled or halved here: an answer about the Mac's state asked before that doesn't know. */
    let bpmAt = 0;

    /** Doubles or halves the tempo shown for the song (160 → 320 or 80). The Mac keeps it for the song, so the HUD and the
     * phone show the same number from then on. */
    async function scaleBPM(up) {
        const bpm = state?.bpm;
        if (!bpm) return;
        const next = bpm * (up ? 2 : 0.5);
        const number = $("bpm-value");
        if (next < 20 || next > 500) {
            number.animate?.([{ translate: "0 0" }, { translate: `0 ${up ? -4 : 4}px` }, { translate: "0 0" }], { duration: 220, easing: "ease-out" });
            return;
        }
        bpmAt = performance.now();
        state.bpm = next;
        drawSpeed();
        drawNow();
        number.animate?.([{ translate: `0 ${up ? 14 : -14}px`, opacity: 0 }, { translate: "0 0", opacity: 1 }], { duration: 250, easing: "cubic-bezier(0.2, 0.9, 0.3, 1)" });
        navigator.vibrate?.(10);
        try {
            const answer = await api("/api/bpm", { scale: up ? "up" : "down" });
            bpmAt = performance.now();
            if (state && answer?.bpm) state.bpm = answer.bpm;
        } catch (error) {
            if (state) state.bpm = bpm;
            $("song-error").textContent = error.message;
            $("song-error").hidden = false;
            setTimeout(() => { if (!offlineSince) $("song-error").hidden = true; }, 6000);
        }
        drawSpeed();
        drawNow();
    }

    /** The tempo's menu, under a long press on the BPM. */
    let tempoMenu = null;

    /**
     * Half time and double time, for a tempo that was read at the wrong octave. Each row shows the BPM that it sets, at
     * the speed that plays, and a row that would leave 20 to 500 BPM is dimmed. Only for a song with a BPM.
     */
    function openTempoMenu(x, y) {
        const bpm = state?.bpm;
        if (!bpm) return;
        tempoMenu ??= holdMenu("Tempo");
        if (tempoMenu.matches(":popover-open")) tempoMenu.hidePopover();
        const row = (up, symbolName, title) => {
            const next = bpm * (up ? 2 : 0.5);
            const allowed = next >= 20 && next <= 500;
            return holdMenuItem(tempoMenu, symbolName, title, allowed ? `${Math.round(next * speed)} BPM` : null, allowed, () => scaleBPM(up));
        };
        tempoMenu.replaceChildren(row(false, "arrow.down", "Half time"), row(true, "arrow.up", "Double time"));
        showHoldMenu(tempoMenu, x, y);
    }

    function setSpeed(value) {
        const next = Math.round(Math.max(0.5, Math.min(fastest(), value)) * 100) / 100;
        if (Math.abs(next - speed) < 0.001) return;
        speed = next;
        clearFailures();
        drawSpeed();
        live({ speed });
    }

    /**
     * A tap on the label in the middle plays or pauses as soon as the finger lifts, like a click on the HUD's record,
     * and a second tap there starts the song over calmly. The groove around it is for double taps, which act as soon
     * as the second tap presses: its left side plays the previous song and its right side the next one, each with its
     * glyph, and its top and bottom start the song over calmly. A single tap on the groove plays or pauses once no
     * second tap came, so a double tap there never plays or pauses on the way. While paused, the cover is dimmed
     * and a little blurred under a white play glyph, and a finger on the record dims and blurs it more, as the pointer
     * over the HUD's cover does.
     */
    function recordButton() {
        const record = $("cover-wrap");
        // The last tap and its zone, which a press soon after completes into a double tap, with whether the song played
        // before that tap. `skipped` is set once a double tap acted, so that more quick taps on the same side skip again.
        let last = null;
        // The finger that is down acted at its press, so its lift does nothing more.
        let tookPress = false;
        // A tap on the groove, which plays or pauses once the time for a second tap has passed.
        let waitingTap = null;
        const zone = (event) => {
            const box = record.getBoundingClientRect();
            const dx = event.clientX - (box.left + box.width / 2), dy = event.clientY - (box.top + box.height / 2);
            // The label in the middle, or the middle of the cover when the cover fills the disc (On cover).
            const cover = document.documentElement.dataset.songTitle === "cover" && !record.classList.contains("no-cover");
            const middle = cover ? 0.5 : parseFloat(getComputedStyle(record).getPropertyValue("--label")) || 0.54;
            if (Math.hypot(dx, dy) <= (box.width / 2) * middle) return "middle";
            if (Math.abs(dy) > Math.abs(dx)) return dy < 0 ? "top" : "bottom";
            return dx < 0 ? "left" : "right";
        };
        const ends = (where) => where === "top" || where === "bottom";
        const pressed = (event) => {
            const now = performance.now();
            if (!last || now - last.at > SECOND_TAP) {
                last = null;
                return false;
            }
            let where = zone(event);
            // The top and the bottom of the groove do the same, so a pair split between them still counts.
            if (ends(where) && ends(last.zone)) where = last.zone;
            // The label and the top and bottom start the song over once; only the sides skip again on more taps.
            if (where !== last.zone || (last.skipped && where !== "left" && where !== "right")) {
                last = null;
                return false;
            }
            clearTimeout(waitingTap);
            waitingTap = null;
            recordSecondTap(where, last.skipped ? null : last.played);
            last = { ...last, at: now, skipped: true };
            return true;
        };
        const up = () => record.classList.remove("hot");
        record.addEventListener("pointerdown", (event) => {
            if (!event.isPrimary || event.button > 0) return;
            tookPress = pressed(event);
            // A second tap that acted doesn't dim the record under the play or pause glyph.
            if (!tookPress) record.classList.add("hot");
        });
        record.addEventListener("pointerup", up);
        record.addEventListener("pointercancel", up);
        record.addEventListener("pointerleave", up);
        // A slide sideways skips, and the click that a mouse makes at its end doesn't play or pause.
        let slid = false;
        record.addEventListener("pointerdown", () => { slid = false; });
        slideSideways(record, () => {
            slid = true;
            up();
            clearTimeout(waitingTap);
            waitingTap = null;
            last = null;
        });
        // A long press shuffles the songs that Muskey Player plays, from the song that plays, as on the iPhone. Repeat
        // song stays on the long press of the loop button.
        let hold = null;
        let heldLong = false;
        const letGo = () => {
            clearTimeout(hold?.timer);
            hold = null;
        };
        record.addEventListener("pointerdown", (event) => {
            letGo();
            heldLong = false;
            if (!event.isPrimary || event.button > 0 || tookPress) return;
            hold = { x: event.clientX, y: event.clientY };
            hold.timer = setTimeout(() => {
                hold = null;
                if (slid) return;
                heldLong = true;
                up();
                clearTimeout(waitingTap);
                waitingTap = null;
                last = null;
                navigator.vibrate?.(10);
                shuffleSongs();
            }, 500);
        });
        record.addEventListener("pointermove", (event) => {
            if (hold && Math.hypot(event.clientX - hold.x, event.clientY - hold.y) > 10) letGo();
        });
        for (const name of ["pointerup", "pointercancel", "pointerleave"]) record.addEventListener(name, letGo);
        record.addEventListener("contextmenu", (event) => event.preventDefault());
        record.addEventListener("click", (event) => {
            if (heldLong) {
                heldLong = false;
                return;
            }
            if (tookPress) {
                tookPress = false;
                return;
            }
            if (slid) {
                slid = false;
                return;
            }
            const where = zone(event);
            last = { at: performance.now(), zone: where, played: Boolean(state?.playing), skipped: false };
            if (where === "middle") return $("mac-play").click();
            if (waitingTap) {
                clearTimeout(waitingTap);
                $("mac-play").click();
            }
            waitingTap = setTimeout(() => {
                waitingTap = null;
                $("mac-play").click();
            }, SECOND_TAP);
        });
        record.addEventListener("keydown", (event) => {
            if (event.key !== "Enter" && event.key !== " ") return;
            event.preventDefault();
            $("mac-play").click();
        });
    }

    /** How long after a tap on the record a press still counts as its second tap, in milliseconds. */
    const SECOND_TAP = 350;

    /**
     * The second tap of a pair on the record, at its press. `played` says whether the song played before the first
     * tap; a first tap on the label played or paused it, and starting over takes that back. Null for each quick tap
     * after the pair on the same side, which skips again. A first tap on the groove did nothing yet. Next on the last
     * song of Muskey Player's list does nothing, and Previous only starts the song over a few seconds into it or on
     * the first song.
     */
    async function recordSecondTap(zone, played) {
        if (!state?.title) return;
        if (zone === "middle") return startOverCalmly(played != null ? played : Boolean(state.playing));
        if (zone === "top" || zone === "bottom") return startOverCalmly(Boolean(state.playing));
        const forward = zone === "right";
        if (forward ? state.hasNext === false : state.hasPrevious === false) return;
        skipGlyph(forward);
        navigator.vibrate?.(10);
        skipSong(forward);
    }

    /**
     * The long press on the record, like shaking an iPod: the Mac shuffles the songs that Muskey Player plays after
     * the song that plays, and the record wobbles under a Shuffling glyph, then flies off to the first song of the new
     * order, as on the iPhone. When Muskey Player plays no list of songs, the Mac's answer shows over the bar.
     */
    let shuffles = 0;
    async function shuffleSongs() {
        if (!state?.title) return;
        try {
            await api("/api/shuffle", {});
        } catch (error) {
            $("song-error").textContent = error.message;
            $("song-error").hidden = false;
            setTimeout(() => { if (!offlineSince) $("song-error").hidden = true; }, 6000);
            return;
        }
        const shuffle = ++shuffles;
        skipGlyph(null, "shuffle", "Shuffling", 1100);
        const record = $("cover-wrap");
        if (record.animate && !matchMedia("(prefers-reduced-motion: reduce)").matches) {
            record.animate([
                { rotate: "0deg" }, { rotate: "-7deg", offset: 0.16 }, { rotate: "6deg", offset: 0.37 },
                { rotate: "-4deg", offset: 0.58 }, { rotate: "2deg", offset: 0.77 }, { rotate: "0deg" },
            ], { duration: 430, easing: "ease-in-out" });
        }
        // The Mac keeps the song that plays first in the new order, so a song always comes after it.
        setTimeout(() => {
            if (shuffle === shuffles && state?.title) skipSong(true);
        }, 450);
    }

    /**
     * The previous or next glyph on its side of the record, at full strength the moment the tap presses, then fading.
     * With no side, the glyph named `name` shows in the middle, with `text` beside it in a pill when there is one.
     */
    function skipGlyph(forward, name, text = "", duration = 700) {
        const glyph = $("skip-glyph");
        glyph.classList.toggle("forward", forward === true);
        glyph.classList.toggle("middle", forward == null);
        glyph.classList.toggle("named", Boolean(text));
        glyph.querySelector(".name").textContent = text;
        glyph.querySelector(".icon").style.setProperty("--symbol", symbol(name ?? (forward ? "forward.fill" : "backward.fill")));
        glyph.getAnimations().forEach((animation) => animation.cancel());
        if (!glyph.animate) return;
        glyph.animate([
            { opacity: 1, scale: 1, offset: 0 },
            { opacity: 1, scale: 1, offset: 0.43 },
            { opacity: 0, scale: 1.12, offset: 1 },
        ], { duration, easing: "ease-out" });
    }

    // MARK: Skips

    /**
     * Makes the record, the title and the ring follow a finger that slides `element` sideways, as the iPhone app does
     * (see `slideTo`). When the finger lifts past a third of the way to the edge, or flicks fast the way of the skip, it
     * plays the next song towards the left and the previous one towards the right. A finger on its way back towards the
     * middle cancels the skip, and everything springs back. A slide that starts up or down is left to the page.
     * `started` is told when a slide starts, so that the record can take back the tap that its press began.
     */
    function slideSideways(element, started) {
        let finger = null;
        element.addEventListener("pointerdown", (event) => {
            if (!event.isPrimary || event.button > 0) return;
            finger = { id: event.pointerId, x: event.clientX, y: event.clientY, dx: 0, sliding: false, moves: [] };
        });
        // A mouse would drag the cover's image away instead, and the slide would get no more moves.
        element.addEventListener("dragstart", (event) => event.preventDefault());
        element.addEventListener("pointermove", (event) => {
            if (!finger || event.pointerId !== finger.id) return;
            const dx = event.clientX - finger.x, dy = event.clientY - finger.y;
            if (!finger.sliding) {
                if (Math.hypot(dx, dy) < 10) return;
                if (Math.abs(dy) >= Math.abs(dx)) {
                    finger = null;
                    return;
                }
                finger.sliding = true;
                element.setPointerCapture?.(event.pointerId);
                // A record or a title that is still coming in stops where it is and follows the finger from there.
                for (const part of flyingParts()) {
                    flying.get(part.element)?.cancel();
                    flying.delete(part.element);
                }
                slideReturn?.cancel();
                started?.();
            }
            finger.moves.push({ x: event.clientX, at: event.timeStamp });
            if (finger.moves.length > 12) finger.moves.shift();
            // On the last song there is no next one, and on the first no previous one, so the slide gives only a little.
            finger.dx = (dx < 0 && state?.hasNext === false) || (dx > 0 && state?.hasPrevious === false) ? dx * 0.25 : dx;
            slideTo(finger.dx);
            // A short buzz marks the point past which the slide skips, both ways.
            const armed = slideFade(finger.dx) > SKIP_FADE && (finger.dx > 0 ? state?.hasPrevious !== false : state?.hasNext !== false);
            if (armed !== finger.armed) {
                finger.armed = armed;
                navigator.vibrate?.(8);
            }
        });
        const lift = (event, cancelled) => {
            if (!finger || event.pointerId !== finger.id) return;
            const { sliding, moves, dx, armed } = finger;
            finger = null;
            if (!sliding) return;
            // The speed over the last tenth of a second, which is 0 when the finger rested before it lifted.
            const recent = moves.filter((move) => event.timeStamp - move.at < 100);
            const span = recent.length ? event.timeStamp - recent[0].at : 0;
            const speed = span > 0 ? ((event.clientX - recent[0].x) / span) * 1000 : 0;
            const forward = dx < 0;
            const towards = forward ? -speed : speed;
            const skips = Math.abs(dx) > 8 && ((slideFade(dx) > SKIP_FADE && towards > -300) || towards > 600);
            if (cancelled || !state?.title || !skips || (forward ? state.hasNext === false : state.hasPrevious === false)) return slideBack(dx);
            // A flick that skips before the buzz gets its buzz now.
            if (!armed) navigator.vibrate?.(10);
            // Only a finger still moving the way of the skip carries its speed into the flight.
            skipSong(forward, Math.max(0, towards));
        };
        element.addEventListener("pointerup", (event) => lift(event, false));
        element.addEventListener("pointercancel", (event) => lift(event, true));
    }

    /** How far a slide of `x` pixels took the record and the title towards the edge of the screen, from 0 in the middle
     * to 1 at the edge, where they are gone. */
    const slideFade = (x) => Math.min(1, Math.abs(x) / Math.max(1, innerWidth / 2));
    /** A slide past this part of the way to the edge skips when the finger lifts. */
    const SKIP_FADE = 0.3;
    /** The animation that brings the record, the title and the ring back after a slide that didn't skip. */
    let slideReturn = null;

    /** The record and the title as a slide of `x` pixels leaves them. They move with the finger, and they blur, stretch
     * and fade the closer they get to the edge. The blur builds up late, so they stay sharp near the middle. The ring
     * opens for the record wherever the record is (`followRecord`). */
    function slideFrames(x) {
        const p = slideFade(x);
        const smear = 0.8 * p * p;
        const parts = flyingParts().map((part) => ({
            element: part.element,
            frame: { translate: `${x}px 0`, scale: `${1 + part.stretch * smear} 1`, filter: `blur(${part.blur * smear}px)`, opacity: 1 - p * p },
        }));
        return { parts };
    }

    /** Draws the record and the title where the finger slid them, with inline styles that a skip or the way back
     * clears. */
    function slideTo(x) {
        const { parts } = slideFrames(x);
        for (const { element, frame } of parts) Object.assign(element.style, frame);
        followRecord();
    }

    /** Takes away the inline styles that a slide left on the record and the title. */
    function clearSlide() {
        for (const part of flyingParts()) {
            for (const name of ["translate", "scale", "filter", "opacity"]) part.element.style.removeProperty(name);
        }
    }

    /** A slide that didn't skip: the record, the title and the ring go back to their places together, without a
     * bounce, through the same poses as on the way out. */
    function slideBack(from) {
        clearSlide();
        if (!from) return;
        const steps = 12;
        const poses = [];
        for (let i = 0; i <= steps; i++) {
            const u = i / steps;
            // A critically damped spring, which ends close enough to the middle at this length.
            const k = 6 * u;
            poses.push(slideFrames(i === steps ? 0 : from * (1 + k) * Math.exp(-k)));
        }
        const animations = poses[0].parts.map((part, index) =>
            part.element.animate(poses.map((pose) => pose.parts[index].frame), { duration: 350 }));
        animations.forEach((animation, index) => fly(poses[0].parts[index].element, animation));
        slideReturn = { cancel: () => animations.forEach((animation) => animation.cancel()) };
        followRecord();
    }

    /** A slide that wasn't far or fast enough: the element goes back to its place without a bounce. */
    function springBack(element) {
        const from = currentX(element);
        element.style.translate = "";
        if (!from) return;
        fly(element, element.animate([{ translate: `${from}px 0` }, { translate: "0px 0" }], { duration: 350, easing: "cubic-bezier(0.25, 1, 0.5, 1)" }));
    }

    /**
     * A skip made with a slide or a double tap, as the iPhone app makes it. The record and the title fly off the way the
     * finger went, at the speed that the finger let them go and faster from there, blurring until they vanish at the
     * edge of the screen. The next song's record and title come in from the other side once the Mac changed the song,
     * fast at first, and settle without a bounce. A browser's blur spreads in every direction, which reads as out of
     * focus, so a sideways stretch goes with it to read as speed.
     *
     * The ring of keys opens for the record (`openRing`): it breaks where the record touches it and draws back to the
     * other side until only a point is left there. The next song's ring grows back from a point on the far side of the
     * record that comes in, around it, with its keys turning into place.
     *
     * The skip reaches the Mac once the old record and title are gone, so the new song's title never shows on a record
     * that is still on its way out. `speed` is how fast the finger moved the way of the skip when it lifted, in pixels
     * per second: 0 for a double tap or a button.
     */
    function skipSong(forward, speed = 0) {
        const action = { action: forward ? "next" : "previous" };
        if (matchMedia("(prefers-reduced-motion: reduce)").matches) {
            // The record, the title and the ring go back from where a slide left them, with the slide's blur and fade.
            slideBack(currentX($("cover-wrap")));
            return transport(action);
        }
        const way = forward ? -1 : 1;
        const leaving = flyOutTime(speed);
        const mine = { way, song: `${state.title}\n${state.artist}`, sent: false, waiting: true };
        flight = mine;
        for (const part of flyingParts()) {
            const shown = Number(getComputedStyle(part.element).opacity);
            const from = currentX(part.element);
            for (const name of ["translate", "scale", "filter", "opacity"]) part.element.style.removeProperty(name);
            // A part that an earlier skip sent away, or that a slide took all the way to the edge, stays away until
            // this one lands.
            if (shown < 0.05) {
                fly(part.element, part.element.animate([{ opacity: 0 }], { duration: 1, fill: "forwards" }));
                continue;
            }
            // After a slide, it goes on from the blur that the slide left.
            const slid = 0.8 * slideFade(from) ** 2;
            fly(part.element, flyOut(part, from, way, shown, leaving, speed, slid));
        }
        followRecord();
        setTimeout(async () => {
            // Whatever the Mac answers, the next song comes in after a while.
            setTimeout(() => land(mine), 2500);
            await transport(action);
            mine.sent = true;
            // The Mac answers before the player reports its new song, and the new title lands the record (drawSong). A
            // Previous that started the same song over changes no title, so the record comes back after a short wait.
            await refreshState();
            setTimeout(() => land(mine), 350);
        }, leaving);
    }

    /** The distance that the timing of a fly-off is worked out for, about how far a record goes before it vanishes, the
     * speed that a double tap or a slow slide still sends the record off at, in pixels per second, and how many times
     * as fast as the finger the record and the title leave, so that a swipe throws them, as on the iPhone. */
    const FLY_REACH = 320, FLY_SLOWEST = 1800, FLY_THROW = 2;
    /** The speed that a fly-off starts at when the finger let go at `speed`, in pixels per second. */
    function flyStartSpeed(speed) {
        return Math.max(speed * FLY_THROW, FLY_SLOWEST);
    }
    /** How long the old record and title take to fly off when the finger let go at `speed`, in milliseconds. They start
     * at `flyStartSpeed` and end close to twice as fast, over `FLY_REACH`. */
    function flyOutTime(speed) {
        const start = flyStartSpeed(speed);
        const end = Math.max(start * 1.8, 2800);
        return Math.min(200, Math.max(50, (2 * FLY_REACH * 1000) / (start + end)));
    }
    /** How fast the next ones settle: the distance left shrinks by a factor of e every 1/SETTLE seconds, as with a
     * critically damped spring that starts with that speed, which never overshoots. */
    const SETTLE = 10;
    /** Long enough to settle within a fraction of a pixel from as far as the record comes from, in milliseconds. */
    const SETTLE_TIME = 900;
    /** The latest skip, until its song came in. */
    let flight = null;
    /** The animation that moves each flying element, which the next one replaces. */
    const flying = new Map();

    /** The record and both places of the title, with how far each flies before it vanishes and how much it blurs and
     * stretches at its fastest. A title that the Song title setting hides flies unseen. */
    function flyingParts() {
        const record = $("cover-wrap");
        return [
            { element: record, distance: record.offsetWidth * 1.05, blur: 10, stretch: 0.22 },
            { element: $("names"), distance: innerWidth * 0.6, blur: 6, stretch: 0.3 },
            { element: $("bar-names"), distance: innerWidth * 0.6, blur: 5, stretch: 0.3 },
        ];
    }

    /** Where an element is drawn across, with the finger's offset or the animation that moves it. */
    function currentX(element) {
        return parseFloat(getComputedStyle(element).translate) || 0;
    }

    /** Starts `animation` on its element in place of the one that moved it before. The new one is already applied, so
     * the old one ends without a frame in between. A fly-off that finished still holds its element away, so it stays
     * here until the next one replaces it. */
    function fly(element, animation) {
        flying.get(element)?.cancel();
        flying.set(element, animation);
    }

    /** The old song leaves: at the speed that the finger let it go, or at a brisk speed after a double tap, and faster
     * from there, always over the whole distance from where the finger left it. It blurs and stretches with the speed of
     * each moment, so a flick blurs from the first frame, and fades out at the edge. It stays away until the next song
     * lands. */
    function flyOut(part, from, way, opacity, leaving, speed, slid = 0) {
        // `start` is the first speed as a part of the average speed: along = start·u + (1 − start)·u² starts at that
        // speed and ends at 2 − start.
        const start = Math.min(1, (flyStartSpeed(speed) * leaving) / 1000 / Math.max(1, part.distance));
        const frames = [];
        for (let i = 0; i <= 10; i++) {
            const u = i / 10;
            const along = start * u + (1 - start) * u * u;
            const smear = Math.max(slid * (1 - u), ((start + 2 * (1 - start) * u) / (2 - start)) * Math.min(1, u * 6));
            frames.push({
                translate: `${from + way * part.distance * along}px 0`,
                scale: `${1 + part.stretch * smear} 1`,
                filter: `blur(${part.blur * smear}px)`,
                opacity: opacity * (1 - u ** 2.4),
            });
        }
        return part.element.animate(frames, { duration: leaving, fill: "forwards" });
    }

    /** The next song comes in from the other side: about as fast as the old one left, slowing down the closer it gets,
     * with its blur fading faster than the distance. The keyframes are closer together at the start, where it moves
     * the most. */
    function flyIn(part, way) {
        const frames = [];
        const steps = 16;
        for (let i = 0; i <= steps; i++) {
            const offset = (i / steps) ** 1.6;
            const left = i === steps ? 0 : Math.exp((-SETTLE * offset * SETTLE_TIME) / 1000);
            const smear = 0.85 * left * left;
            frames.push({
                offset,
                translate: `${-way * part.distance * left}px 0`,
                scale: `${1 + part.stretch * smear} 1`,
                filter: `blur(${part.blur * smear}px)`,
                opacity: 1 - left ** 1.8,
            });
        }
        return part.element.animate(frames, { duration: SETTLE_TIME });
    }

    /** The record's edge with a little air around it, in units of the ring's 306 wide drawing, how thick the band is
     * once it thinned to a line, as a part of its whole width, and how far the record moves until it is that thin, as
     * on the iPhone (`RingPose`). The band's inner edge draws back faster than the record comes towards it, so the
     * record never touches it on the way. Against the whole band, which is only 5 units past the record's edge, the gap
     * would open by a sixth of the ring within one more unit, which shows as a snap when the ring closes again. */
    const RECORD_EDGE = 108, RING_LINE = 0.07, RING_THIN_BY = 12;

    /** How far the ring of keys has opened for a record that is `x` pixels from the middle, as on the iPhone: `open` is
     * 0 whole, 0.5 half a circle, 1 nothing left, and `band` is how thick the band is, 1 whole and `RING_LINE` a line.
     * The band thins to a line within the first few pixels, much faster than the gap opens. The ring breaks where the
     * record's edge crosses the band's inner edge, and stays at least that open once the record is past its widest cut.
     * Half the ring is gone a fifth of the way to `reach`, and the rest by nine tenths of the way. */
    function ringOpen(x, unit, reach) {
        if (Math.abs(x) <= 0.2) return { open: 0, band: 1 };
        const d = Math.abs(x) / Math.max(unit, 0.01);
        const s = Math.min(1, d / RING_THIN_BY);
        const band = RING_LINE + (1 - RING_LINE) * (1 - s * s * (3 - 2 * s));
        const inner = 132 - 19 * band;
        let touch = 0;
        if (d > inner - RECORD_EDGE) {
            const e = Math.min(d, Math.sqrt(inner ** 2 - RECORD_EDGE ** 2));
            touch = Math.acos(Math.min(1, Math.max(-1, (inner ** 2 + e * e - RECORD_EDGE ** 2) / (2 * inner * e)))) / Math.PI;
        }
        const p = Math.min(1, Math.abs(x) / Math.max(reach * 0.9, 1));
        const along = p < 0.2 ? 0.5 * (p / 0.2) ** 1.5 : 0.5 + (0.5 * (p - 0.2)) / 0.8;
        return { open: Math.max(touch, along), band };
    }

    /** The two halves of the slice that the record breaks through, one at each end of what is left, while its card
     * keeps only its name. */
    let ringHalves = [];

    /** Draws a key's card at `angle` clockwise from the top, with its slice `width` of a whole one and `thickness` of
     * the band, and its name at `nameScale` and `name` opacity. */
    function placeCard(card, angle, width, thickness, nameScale, name) {
        card.style.left = `${(((153 + Math.sin(angle) * 132) / 306) * 100).toFixed(3)}%`;
        card.style.top = `${(((153 - Math.cos(angle) * 132) / 306) * 100).toFixed(3)}%`;
        card.style.setProperty("--turn", `${((angle * 180) / Math.PI).toFixed(2)}deg`);
        const shape = width === 1 && thickness === 1 ? CARD_SLICE : cardSlice(width, thickness);
        for (const path of card.querySelectorAll(".slice path")) path.setAttribute("d", shape);
        for (const text of card.querySelectorAll(".text")) {
            text.style.scale = nameScale.toFixed(4);
            text.style.opacity = name.toFixed(3);
        }
    }

    /** Draws the ring opened for a record `x` pixels from the middle. The gap is on the record's side, and the twelve
     * keys squeeze into the rest, each keeping its share of it, so they turn towards the far side as the gap grows and
     * back into place as it closes. The slice that the record breaks through splits in two, one half at each end, and
     * its name fades where it was. The band is a line while the ring is open, and the line thins further as what is
     * left gets short, so it ends as a point, which fades out. The names fade while the band thins, since a line has
     * no room for them. */
    function openRing(x) {
        const labels = $("ring-labels");
        const unit = (labels.offsetWidth || 306) / 306;
        const record = $("cover-wrap");
        const ring = ringOpen(x, unit, Math.min(innerWidth / 2, record.offsetWidth * 1.05));
        const left = 1 - ring.open;
        const centre = x < 0 ? 3 : 9;
        const thickness = Math.min(ring.band, left / 0.3);
        const nameScale = Math.min(0.6 + 0.4 * ring.band, left ** 0.7);
        const thin = Math.min(1, Math.max(0, (ring.band - 0.3) / 0.5));
        const names = Math.min(thin, Math.max(0, (left - 0.2) / 0.25));
        const angle = (places) => ((centre + places * left) * Math.PI) / 6;
        const cards = [...labels.children].filter((card) => !ringHalves.includes(card));
        let broken = null;
        cards.forEach((card, step) => {
            const at = ((step - centre + 18) % 12) - 6;
            const splits = at === -6 && left < 1;
            card.classList.toggle("rs-split", splits);
            if (splits) broken = card;
            placeCard(card, angle(at), left, thickness, nameScale, splits ? Math.min(thin, Math.max(0, 1 - (1 - left) * 8)) : names);
        });
        const step = broken ? String(cards.indexOf(broken)) : null;
        if (ringHalves[0]?.dataset.step !== step || !ringHalves[0]?.isConnected) {
            ringHalves.forEach((half) => half.remove());
            ringHalves = broken ? [0, 1].map(() => {
                const half = broken.cloneNode(true);
                half.classList.remove("rs-split");
                half.dataset.step = step;
                labels.append(half);
                return half;
            }) : [];
        }
        ringHalves.forEach((half, index) => placeCard(half, angle(index ? 5.75 : -5.75), left / 2, thickness, nameScale, 0));
        labels.style.opacity = String(Math.min(1, left / 0.06));
    }

    /** Puts every key back in its place, as drawKeys drew it. */
    function restRing() {
        const labels = $("ring-labels");
        ringHalves.forEach((half) => half.remove());
        ringHalves = [];
        [...labels.children].forEach((card, step) => {
            card.classList.remove("rs-split");
            placeCard(card, (step * Math.PI) / 6, 1, 1, 1, 1);
            card.style.setProperty("--turn", `${step * 30}deg`);
            for (const text of card.querySelectorAll(".text")) {
                text.style.removeProperty("scale");
                text.style.removeProperty("opacity");
            }
        });
        labels.style.removeProperty("opacity");
    }

    /** The frame loop that opens the ring for the record while the record moves: slid by a finger, flying off after a
     * skip, waiting off screen for the next song, coming in, or springing back. It stops once the record is back in
     * the middle and nothing moves it. */
    let ringFollow = 0;
    function followRecord() {
        const labels = $("ring-labels");
        labels.classList.add("ring-moving");
        if (ringFollow) return;
        const frame = () => {
            const record = $("cover-wrap");
            const x = currentX(record);
            const moving = x !== 0 || flying.get(record)?.playState === "running" || flight !== null;
            if (moving) {
                openRing(x);
                ringFollow = requestAnimationFrame(frame);
                return;
            }
            ringFollow = 0;
            restRing();
            labels.classList.remove("ring-moving");
        };
        ringFollow = requestAnimationFrame(frame);
    }

    /** The next song came, or the wait is over: the record and the title come in, once for each skip, and the ring
     * grows back around the record as it comes in (`followRecord`). */
    function land(mine) {
        if (flight !== mine || !mine.waiting) return;
        mine.waiting = false;
        for (const part of flyingParts()) fly(part.element, flyIn(part, mine.way));
        followRecord();
        setTimeout(() => { if (flight === mine) flight = null; }, SETTLE_TIME);
    }

    /** From the start, as the iPhone app does it: a song that plays fades out over 2 seconds, moves to its start while
     * silent, and plays from there at the third second. A paused song starts from its beginning at once. A tap on the
     * record or on Play meanwhile keeps the song playing where it is. */
    let startingOver = null;
    function startOverCalmly(played) {
        stopStartingOver(false);
        if (!played) {
            // The first tap of the pair already plays it.
            if (!state.playing) setPlaying(true);
            return transport({ action: "seek", seconds: 0 });
        }
        // The first tap of the pair already paused it, which the Mac's player fades.
        if (state.playing) setPlaying(false);
        const timers = [];
        startingOver = timers;
        timers.push(setTimeout(() => {
            state.position = 0;
            stateAt = performance.now();
            transport({ action: "seek", seconds: 0 });
            timers.push(setTimeout(() => {
                startingOver = null;
                setPlaying(true);
            }, 1000));
        }, 2000));
    }

    /** Stops From the start halfway; `play` plays the song where it is. */
    function stopStartingOver(play) {
        if (!startingOver) return false;
        startingOver.forEach(clearTimeout);
        startingOver = null;
        if (play) setPlaying(true);
        return true;
    }

    /**
     * A slide up or down on the BPM changes the tempo by 1% every 6 points, and a slide right or left does the same,
     * with up and right for faster. The way the finger goes first decides the axis for the rest of the slide. A double
     * tap sets the tempo back to 100%, and a touch held still opens the tempo's menu, with half time and double time.
     */
    function tempoSlider() {
        const value = $("speed-value");
        let slide = null;
        let lastTap = 0;
        // A touch held still opens the tempo's menu, and its end is no tap.
        let holdTimer = 0;
        let held = false;
        const hold = (x, y) => {
            held = true;
            slide = null;
            value.classList.remove("sliding");
            openTempoMenu(x, y);
        };
        value.addEventListener("pointerdown", (event) => {
            if (!event.isPrimary) return;
            held = false;
            if (event.button > 0) return;
            value.setPointerCapture(event.pointerId);
            slide = { x: event.clientX, y: event.clientY, speed, axis: null };
            value.classList.add("sliding");
            clearTimeout(holdTimer);
            holdTimer = setTimeout(() => {
                if (!slide || slide.axis || !state?.bpm) return;
                navigator.vibrate?.(10);
                hold(slide.x, slide.y);
            }, 450);
        });
        value.addEventListener("pointermove", (event) => {
            if (!slide) return;
            const dx = event.clientX - slide.x, dy = event.clientY - slide.y;
            if (!slide.axis) {
                if (Math.hypot(dx, dy) <= 6) return;
                clearTimeout(holdTimer);
                slide.axis = Math.abs(dy) > Math.abs(dx) ? "y" : "x";
            }
            setSpeed(slide.speed + (slide.axis === "y" ? -dy : dx) / 600);
        });
        const end = () => {
            clearTimeout(holdTimer);
            slide = null;
            value.classList.remove("sliding");
        };
        value.addEventListener("pointerup", (event) => {
            const tapped = slide && !slide.axis && !held;
            end();
            if (!tapped) return;
            if (event.timeStamp - lastTap < 350) {
                lastTap = 0;
                setSpeed(1);
            } else lastTap = event.timeStamp;
        });
        value.addEventListener("pointercancel", end);
        // A right click, and a long press where the browser sends one, opens the menu too.
        value.addEventListener("contextmenu", (event) => {
            event.preventDefault();
            if (held || slide?.axis || !state?.bpm) return;
            clearTimeout(holdTimer);
            const box = value.getBoundingClientRect();
            hold(event.clientX || box.left + box.width / 2, event.clientY || box.top + box.height / 2);
        });
        value.addEventListener("keydown", (event) => {
            const step = { ArrowLeft: -0.01, ArrowDown: -0.01, ArrowRight: 0.01, ArrowUp: 0.01 }[event.key];
            if (!step) return;
            event.preventDefault();
            setSpeed(speed + step);
        });
    }

    // MARK: Instruments

    /** Volumes of the instruments that don't play at 100%, from 0 to 150%, as a scroll over a circle sets them in the HUD. */
    let volumes = {};
    const volumeOf = (name) => volumes[name] ?? 1;
    // The ring around a circle sweeps 270° from 0 to 150%, with a tick at 100%, as in the HUD.
    const SWEEP = 0.75, RADIUS = 21, AROUND = 2 * Math.PI * RADIUS;

    /** How far the Mac separated the song when the circles were drawn. */
    let drawnSeparating = null;
    /** The instruments of the row when it was drawn, by name. */
    let drawnStems = "";
    const stemsKey = () => shownStems().map((stem) => stem.name).join(",");

    /**
     * The circles are made once for the instruments of the row and updated in place, so a hold or a slide keeps its
     * button under the finger. While the Mac separates the song for a muted instrument, the instrument still plays, so
     * its circle keeps its usual look with a faint full ring and the progress in honey around it, and looks muted only
     * once its stem stops.
     */
    function drawStems() {
        const row = $("stems");
        const stems = shownStems();
        if (stemsKey() !== drawnStems || !row.children.length) {
            drawnStems = stemsKey();
            row.replaceChildren(...stems.map(stemButton));
            // The Mac's rule for its halos, as in the iPhone app: one row up to seven instruments, then two rows of at
            // least six columns, the second one centred under the first.
            row.classList.toggle("rows", stems.length > 7);
            row.style.setProperty("--columns", String(stems.length > 7 ? Math.max(6, Math.ceil(stems.length / 2)) : Math.max(1, stems.length)));
            // The open dock is as tall as what it holds, and a second row changes that.
            if (dockOpen > 0) requestAnimationFrame(() => $("song").style.setProperty("--more-h", `${moreRoom()}px`));
        }
        const separating = state?.separating ?? null;
        drawnSeparating = separating;
        for (const button of row.children) {
            const stem = stemNamed(button.dataset.stem);
            const on = !muted.has(stem.name);
            const volume = volumeOf(stem.name);
            // A muted instrument still plays while its stem is separated, so it keeps the look of one that plays. The
            // progress shows in the Instruments header, apart from the volume rings.
            const pending = !on && separating != null;
            button.classList.toggle("muted", !on && !pending);
            button.setAttribute("aria-pressed", String(on));
            button.setAttribute("aria-label", `${stem.full} ${Math.round(volume * 100)}%`);
            button.querySelector(".arc").setAttribute("stroke-dasharray", `${(Math.min(1.5, volume) / 1.5) * SWEEP * AROUND} ${AROUND}`);
            button.style.setProperty("--ring-dark", ringColor(stem, volume, true));
            button.style.setProperty("--ring-light", ringColor(stem, volume, false));
            // The orb is as lit as the volume: towards an unlit disc below 100%, a brighter centre and glow above it.
            const lit = Math.min(1.5, Math.max(0, volume)), disc = button.querySelector(".disc");
            disc.style.setProperty("--mix", `${(30 * lit).toFixed(1)}%`);
            disc.style.setProperty("--face", `${((0.4 + 0.6 * Math.min(1, lit)) * 100).toFixed(1)}%`);
            // The palette doubles the glow of the other orbs.
            disc.style.setProperty("--glow", `${Math.min(100, 100 * lit).toFixed(1)}%`);
            const percent = button.classList.contains("adjusting") || Math.abs(volume - 1) > 0.001;
            button.querySelector(".name").textContent = percent ? `${Math.round(volume * 100)}%` : stem.label;
        }
        const changed = stems.some((s) => muted.has(s.name) || Math.abs(volumeOf(s.name) - 1) > 0.001);
        $("play-all").hidden = !changed;
        drawKeeps();
        const waiting = separating != null && changed;
        $("separating").hidden = !waiting;
        if (waiting) $("separating").style.setProperty("--done", `${(Math.max(0.04, Math.min(1, separating)) * 100).toFixed(1)}%`);
        drawAccurate();
        drawTranscribeLabel();
        drawTranscribePill();
    }

    function stemButton(stem) {
        const button = document.createElement("button");
        button.className = "stem";
        button.dataset.stem = stem.name;
        button.style.setProperty("--hue", stem.hue);
        button.style.setProperty("--tone-dark", srgb(...stem.dark));
        button.style.setProperty("--tone-light", srgb(...stem.light));
        const box = document.createElement("span");
        box.className = "vbox";
        const ring = svgElement("svg", { class: "vring", viewBox: "0 0 48 48", "aria-hidden": "true" });
        ring.append(svgElement("circle", { class: "track", cx: 24, cy: 24, r: RADIUS, transform: "rotate(135 24 24)", "stroke-dasharray": `${SWEEP * AROUND} ${AROUND}` }));
        ring.append(svgElement("circle", { class: "arc", cx: 24, cy: 24, r: RADIUS, transform: "rotate(135 24 24)" }));
        const tick = ((135 + 270 / 1.5) * Math.PI) / 180;
        ring.append(svgElement("line", { class: "tick", x1: 24 + Math.cos(tick) * 18.5, y1: 24 + Math.sin(tick) * 18.5, x2: 24 + Math.cos(tick) * 23.5, y2: 24 + Math.sin(tick) * 23.5 }));
        const disc = document.createElement("span");
        disc.className = "disc";
        disc.append(icon(stem.symbol));
        box.append(ring, disc);
        const name = document.createElement("span");
        name.className = "name";
        name.textContent = stem.label;
        button.append(box, name);
        // A tap mutes or plays the stem, a slide up or down changes its volume, and holding it plays only that stem,
        // as Option-click does in the HUD. A second tap within 350 ms sets it back to 100% and playing, and the first
        // tap still mutes at once, since waiting to tell the two apart would delay every tap.
        let press = null;
        let skipClick = false;
        let tappedAt = -Infinity;
        button.addEventListener("pointerdown", (event) => {
            if (event.button > 0) return;
            button.setPointerCapture(event.pointerId);
            press = { y: event.clientY, volume: volumeOf(stem.name), sliding: false, solo: false };
            press.timer = setTimeout(() => {
                if (!press || press.sliding) return;
                press.solo = true;
                setStems(new Set(shownStems().map((s) => s.name).filter((n) => n !== stem.name)));
                navigator.vibrate?.(10);
            }, 450);
        });
        button.addEventListener("pointermove", (event) => {
            if (!press || press.solo) return;
            if (!press.sliding) {
                if (Math.abs(press.y - event.clientY) < 8) return;
                press.sliding = true;
                press.y = event.clientY;
                clearTimeout(press.timer);
                button.classList.add("adjusting");
            }
            // 150 points of travel for 100%, and a catch at 100% on the way through.
            let volume = Math.round(Math.max(0, Math.min(1.5, press.volume + (press.y - event.clientY) / 150)) * 100) / 100;
            if (Math.abs(volume - 1) < 0.03) volume = 1;
            if (volume === volumeOf(stem.name)) return;
            if (volume === 1) delete volumes[stem.name];
            else volumes[stem.name] = volume;
            drawStems();
            sendVolume(stem.name);
        });
        const release = () => {
            if (!press) return;
            clearTimeout(press.timer);
            skipClick = press.sliding || press.solo;
            press = null;
            button.classList.remove("adjusting");
            drawStems();
        };
        button.addEventListener("pointerup", release);
        button.addEventListener("pointercancel", release);
        button.oncontextmenu = (event) => event.preventDefault();
        button.onclick = () => {
            if (skipClick) {
                skipClick = false;
                return;
            }
            const next = new Set(muted);
            if (performance.now() - tappedAt < 350) {
                tappedAt = -Infinity;
                next.delete(stem.name);
                if (volumeOf(stem.name) !== 1) {
                    delete volumes[stem.name];
                    sendVolume(stem.name);
                }
                navigator.vibrate?.(10);
                return setStems(next);
            }
            tappedAt = performance.now();
            next.has(stem.name) ? next.delete(stem.name) : next.add(stem.name);
            // Every stem muted plays nothing, so the last one stays on.
            if (shownStems().every((s) => next.has(s.name))) return;
            setStems(next);
        };
        return button;
    }

    function setStems(next) {
        muted = next;
        clearFailures();
        drawStems();
        live({ stems: shownStems().map((s) => s.name).filter((n) => !muted.has(n)) });
    }

    const volumeTimers = {};
    /** Sends an instrument's volume at most every 120 ms while a finger slides over it. */
    function sendVolume(name) {
        touched = Date.now();
        drawSaveAndNotes();
        if (volumeTimers[name]) return;
        volumeTimers[name] = setTimeout(async () => {
            volumeTimers[name] = null;
            try {
                await api("/api/volume", { stem: name, volume: volumeOf(name) });
                touched = Date.now();
            } catch (error) {
                $("song-error").textContent = error.message;
                $("song-error").hidden = false;
            }
        }, 120);
    }

    // MARK: Accurate stem separation

    /**
     * Run More Accurate Stem Separation for the song that Muskey Player plays on the Mac, from a menu on the Instruments
     * name, as in the iPhone app. The Mac separates one song at a time with its accurate model, in a process of its own
     * that goes on after the page closes, and plays the song from the new stems once they are done. While the song
     * shows, the page asks the Mac how it goes every 4 seconds while it runs, and every 30 seconds otherwise.
     */
    const accurate = {
        /** The Mac's last answer on /api/accurate, about the song of the state when it was asked. */
        status: null,
        /** The Mac's last job, of any song, which the card on the home view shows. Another song keeps it. */
        job: null,
        askedAt: 0,
        asking: false,
        /** The song of the state that the rest belongs to. Another song clears it. */
        song: null,
        /** The start of the job that the page follows for the song, from the moment that it saw it run. */
        started: null,
        /** Run was tapped, and the Mac hasn't answered yet. */
        starting: false,
        /** The start of a job that Stop ended, which an answer sent before the Stop still shows as running. */
        stopped: null,
        /** Why the separation failed, or the song that the Mac separates instead, until Retry or another song. */
        failure: null,
        busyWith: null,
        /** The Mac didn't answer the last question. */
        unreachable: false,
    };
    /** The finer stems besides Other, which the Mac and the iPhone app name "12 instruments". */
    const ACCURATE_INSTRUMENTS = ACCURATE_ORDER.length - 1;
    /** The job runs: the Mac separates the song, waits to, or downloads the model first (`model`). */
    const activeJob = (job) => ["running", "waiting", "model"].includes(job?.state) && job.started !== accurate.stopped;
    /** The job holds the Mac's one place for a separation: it runs, or it is paused and waits for Resume. */
    const heldJob = (job) => (activeJob(job) || job?.state === "paused") && job.started !== accurate.stopped;

    /** "18 minutes", "1 hour 10 minutes", as the iPhone app writes the time of the accurate separation. */
    function accurateTime(seconds) {
        const minutes = Math.max(1, Math.round(seconds / 60));
        const count = (n, unit) => (n === 1 ? `1 ${unit}` : `${n} ${unit}s`);
        if (minutes < 60) return count(minutes, "minute");
        const hours = count(Math.floor(minutes / 60), "hour");
        return minutes % 60 === 0 ? hours : `${hours} ${count(minutes % 60, "minute")}`;
    }

    /** A song's name inside a sentence, in curly quotes, as `quotedName` writes it on the Mac and the iPhone. */
    function quotedName(name) {
        const words = name.split(" ");
        const standIn = ["album", "song", "songs"].includes(name.toLowerCase())
            || (words.length === 2 && /^[+-]?\d+$/.test(words[0]) && ["song", "songs"].includes(words[1].toLowerCase()));
        return standIn ? name : `“${name}”`;
    }

    /** The separation of the song that plays, as the header shows it, or null. */
    function accuratePhase() {
        if (!state?.song || accurate.song !== state.song) return null;
        if (accurate.failure != null) return { kind: "failed", message: accurate.failure };
        if (accurate.busyWith != null) return { kind: "busy", name: accurate.busyWith };
        const job = accurate.status?.job;
        if (job?.playing && heldJob(job)) return { kind: job.state, progress: job.progress || 0, secondsLeft: job.secondsLeft ?? null };
        if (accurate.starting) return { kind: "running", progress: 0, secondsLeft: null };
        return null;
    }

    /** What the menu on the Instruments name offers: Run, Run dimmed while the Mac separates another song, Stop, or
     * Resume and Stop while the separation is paused. */
    function accurateOffer() {
        const phase = accuratePhase();
        if (["running", "waiting", "model"].includes(phase?.kind)) return accurate.unreachable || accurate.starting ? null : { stop: true };
        if (phase?.kind === "paused") return accurate.unreachable ? null : { resume: true };
        const status = accurate.status;
        // The state names a song only while Muskey Player plays a file, and its accurate stems don't play yet. A Mac
        // without the model offers it too, and downloads the model first.
        if (!state?.song || !(status?.installed || status?.modelSize > 0) || Array.isArray(state.stems)) return null;
        if (heldJob(status.job) && !status.job.playing) return { busy: status.job.name };
        return { run: true };
    }

    /** Another song clears what the page followed for the last one, and the Mac is asked again at once. */
    function syncAccurate() {
        const song = state?.song ?? null;
        if (song !== accurate.song) {
            Object.assign(accurate, { song, status: null, started: null, starting: false, failure: null, busyWith: null });
            // The question was about the song that played before.
            if ($("accurate-ask").open) $("accurate-ask").close();
            if (open && song) refreshAccurate();
        }
        drawAccurate();
    }

    async function refreshAccurate() {
        if (accurate.asking) return;
        accurate.asking = true;
        const song = state?.song ?? null;
        try {
            const status = await api("/api/accurate", undefined, 8000);
            accurate.unreachable = false;
            accurate.job = status.job ?? null;
            // An answer about the song that played before is asked again.
            if (song !== (state?.song ?? null)) return (accurate.askedAt = 0);
            accurate.status = status;
            noteAccurateJob(status.job);
            accurate.askedAt = Date.now();
        } catch (error) {
            accurate.unreachable = error.message === UNREACHABLE;
            accurate.askedAt = Date.now();
        } finally {
            accurate.asking = false;
            drawAccurate();
        }
    }

    /** A job of the song that plays shows from the moment that the page sees it run, also one that started on the Mac or
     * on an iPhone. A failure stays until Retry or another song, and the stems or Stop end it quietly. */
    function noteAccurateJob(job) {
        if (!job?.playing || accurate.song !== state?.song) return;
        if (heldJob(job)) {
            accurate.started = job.started;
            accurate.starting = false;
            accurate.failure = accurate.busyWith = null;
        } else if (accurate.started != null && job.started === accurate.started) {
            accurate.started = null;
            if (job.state === "failed") accurate.failure = job.error || "The Mac couldn't separate the song";
        }
    }

    /** Has the Mac separate the song that plays, after the question, or at once for Retry. */
    async function runAccurate() {
        const song = state?.song;
        if (!song) return;
        Object.assign(accurate, { song, starting: true, failure: null, busyWith: null, stopped: null });
        drawAccurate();
        try {
            const status = await api("/api/accurate", { playing: song, name: state.title || "" }, 15000);
            accurate.job = status.job ?? null;
            if (accurate.song !== song) return;
            accurate.status = status;
            accurate.unreachable = false;
            noteAccurateJob(status.job);
        } catch (error) {
            if (accurate.song !== song) return;
            // A Mac that separates another song answers with its status and the error "busy".
            let answer = null;
            try {
                answer = JSON.parse(error.message);
            } catch {}
            if (answer?.error === "busy") {
                accurate.job = answer.job ?? null;
                accurate.status = answer;
                accurate.busyWith = answer.job?.name || state?.mac || "";
            } else {
                accurate.failure = error.message;
            }
        } finally {
            if (accurate.song === song) accurate.starting = false;
            accurate.askedAt = Date.now();
            drawAccurate();
        }
    }

    /** Resume Accurate Stem Separation: the Mac goes on from the last window that it finished. The Mac has one
     * separation at a time, so Resume works from the header of the song that plays and from the home view's card. */
    async function resumeAccurate() {
        navigator.vibrate?.(10);
        for (const job of new Set([accurate.status?.job, accurate.job])) {
            if (job?.state === "paused") job.state = "running";
        }
        drawAccurate();
        try {
            await api("/api/accurate/resume", {});
        } catch (error) {
            report(`accurate: the Mac didn't resume: ${error.message}`, "info");
        }
        accurate.askedAt = 0;
        refreshAccurate();
    }

    /** Stop Accurate Stem Separation: the Mac stops and throws its progress away, also for a song that doesn't play. */
    async function stopAccurate() {
        const job = accurate.job ?? accurate.status?.job;
        if (heldJob(job)) accurate.stopped = job.started;
        accurate.started = null;
        accurate.starting = false;
        drawAccurate();
        navigator.vibrate?.(10);
        try {
            await api("/api/accurate/cancel", {});
        } catch (error) {
            report(`accurate: the Mac didn't stop: ${error.message}`, "info");
        }
        accurate.askedAt = 0;
        refreshAccurate();
    }

    /** The question before the separation starts, with the time that the whole song takes on the Mac. */
    function askAccurate() {
        if (!state?.song) return;
        const perSecond = accurate.status?.secondsPerSecond;
        const mac = state.mac || "the Mac";
        const size = accurate.status?.installed ? 0 : Math.round((accurate.status?.modelSize || 0) / 1e6);
        // A Mac without the model downloads it before it separates.
        const after = size > 0 ? `, once ${mac} has downloaded the separation model (${size} MB)` : "";
        const time = state.duration > 0 && perSecond > 0
            ? `It will take about ${accurateTime(state.duration * perSecond)} on ${mac} to separate the whole song${after}.`
            : size > 0 ? `Muskey will first download the separation model (${size} MB) on ${mac}.` : null;
        $("accurate-ask-message").textContent = [time, "The separation keeps going while Muskey is closed."].filter(Boolean).join(" ");
        $("accurate-ask").showModal();
    }
    $("accurate-ask-cancel").onclick = () => $("accurate-ask").close();
    $("accurate-ask-run").onclick = () => {
        $("accurate-ask").close();
        navigator.vibrate?.(10);
        runAccurate();
    };

    /** The menu on the Instruments name. It closes on the press that lands on the name, which would open it again. */
    let instrumentsMenu = null;
    let instrumentsMenuClosed = 0;
    function openInstrumentsMenu() {
        const offer = accurateOffer();
        if (!offer) return;
        if (!instrumentsMenu) {
            instrumentsMenu = holdMenu("Instruments");
            instrumentsMenu.addEventListener("beforetoggle", (event) => {
                if (event.newState === "closed") instrumentsMenuClosed = performance.now();
                $("instruments-menu").setAttribute("aria-expanded", String(event.newState === "open"));
            });
        }
        const busy = offer.busy != null ? `Busy with ${quotedName(offer.busy)}` : null;
        const stop = () => holdMenuItem(instrumentsMenu, "stop.fill", "Stop accurate stem separation", null, true, stopAccurate);
        instrumentsMenu.replaceChildren(...(offer.resume
            ? [holdMenuItem(instrumentsMenu, "play.fill", "Resume accurate stem separation", null, true, resumeAccurate), stop()]
            : offer.stop ? [stop()]
            : [holdMenuItem(instrumentsMenu, "wand.and.sparkles", "Run more accurate stem separation", busy, !busy, askAccurate)]));
        const box = $("instruments-menu").getBoundingClientRect();
        showHoldMenu(instrumentsMenu, box.left + box.width / 2, box.bottom - 8);
    }
    $("instruments-menu").onclick = () => {
        if (performance.now() - instrumentsMenuClosed < 400) return;
        openInstrumentsMenu();
    };

    /** The texts that fit the status in the header, from the longest to the shortest. */
    let accurateTexts = [];

    /** The Instruments name with its menu, and the separation in the header: a bar with Stop, or a red status with
     * Retry where trying again helps. The live separation's bar comes first, as in the iPhone app. */
    function drawAccurate() {
        const offer = open ? accurateOffer() : null;
        $("instruments-menu").hidden = !offer;
        $("instruments-name").hidden = Boolean(offer);
        if (!offer && instrumentsMenu?.matches(":popover-open")) instrumentsMenu.hidePopover();
        const phase = $("separating").hidden ? accuratePhase() : null;
        const element = $("accurate");
        element.hidden = !phase;
        const kind = !phase ? "" : phase.kind === "failed" || phase.kind === "busy" ? phase.kind : accurate.unreachable ? "unreachable"
            : phase.kind === "paused" ? "paused" : "bar";
        if (element.dataset.kind !== kind) {
            element.dataset.kind = kind;
            element.replaceChildren(...accurateParts(kind));
        }
        const mac = state?.mac;
        if (kind === "bar" || kind === "paused") {
            const percent = `${Math.round(Math.min(1, Math.max(0, phase.progress)) * 100)}%`;
            const left = phase.kind === "running" && phase.secondsLeft != null ? `${accurateTime(phase.secondsLeft)} left` : null;
            const count = `${ACCURATE_INSTRUMENTS} instruments`;
            accurateTexts = phase.kind === "paused" ? [`Paused at ${percent}`, "Paused", percent]
                : phase.kind === "waiting" ? [mac && `Waiting on ${mac}`, "Waiting", percent]
                : phase.kind === "model" ? ["Downloading the separation model", "Downloading the model", percent]
                : left ? [`Separating ${count} · ${left}`, `${count} · ${left}`, left, percent]
                : [`Separating ${count}`, "Separating", percent];
            const bar = element.querySelector(".separating");
            bar.style.setProperty("--done", `${(Math.max(0.04, Math.min(1, phase.progress)) * 100).toFixed(1)}%`);
            bar.setAttribute("aria-valuenow", String(Math.round(phase.progress * 100)));
            bar.setAttribute("aria-valuetext", [percent, left].filter(Boolean).join(", "));
        } else if (kind) {
            accurateTexts = kind === "failed" ? ["Accurate separation failed", "Failed"]
                : kind === "busy" ? [`Busy with ${quotedName(phase.name)}`, "Busy"]
                : [mac && `${mac} not reachable`, "Not reachable"];
            // The status reads its longest words, and a failure reads its reason after them.
            const label = kind === "failed" ? `${accurateTexts[0]}, ${phase.message}` : accurateTexts.find(Boolean);
            element.querySelector(".accurate-status").setAttribute("aria-label", label);
        }
        accurateTexts = kind ? accurateTexts.filter(Boolean) : [];
        fitAccurate();
        drawTranscribePill();
        drawWork();
    }

    // MARK: The Mac's long operations

    /**
     * The card under Now playing: every long operation of the Mac, whoever started it, as the list behind the pill on the
     * iPhone's songs face shows them. The separation of any song comes from the Mac's job, with the state that the page
     * keeps for the song that plays, and the rest come from `/api/work` with their words: Add Album, the new songs of a
     * synced playlist, Save Song and the model downloads. Failures come first, since they wait for a person.
     */
    const work = {
        /** The rows of the Mac's last answer on /api/work, besides the separation. */
        items: [],
        askedAt: 0,
        asking: false,
    };

    async function refreshWork() {
        if (work.asking) return;
        work.asking = true;
        try {
            takeWork(await api("/api/work", undefined, 8000));
        } catch (error) {
            accurate.unreachable = error.message === UNREACHABLE;
        } finally {
            work.asking = false;
            work.askedAt = Date.now();
            drawAccurate();
        }
    }

    /** An answer of /api/work, which has the separation's job as /api/accurate gives it. */
    function takeWork(answer) {
        accurate.unreachable = false;
        work.items = answer?.items || [];
        const job = answer?.accurate ?? null;
        accurate.job = job;
        // The header of the song that plays reads the same job, which the Mac gives whatever song plays.
        if (accurate.status && accurate.song === (state?.song ?? null)) accurate.status = { ...accurate.status, job };
        noteAccurateJob(job);
    }

    /** A button of a row: Stop, the Stop menu of an album, Keep and Delete inside it, Retry or Dismiss. A press shows its
     * result at once, and the Mac's answer, which lists the operations again, replaces it. */
    async function workAction(item, action) {
        navigator.vibrate?.(10);
        if (action === "keep" || action === "delete") Object.assign(item, { line: "Stopping", actions: [] });
        else if (action === "retry") Object.assign(item, { line: "Adding", state: "running", progress: null, actions: [] });
        else work.items = work.items.filter((other) => other !== item);
        drawWork();
        try {
            takeWork(await api("/api/work", { id: item.id, action }));
        } catch (error) {
            report(`work: ${action} of ${item.kind} on the Mac: ${error.message}`, "info");
            work.askedAt = 0;
        }
        drawAccurate();
    }

    /** The Stop menu of an album or of a playlist's new songs: Keep ends it with the songs that finished, Delete deletes
     * what the Mac downloaded, and a touch outside the menu leaves it running. */
    let workMenu = null;
    function openWorkMenu(item, button) {
        workMenu ??= holdMenu("");
        workMenu.setAttribute("aria-label", workStopLabel(item));
        const finished = item.finished || 0;
        const remove = holdMenuItem(workMenu, "trash", "Delete downloaded songs", null, true, () => workAction(item, "delete"));
        remove.classList.add("danger");
        workMenu.replaceChildren(
            holdMenuItem(workMenu, "tray.and.arrow.down", `Keep currently downloaded songs (${spaced(finished)})`, null, finished > 0, () => workAction(item, "keep")),
            remove
        );
        const box = button.getBoundingClientRect();
        showHoldMenu(workMenu, box.left + box.width / 2, box.bottom - 8);
    }

    const workStopLabel = (item) => ({ album: "Stop adding the album", playlist: "Stop downloading new songs", save: "Stop saving the song" })[item.kind] || "Stop downloading";

    /** The separation's row, from the Mac's job of any song, or a failure of a separation that this page started, which
     * shows until Retry or another song. */
    function separationRow(mac) {
        const job = accurate.job;
        const held = heldJob(job);
        const failed = !held && accurate.failure != null && accurate.song != null && accurate.song === state?.song;
        if (!held && !failed) return null;
        const progress = held ? Math.min(1, Math.max(0, job.progress || 0)) : 0;
        const percent = `${Math.floor(progress * 100)}%`;
        const kind = failed ? "failed" : job.state;
        const name = (held ? job.name : job?.name || state?.title) || "";
        const line = kind === "failed" ? "Separation failed"
            : kind === "paused" ? `Separation paused at ${percent}`
            : kind === "waiting" ? `Waiting on ${mac} · ${percent}`
            : kind === "model" ? `Downloading the model · ${percent}`
            : job.secondsLeft != null ? `Separating · ${accurateTime(job.secondsLeft)} left`
            : `Separating · ${percent}`;
        const actions = kind === "failed"
            ? [{ name: "retry", label: "Retry", run: () => {
                navigator.vibrate?.(10);
                runAccurate();
            } }]
            : kind === "paused" ? [{ name: "resume", label: "Resume accurate stem separation", run: resumeAccurate }]
            : [{ name: "stop", label: "Stop accurate stem separation", run: stopAccurate }];
        // The song view opens on the song while it plays, where the Instruments header has the same controls.
        const opens = Boolean(held && job.playing && state?.title);
        return {
            id: "separation", kind, failed, title: name, line, progress: failed ? 1 : progress, symbol: "wand.and.sparkles",
            actions: accurate.unreachable ? [] : actions,
            label: `Accurate stem separation of ${quotedName(name)}`, open: opens ? () => openSong() : null,
        };
    }

    /** A row of /api/work, with its buttons. */
    function workRow(item) {
        const failed = item.state === "failed";
        const actions = accurate.unreachable ? [] : item.actions.flatMap((action) => {
            switch (action) {
                case "stop": return [{ name: "stop", label: workStopLabel(item), run: () => workAction(item, "stop") }];
                // Keep and Delete open from a Stop glyph, as the Mac's Stop menu.
                case "keep": return [{ name: "stop-menu", label: workStopLabel(item), run: (button) => openWorkMenu(item, button) }];
                case "retry": return [{ name: "retry", label: item.kind === "playlist" ? "Retry downloading new songs" : "Retry adding the album", run: () => workAction(item, "retry") }];
                case "dismiss": return [{ name: "dismiss", label: "Dismiss", run: () => workAction(item, "dismiss") }];
                default: return [];
            }
        });
        return {
            id: item.id, kind: item.state, failed, title: item.title, line: item.line,
            progress: failed ? 1 : item.progress ?? null, symbol: item.symbol, actions, finished: item.finished,
        };
    }

    /** Draws the card's rows, keeping the element of each operation from one answer to the next, so its ring moves on
     * from where it was and a button under a finger stays the same button. While the Mac doesn't answer, the rows keep
     * their last words without their buttons, and one status beside the section's name says so. */
    function drawWork() {
        const remembered = state?.mac || rememberedMac();
        const mac = remembered === "Mac" ? "the Mac" : remembered;
        const separation = separationRow(mac);
        const items = work.items.map(workRow);
        const rows = [...[separation, ...items].filter((row) => row?.failed), ...[separation, ...items].filter((row) => row && !row.failed)];
        const section = $("work-section");
        section.hidden = rows.length === 0;
        $("work-status").hidden = !accurate.unreachable;
        $("work-status-text").textContent = `${remembered} not reachable`;
        const card = $("work-card");
        card.toggleAttribute("data-unreachable", accurate.unreachable);
        const kept = new Map([...card.children].map((element) => [element.dataset.id, element]));
        card.replaceChildren(...rows.map((row) => {
            const element = kept.get(row.id) || workElement(row);
            fillWork(element, row);
            return element;
        }));
    }

    function workElement(row) {
        const element = document.createElement("div");
        element.className = "row work-row";
        element.dataset.id = row.id;
        // Only the separation opens something: the song while it plays.
        const body = document.createElement(row.id === "separation" ? "button" : "div");
        body.className = "work-body";
        if (row.id === "separation") body.onclick = () => element.open?.();
        const ring = document.createElement("span");
        ring.className = "work-ring";
        ring.setAttribute("aria-hidden", "true");
        ring.innerHTML = '<svg viewBox="0 0 40 40"><circle class="track" cx="20" cy="20" r="18" pathLength="100"></circle><circle class="done" cx="20" cy="20" r="18" pathLength="100"></circle></svg>';
        ring.append(icon(row.symbol));
        const text = document.createElement("span");
        text.className = "grow";
        const title = document.createElement("span");
        // Not a `.song-title`, which scrolls when it is long: the rows of a list end in an ellipsis.
        title.className = "work-title";
        const line = document.createElement("span");
        line.className = "work-line";
        const dot = document.createElement("span");
        dot.className = "dot";
        const words = document.createElement("span");
        words.className = "text";
        line.append(dot, words);
        text.append(title, line);
        body.append(ring, text);
        const actions = document.createElement("span");
        actions.className = "work-actions";
        element.append(body, actions);
        return element;
    }

    function fillWork(element, row) {
        element.dataset.kind = row.kind;
        // The ring of a failure stays red while the Mac doesn't answer.
        element.toggleAttribute("data-failed", row.failed);
        element.open = row.open;
        const body = element.querySelector(".work-body");
        body.querySelector(".work-title").textContent = row.title;
        body.querySelector(".work-line .text").textContent = row.line;
        const ring = body.querySelector(".work-ring");
        ring.toggleAttribute("data-unknown", row.progress == null);
        // An album that waits for the one before it has nothing done, and the separation shows a sliver from its start.
        const done = row.progress > 0 ? Math.max(2, row.progress * 100) : row.id === "separation" || row.progress == null ? 2 : 0;
        ring.style.setProperty("--done", String(done));
        // A round cap draws a dot even for nothing done.
        ring.toggleAttribute("data-empty", done === 0);
        if (row.id === "separation") {
            body.disabled = !row.open;
            body.setAttribute("aria-label", row.label);
            body.setAttribute("aria-description", row.open ? "Opens the song" : "");
        }
        // The buttons change only with the actions that they stand for, so a press in flight lands on the same one.
        const signature = row.actions.map((action) => action.name).join(" ");
        const box = element.querySelector(".work-actions");
        box.run = Object.fromEntries(row.actions.map((action) => [action.name, action.run]));
        if (box.dataset.actions === signature) return;
        box.dataset.actions = signature;
        box.replaceChildren(...row.actions.map((action) => {
            const button = document.createElement("button");
            button.type = "button";
            button.className = `work-${action.name}`;
            button.setAttribute("aria-label", action.label);
            const glyph = { stop: "stop.fill", "stop-menu": "stop.fill", resume: "play.fill", retry: "arrow.clockwise", dismiss: "xmark" }[action.name];
            button.append(icon(glyph));
            if (action.name === "resume") button.append("Resume");
            if (action.name === "retry") button.append("Retry");
            if (action.name === "stop-menu") button.setAttribute("aria-haspopup", "menu");
            button.onclick = () => box.run[action.name]?.(button);
            return button;
        }));
    }

    /** The bar and Stop, or the dot with red words and Retry. */
    function accurateParts(kind) {
        if (!kind) return [];
        const button = (className, label, symbolName, text, action) => {
            const element = document.createElement("button");
            element.type = "button";
            element.className = className;
            element.setAttribute("aria-label", label);
            element.append(icon(symbolName));
            if (text) element.append(text);
            element.onclick = () => {
                navigator.vibrate?.(10);
                action();
            };
            return element;
        };
        if (kind === "bar" || kind === "paused") {
            const bar = document.createElement("span");
            bar.className = "separating";
            bar.setAttribute("role", "progressbar");
            bar.setAttribute("aria-label", "Accurate stem separation");
            bar.setAttribute("aria-valuemin", "0");
            bar.setAttribute("aria-valuemax", "100");
            const fill = document.createElement("span");
            fill.className = "fill";
            const label = document.createElement("span");
            label.className = "label";
            label.setAttribute("aria-hidden", "true");
            bar.append(fill, label);
            const stop = button("accurate-stop", "Stop accurate stem separation", "stop.fill", null, stopAccurate);
            return kind === "paused" ? [bar, button("accurate-resume", "Resume accurate stem separation", "play.fill", "Resume", resumeAccurate), stop] : [bar, stop];
        }
        const status = document.createElement("span");
        status.className = "accurate-status";
        status.setAttribute("role", "status");
        const dot = document.createElement("span");
        dot.className = "dot";
        const text = document.createElement("span");
        text.className = "text";
        text.setAttribute("aria-hidden", "true");
        status.append(dot, text);
        return kind === "unreachable" ? [status] : [status, button("accurate-retry", "Retry", "arrow.clockwise", "Retry", runAccurate)];
    }

    /** The longest of the texts that fits without being cut, as the iPhone app picks it. */
    function fitAccurate() {
        const label = $("accurate").querySelector(".label, .text");
        if (!label || !accurateTexts.length) return;
        for (const text of accurateTexts) {
            if (label.textContent !== text) label.textContent = text;
            if (label.scrollWidth <= label.clientWidth + 0.5) return;
        }
    }
    new ResizeObserver(fitAccurate).observe($("accurate"));

    // The Mac is asked every 4 seconds while a separation runs or is paused, or while it does something long, and every
    // 30 seconds otherwise, also while nothing plays. The song view asks about the separation, for the header of the
    // song that plays, and the other views ask about every long operation, for the home view's card.
    setInterval(() => {
        if (document.visibilityState !== "visible") return;
        if (open) {
            const job = accurate.status?.job;
            const following = (state?.song && (accurate.started != null || (heldJob(job) && job.playing))) || heldJob(accurate.job);
            const every = following ? (accurate.unreachable ? 6000 : 4000) : 30000;
            if (Date.now() - accurate.askedAt >= every) refreshAccurate();
            return;
        }
        const running = heldJob(accurate.job) || work.items.some((item) => item.state !== "failed");
        const every = running ? (accurate.unreachable ? 6000 : 4000) : 30000;
        if (Date.now() - work.askedAt >= every) refreshWork();
    }, 1000);

    // MARK: Changes to the song that plays on the Mac

    let liveTimer = null;
    let livePending = {};
    /** Sends a change to the Mac at once, and the changes that follow it within 250 ms together after that, so a run of
     * taps or a slide sends a few requests and the first one is heard without waiting. */
    function live(change) {
        touched = Date.now();
        drawSaveAndNotes();
        livePending = { ...livePending, ...change };
        if (liveTimer) return;
        sendLive();
        liveTimer = setTimeout(function next() {
            if (!Object.keys(livePending).length) return (liveTimer = null);
            sendLive();
            liveTimer = setTimeout(next, 250);
        }, 250);
    }

    async function sendLive() {
        const body = livePending;
        livePending = {};
        try {
            await follow(await api("/api/live", body));
            touched = Date.now();
            refreshState();
        } catch (error) {
            if (error.message === "Stopped") return;
            $("song-error").textContent = error.message;
            $("song-error").hidden = false;
        }
    }

    // MARK: Play, pause and seek on the Mac

    /** Where a finger that slides over the waveform shows the song, until it lifts and the song moves there. */
    let scrubTime = null;
    /** The player's position, moved on from the last state by the time since, while the song plays. */
    function macPosition() {
        if (scrubTime != null) return scrubTime;
        if (state?.position == null) return null;
        // A Mac that stopped answering isn't known to play on.
        const until = offlineSince ? Math.max(stateAt, offlineSince) : performance.now();
        const since = state.playing ? ((until - stateAt) / 1000) * (state.speed || 1) : 0;
        let position = state.position + since;
        // The Mac goes back to the start of a loop at its end, which the next state tells up to 1.5 seconds later.
        const loop = currentLoop();
        if (loop && loop.end != null && loop.end > loop.start && state.position <= loop.end + 0.05 && position > loop.end) {
            position = loop.start + ((position - loop.start) % (loop.end - loop.start));
        }
        return Math.min(position, state.duration ?? Infinity);
    }

    /** The moment that is heard: the phone plays the Mac's sound a little later than the Mac makes it. The waveform,
     * the clocks and the loop button go by it, as the notes and the lock screen do. */
    function heardPosition() {
        const position = macPosition();
        if (position == null || scrubTime != null || output !== "phone" || !state?.playing) return position;
        return Math.max(0, position - player.lag() * (state.speed || 1));
    }

    function drawTransport() {
        if (!open || !state) return;
        $("mac-play-icon").style.setProperty("--symbol", symbol(state.playing ? "pause.fill" : "play.fill"));
        $("mac-play").setAttribute("aria-label", state.playing ? "Pause" : "Play");
        $("cover-wrap").classList.toggle("playing", Boolean(state.playing));
        $("cover-wrap").setAttribute("aria-label", state.playing ? "Pause" : "Play");
        $("record-glyph").style.setProperty("--symbol", symbol(state.playing ? "pause.fill" : "play.fill"));
        const position = macPosition();
        const duration = songDuration();
        const known = position != null && duration > 0;
        $("transport").classList.toggle("unknown", !known);
        $("loop-button").disabled = !known || !state.seekable;
        if (known) {
            $("mac-elapsed").textContent = clock(position);
            $("mac-left").textContent = `−${clock(Math.max(0, duration - position))}`;
        }
        drawLoopControls();
        loadWave();
        drawWave();
        if (sheet) {
            sheet.setTime(Math.max(0, (position ?? 0) - (output === "phone" ? player.lag() : 0)));
            sheet.setPlaying(Boolean(state.playing), speed);
        }
    }

    /** Play, pause and the moves reach the Mac one at a time, in the order they were made here, so a tap that is taken
     * back right away, or taken back before a skip, is never applied after it. */
    let transportQueue = Promise.resolve();
    function transport(body) {
        transportAt = performance.now();
        const sent = transportQueue.then(() => sendTransport(body));
        transportQueue = sent;
        return sent;
    }

    async function sendTransport(body) {
        try {
            await api("/api/transport", body);
        } catch (error) {
            // The Mac says why it did nothing, like a player that can't move the song. A Mac that doesn't answer
            // already shows its own line.
            if (!offlineSince) {
                $("song-error").textContent = error.message;
                $("song-error").hidden = false;
                setTimeout(() => { if (!offlineSince) $("song-error").hidden = true; }, 6000);
            }
        } finally {
            setTimeout(refreshState, 300);
        }
    }

    // MARK: Waveform and region loop

    /** The levels of the song as the HUD keeps them: 50 a second, one byte each, 0 for a moment not heard yet. */
    let wave = null;
    let waveVersion = null;
    let waveLoading = false;
    const songDuration = () => state?.duration || wave?.duration || 0;

    function bytes(base64) {
        const text = atob(base64);
        const levels = new Uint8Array(text.length);
        for (let i = 0; i < text.length; i++) levels[i] = text.charCodeAt(i);
        return levels;
    }

    /** The waveform grows to fit two or three lanes, and names the instrument of each row that has one. The mix of
     * more than three instruments has no name: the instruments' circles show which ones play. */
    function drawLaneNames(rows) {
        const element = $("wave");
        element.classList.toggle("lanes-2", rows.length === 2);
        element.classList.toggle("lanes-3", rows.length === 3);
        // On a short screen the open dock keeps the waveform at the height of its rows, and the sheet gives up what a
        // lane takes, over the same time, so the instruments above never move.
        if (dockOpen > 0 && $("song").classList.contains("short-dock")) $("song").style.setProperty("--more-h", `${moreRoom()}px`);
        const names = $("wave-lanes");
        const key = rows.map((row) => row.key).join(",");
        if (names.dataset.lanes === key) return;
        names.dataset.lanes = key;
        names.replaceChildren(...rows.flatMap((row, index) => {
            const stem = stemNamed(row.name);
            if (!stem) return [];
            const pill = document.createElement("span");
            pill.className = "lane-name";
            pill.textContent = stem.full;
            pill.style.setProperty("--hue", stem.hue);
            // Vocals and Other share a hue and differ in chroma, so the pill keeps the instrument's chroma.
            pill.style.setProperty("--chroma", (stem.dark[1] / 0.13).toFixed(3));
            // Each pill sits at the top of its waveform: the waveforms share the height, with 4 points between them.
            pill.style.top = `calc((100% - ${(rows.length - 1) * 4}px) / ${rows.length} * ${index} + ${index * 4 + 2}px)`;
            return [pill];
        }));
    }

    /**
     * The heights of the bars from the levels that the Mac sends, as the iPhone app and the Mac's HUD work them out in
     * WaveLevels.swift: the loudness around each moment, mostly over a second and partly over a tenth of one, spread
     * between the quiet and the loud ends of the song, partly by decibels and partly by the share of the song that is
     * quieter. An instrument's lane is on the song's scale, stretched over more decibels, and the bleed of the other
     * instruments under it draws as silence. A height is from 0 to 1, 0 for silence and -1 for a moment not heard yet.
     */
    const WaveLevels = (() => {
        const SILENCE = -60, FLOOR = 0.06, LANE_RANGE = 36, BLEED = 45;
        /** A level from the Mac, the square root of an RMS and 0 for a moment not heard yet, as a mean square or -1. */
        const meanSquare = (byte) => (byte ? (0.7 * ((byte - 1) / 254) ** 2) ** 2 : -1);

        function loudness(levels, rate) {
            const n = levels.length;
            const squares = Array.from(levels, meanSquare);
            const sums = new Float64Array(n + 1), counts = new Int32Array(n + 1);
            for (let i = 0; i < n; i++) {
                const heard = squares[i] >= 0;
                sums[i + 1] = sums[i] + (heard ? squares[i] : 0);
                counts[i + 1] = counts[i] + (heard ? 1 : 0);
            }
            const decibels = (i, width) => {
                const from = Math.max(0, i - Math.floor(width / 2)), to = Math.min(n, i - Math.floor(width / 2) + width);
                const heard = counts[to] - counts[from];
                return heard ? 10 * Math.log10(Math.max((sums[to] - sums[from]) / heard, 1e-12)) : -120;
            };
            const slow = Math.max(1, Math.round(rate)), fast = Math.max(1, Math.round(rate * 0.1));
            const out = new Float32Array(n);
            for (let i = 0; i < n; i++) {
                if (squares[i] < 0) {
                    out[i] = NaN;
                    continue;
                }
                const short = decibels(i, fast);
                out[i] = short <= SILENCE ? -120 : 0.7 * decibels(i, slow) + 0.3 * short;
            }
            return out;
        }

        function scaleOf(loud) {
            const sorted = Float32Array.from(loud.filter((value) => value > SILENCE)).sort();
            if (!sorted.length) return null;
            const at = (share) => sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * share))];
            const high = at(0.99);
            return { sorted, high, low: Math.min(at(0.05), high - 12), weight: 0.5 * Math.min(1, Math.max(0, (at(0.9) - at(0.1)) / 3)) };
        }

        /** The share of the song's moments that are as loud as `value` or quieter. */
        function share(scale, value) {
            let lower = 0, upper = scale.sorted.length;
            while (lower < upper) {
                const middle = (lower + upper) >> 1;
                if (scale.sorted[middle] <= value) lower = middle + 1;
                else upper = middle;
            }
            return lower / scale.sorted.length;
        }

        function heights(loud, scale, lane) {
            const out = new Float32Array(loud.length);
            if (!scale) {
                for (let i = 0; i < loud.length; i++) out[i] = Number.isNaN(loud[i]) ? -1 : 0;
                return out;
            }
            const low = lane ? scale.low + (scale.high - LANE_RANGE - scale.low) / 2 : scale.low;
            const gate = lane ? Math.max(SILENCE, scale.high - BLEED) : SILENCE;
            const span = Math.max(0.001, scale.high - low);
            for (let i = 0; i < loud.length; i++) {
                const value = loud[i];
                if (Number.isNaN(value)) out[i] = -1;
                else if (value <= gate) out[i] = 0;
                else {
                    const straight = Math.min(1, Math.max(0, (value - low) / span));
                    out[i] = FLOOR + (1 - FLOOR) * ((1 - scale.weight) * straight + scale.weight * share(scale, value));
                }
            }
            return out;
        }

        /** The song's heights, and the scale that its lanes share. */
        function song(levels, rate) {
            const loud = loudness(levels, rate);
            const scale = scaleOf(loud);
            return { heights: heights(loud, scale, false), scale };
        }

        const lane = (levels, rate, scale) => heights(loudness(levels, rate), scale, true);
        return { song, lane };
    })();

    /** The heights of the song's bars, worked out once for the waveform that is loaded. */
    function songHeights() {
        if (!wave) return null;
        wave.shown ??= WaveLevels.song(wave.levels, wave.rate);
        return wave.shown;
    }

    /** The heights of an instrument's lane, or of a few instruments played together, on the song's scale. */
    function laneHeights(row) {
        row.shown ??= WaveLevels.lane(row.levels, wave.rate, songHeights()?.scale ?? null);
        return row.shown;
    }

    /** The mixed rows of more than three instruments, by their names, for the waveform that is loaded. */
    const mixes = new Map();

    /**
     * The rows of the waveform: the whole song, or the instruments that play while others are off, as the iPhone app
     * shows them. One instrument fills the waveform, two or three get a lane each, and four or more share one row of
     * their mix. Every row is on the song's scale, so the instruments compare with the song and with each other.
     */
    function waveRows() {
        const lanes = wave?.lanes ?? [];
        const playing = lanes.filter((lane) => !muted.has(lane.name) && volumeOf(lane.name) > 0.01);
        if (!playing.length || playing.length === lanes.length) return [{ key: "song", levels: songHeights()?.heights }];
        if (playing.length <= 3) return playing.map((lane) => ({ key: lane.name, name: lane.name, levels: laneHeights(lane) }));
        const key = playing.map((lane) => lane.name).join(",");
        if (!mixes.has(key)) mixes.set(key, { levels: mixLevels(playing) });
        return [{ key: `mix ${key}`, levels: laneHeights(mixes.get(key)) }];
    }

    /** The levels of instruments played together. A level is the square root of an RMS, and the RMS of sounds played
     * together is close to the square root of the sum of their squares. */
    function mixLevels(lanes) {
        const length = Math.max(...lanes.map((lane) => lane.levels.length));
        const mixed = new Uint8Array(length);
        for (let j = 0; j < length; j++) {
            let power = 0;
            let heard = false;
            for (const lane of lanes) {
                const level = lane.levels[j] ?? 0;
                if (!level) continue;
                heard = true;
                power += ((level - 1) / 254) ** 4;
            }
            if (heard) mixed[j] = Math.round(1 + Math.sqrt(Math.min(1, Math.sqrt(power))) * 254);
        }
        return mixed;
    }

    async function loadWave() {
        if (waveLoading || !state || (state.wave ?? null) === waveVersion) return;
        const version = state.wave ?? null;
        if (version === null) {
            wave = null;
            waveVersion = null;
            mixes.clear();
            return;
        }
        waveLoading = true;
        try {
            const answer = await api("/api/waveform");
            const levels = bytes(answer.levels);
            // The row of each instrument while some are off, in the order of the instruments' circles.
            const order = [...shownStems(), ...ALL_STEMS].map((stem) => stem.name);
            const lanes = (answer.lanes ?? [])
                .filter((lane) => order.includes(lane.name))
                .sort((a, b) => order.indexOf(a.name) - order.indexOf(b.name))
                .map((lane) => ({ ...lane, levels: bytes(lane.levels) }));
            wave = { duration: answer.duration, rate: answer.rate, levels, lanes };
            waveVersion = version;
            mixes.clear();
            drawWave(true);
        } catch {
            // The waveform stays as it was, and the next state asks again.
        } finally {
            waveLoading = false;
        }
    }

    /** A loop changed here a moment ago, which answers about the Mac's state from before the change don't undo. */
    let loopOverride = null;
    function currentLoop() {
        if (loopOverride && performance.now() - loopOverride.at < 2500) return loopOverride.loop;
        return state?.loop ?? null;
    }
    function changeLoop(loop) {
        loopOverride = { at: performance.now(), loop };
        drawLoopControls();
        drawWave(true);
    }

    // MARK: Zoom

    /** How many times the waveform is magnified, 1 for the whole song. A close-up follows the playhead and holds still
     * around a loop that fits in it, as the HUD's does. */
    let zoom = 1;
    let zoomAnimation = null;
    /** The zoom came from a loop made here, and clearing the loop shows the whole song again. */
    let autoZoomed = false;
    let zoomSong = null;
    /** Where the close-up stays while a finger works on the waveform, so the bars don't slide under it, and where it
     * slides back from once the finger lifts. */
    let frozenFrom = null;
    let released = null;
    /** The shortest part of the song that a close-up shows, in seconds. */
    const SHORTEST_VIEW = 2;
    const easeOut = (t) => 1 - (1 - t) ** 3;

    function currentZoom() {
        if (!zoomAnimation) return zoom;
        const t = (performance.now() - zoomAnimation.at) / 300;
        if (t >= 1) {
            zoomAnimation = null;
            return zoom;
        }
        // On a logarithmic scale, so that each doubling takes the same time.
        return Math.exp(Math.log(zoomAnimation.from) + (Math.log(zoom) - Math.log(zoomAnimation.from)) * easeOut(t));
    }

    function setZoom(value, animated) {
        const next = Math.min(Math.max(1, songDuration() / SHORTEST_VIEW), Math.max(1, value));
        if (animated && Math.abs(next - zoom) > 0.01) zoomAnimation = { from: currentZoom(), at: performance.now() };
        zoom = next;
        drawWave(true);
    }

    /** The part of the song that the waveform shows: its start and its length, in seconds. */
    function viewRange() {
        const duration = songDuration();
        const factor = currentZoom();
        if (factor <= 1.001 || !duration) return { from: 0, span: duration };
        const span = duration / factor;
        let from = frozenFrom;
        if (from == null) {
            const loop = currentLoop();
            from = loop?.end != null && loop.end - loop.start <= span * 0.9
                ? (loop.start + loop.end) / 2 - span / 2
                : (heardPosition() ?? 0) - span / 2;
            if (released) {
                const t = (performance.now() - released.at) / 350;
                if (t >= 1) released = null;
                else from = released.from + (from - released.from) * easeOut(t);
            }
        }
        return { from: Math.min(Math.max(0, from), duration - span), span };
    }

    /** A loop of 2 seconds or more made here fills most of the waveform, since a loop that long was made on purpose. */
    function zoomToLoop(loop) {
        const duration = songDuration();
        if (!duration || loop?.end == null || loop.end - loop.start < 2) return;
        const target = duration / ((loop.end - loop.start) / 0.8);
        if (target < 1.25) return;
        autoZoomed = true;
        setZoom(target, true);
    }

    function zoomOut() {
        autoZoomed = false;
        setZoom(1, true);
    }

    let drawnStrip = null;
    /** The strip of the whole song under a close-up, like the HUD's: the bars of the whole song, the part played in
     * honey, the loop, and a box around the part that the close-up shows. Its bars are drawn again only when one of
     * them changes colour or the loop moves. */
    function drawZoomMap(from, span, duration, position, loop) {
        const map = $("zoom-map");
        const zoomed = span < duration - 0.01;
        map.classList.toggle("on", zoomed);
        if (!zoomed) return;
        const box = map.getBoundingClientRect();
        if (!box.width) return;
        // The box covers only the part of the song in the close-up, and stays wide enough to see.
        const boxWidth = Math.min(box.width, Math.max(6, (span / duration) * box.width));
        const left = Math.min(Math.max(0, (from / duration) * box.width), box.width - boxWidth);
        $("zoom-window").style.left = `${left}px`;
        $("zoom-window").style.width = `${boxWidth}px`;
        const canvas = $("zoom-canvas");
        const ratio = window.devicePixelRatio || 1;
        const width = Math.round(box.width * ratio), height = Math.round(box.height * ratio);
        const step = 3 * ratio, barWidth = 1.6 * ratio;
        const count = Math.max(1, Math.floor(width / step));
        const played = Math.floor((position / duration) * count);
        const key = `${width}x${height} ${played} ${waveVersion} ${loop?.start} ${loop?.end}`;
        if (key === drawnStrip) return;
        drawnStrip = key;
        if (canvas.width !== width || canvas.height !== height) {
            canvas.width = width;
            canvas.height = height;
        }
        const context = canvas.getContext("2d");
        context.clearRect(0, 0, width, height);
        const css = getComputedStyle(document.documentElement);
        const ink = css.getPropertyValue("--ink").trim(), honey = css.getPropertyValue("--honey").trim();
        if (loop?.end != null) {
            const a = (loop.start / duration) * width, b = (loop.end / duration) * width;
            context.globalAlpha = 0.22;
            context.fillStyle = honey;
            context.fillRect(a, 0, Math.max(1, b - a), height);
        }
        const levels = songHeights()?.heights;
        for (let k = 0; k < count; k++) {
            let level = -1;
            if (levels?.length) {
                const a = Math.floor((k / count) * levels.length), b = Math.max(a + 1, Math.floor(((k + 1) / count) * levels.length));
                for (let j = a; j < b && j < levels.length; j++) level = Math.max(level, levels[j]);
            }
            if (level < 0) continue;
            const bar = Math.max(ratio, level * height);
            context.fillStyle = k <= played ? honey : ink;
            context.globalAlpha = k <= played ? 0.8 : 0.2;
            context.fillRect(Math.round(k * step + (step - barWidth) / 2), (height - bar) / 2, barWidth, bar);
        }
        context.globalAlpha = 1;
    }

    /** The end of the loop whose tab was tapped: the buttons beside play move it while it is picked. */
    let pickedEnd = null;
    /** Moves an end as far as the Mac lets it: inside the song, and a quarter of a second from the other end. */
    function clampEnd(loop, end, time) {
        const duration = songDuration();
        return end === "start" ? Math.min(Math.max(0, time), (loop.end ?? duration) - 0.25) : Math.max(Math.min(duration, time), loop.start + 0.25);
    }

    const precise = (t) => `${Math.floor(t / 60)}:${(t % 60).toFixed(2).padStart(5, "0")}`;

    function drawLoopControls() {
        const loop = currentLoop();
        // An end that went away can't stay picked.
        if (!loop || (pickedEnd === "end" && loop.end == null)) pickedEnd = null;
        const button = $("loop-button");
        button.classList.toggle("started", Boolean(loop && loop.end == null));
        button.classList.toggle("on", Boolean(loop && loop.end != null));
        button.setAttribute("aria-label", !loop ? "Start loop" : loop.end == null ? "End loop" : "Clear loop");
        // A loop of the whole song repeats it, as Repeat song does on the iPhone, with its symbol on the button and on
        // the record.
        const repeating = wholeSongLooped(loop);
        $("loop-icon").style.setProperty("--symbol", symbol(repeating ? "repeat.1" : "repeat"));
        $("cover-wrap").classList.toggle("repeat", repeating);
        // The buttons beside play move the picked end of the loop, or the song by 5 seconds, or play the previous or
        // the next song, as Skip buttons says.
        const songs = skipPair() === "songs";
        $("back-icon").style.setProperty("--symbol", symbol(pickedEnd ? "chevron.left" : songs ? "backward.end" : "gobackward.5"));
        $("forward-icon").style.setProperty("--symbol", symbol(pickedEnd ? "chevron.right" : songs ? "forward.end" : "goforward.5"));
        const name = pickedEnd === "start" ? "loop start" : "loop end";
        $("mac-back").setAttribute("aria-label", pickedEnd ? `Move ${name} earlier` : songs ? "Previous song" : "Back 5 seconds");
        $("mac-forward").setAttribute("aria-label", pickedEnd ? `Move ${name} later` : songs ? "Next song" : "Forward 5 seconds");
        // The skip buttons look off while they can't act, but they still take touches, so that a swipe flips a pair
        // that can't seek, like a song that streams, to the songs.
        const seekable = Boolean(state?.seekable) && macPosition() != null && songDuration() > 0;
        for (const id of ["mac-back", "mac-forward"]) {
            const off = pickedEnd || !songs ? !seekable : !state?.title;
            $(id).classList.toggle("off", off);
            $(id).setAttribute("aria-disabled", String(off));
        }
        const time = loop && pickedEnd ? (pickedEnd === "start" ? loop.start : loop.end) : null;
        $("loop-time").textContent = time != null
            ? `${pickedEnd === "start" ? "A" : "B"} ${precise(time)}`
            : loop?.end != null ? `${clock(loop.start)} – ${clock(loop.end)}` : "";
        drawSaveAndNotes();
    }

    /** Every frame while the song view shows: the playhead, the clocks and the bars that changed colour. */
    function tick() {
        if (!state) return;
        const position = heardPosition();
        const duration = songDuration();
        if (position != null && duration > 0) {
            $("mac-elapsed").textContent = clock(position);
            $("mac-left").textContent = `−${clock(Math.max(0, duration - position))}`;
        }
        drawWave();
    }

    /** A failed loop or output action: the icon button turns red, and the error shows over the bar. */
    function failIcon(button, error) {
        button.classList.add("failed");
        $("song-error").textContent = error.message;
        $("song-error").hidden = false;
        setTimeout(() => button.classList.remove("failed"), 6000);
    }

    let drawnBars = null;
    /** The rows that the waveform shows, and the song they belong to. */
    let shownRows = null;
    /** The rows that showed before the instruments changed, and when they changed: the new rows grow out of them. */
    let rowChange = null;
    const ROW_CHANGE = 300;
    /** The waveform moved with the sound on the last frame, so it is drawn once more when the sound stops moving it. */
    let waveMoved = false;
    const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
    const darkScheme = matchMedia("(prefers-color-scheme: dark)");

    /**
     * The waveform as bars, the part played in ink and the rest faded, with the loop in honey. The canvas is drawn
     * again only when a bar changes colour, the loop or the close-up moves, or `force` asks. A bar stands for the same
     * moment of the song while a close-up slides, so the bars move with the song instead of changing in place.
     *
     * While the sound plays on the phone, the part around the playhead pulses with the beats that are heard, as in the
     * iPhone app: the light at the playhead flares on each hit, and the columns just before it swell a little and turn
     * honey. Nothing moves while the song is paused, with Reduce Motion, or while the sound plays on the Mac, whose
     * state carries no level.
     */
    function drawWave(force = false) {
        const canvas = $("wave-canvas");
        const box = $("wave").getBoundingClientRect();
        const duration = songDuration();
        if (!box.width || !duration) return;
        const { from, span } = viewRange();
        const xOf = (time) => ((time - from) / span) * box.width;
        const position = heardPosition() ?? 0;
        const head = xOf(Math.min(position, duration));
        $("playhead").style.transform = `translateX(${head}px)`;
        $("playhead").style.visibility = head < -1 || head > box.width + 1 ? "hidden" : "";
        drawEnds(box.width, xOf);
        if (force) drawnStrip = null;
        drawZoomMap(from, span, duration, position, currentLoop());
        const ratio = window.devicePixelRatio || 1;
        const width = Math.round(box.width * ratio), height = Math.round(box.height * ratio);
        const step = 3 * ratio, barWidth = 2 * ratio;
        const count = Math.max(1, Math.floor(width / step));
        const slot = span / count;
        const played = Math.floor(position / slot);
        const loop = currentLoop();
        const rows = waveRows();
        const rowsKey = rows.map((row) => row.key).join("|");
        const songKey = `${state?.title} ${duration.toFixed(1)}`;
        if (shownRows?.key !== rowsKey || shownRows?.song !== songKey) {
            // Other instruments grow out of the bars that showed before; a new song shows its bars at once.
            rowChange = shownRows?.song === songKey ? { rows: shownRows.rows, at: performance.now() } : null;
            drawLaneNames(rows);
            force = true;
        }
        shownRows = { key: rowsKey, song: songKey, rows };
        const change = rowChange ? Math.min(1, (performance.now() - rowChange.at) / ROW_CHANGE) : 1;
        const grown = change * change * (3 - 2 * change);
        const meter = player.meter();
        const moving = Boolean(meter && state?.playing && !reducedMotion.matches);
        const key = `${width}x${height} ${played} ${from.toFixed(3)} ${span.toFixed(3)} ${waveVersion} ${loop?.start} ${loop?.end}`;
        if (!force && !rowChange && !moving && !waveMoved && key === drawnBars) return;
        drawnBars = key;
        waveMoved = moving;
        const before = rowChange?.rows;
        if (change >= 1) rowChange = null;
        if (canvas.width !== width || canvas.height !== height) {
            canvas.width = width;
            canvas.height = height;
        }
        const context = canvas.getContext("2d");
        context.clearRect(0, 0, width, height);
        const css = getComputedStyle(document.documentElement);
        const ink = css.getPropertyValue("--ink").trim(), muted = css.getPropertyValue("--muted").trim(), honey = css.getPropertyValue("--honey").trim();
        const looped = loop?.end != null ? [loop.start, loop.end] : null;
        // A loop with a start and no end yet covers what the playhead went through since, in honey from the first
        // moment, as on the iPhone.
        const tinted = looped ?? (loop ? [Math.min(loop.start, position), Math.max(loop.start, position)] : null);
        if (tinted) {
            const a = Math.max(0, xOf(tinted[0]) * ratio), b = Math.min(width, xOf(tinted[1]) * ratio);
            context.globalAlpha = 0.16;
            context.fillStyle = honey;
            if (b > a) context.fillRect(a, 0, b - a, height);
        }
        // The light at the playhead, brighter while the sound is loud, that flares and widens on each beat.
        if (moving) {
            const strength = (darkScheme.matches ? 0.2 : 0.13) * (0.6 * meter.level + 1.5 * meter.pulse);
            const reach = 5 + 3 * meter.pulse;
            context.fillStyle = honey;
            for (let d = -5 * reach; d < 5 * reach; d++) {
                context.globalAlpha = strength * Math.exp(-Math.abs(d + 0.5) / reach);
                context.fillRect(Math.round((head + d) * ratio), 0, Math.ceil(ratio), height);
            }
        }
        // The whole song in one waveform, or the instruments' waveforms sharing the height, 4 points apart. Right after
        // the instruments change, the new bars grow out of the old ones: with as many rows as before, each column
        // glides to its new height; with more or fewer rows, the old rows fade out under the new ones.
        const first = Math.floor(from / slot), last = Math.ceil((from + span) / slot);
        const paint = (list, opacity, old) => {
            const gap = list.length > 1 ? 4 * ratio : 0;
            const rowHeight = (height - gap * (list.length - 1)) / list.length;
            list.forEach((row, index) => {
                const top = index * (rowHeight + gap);
                for (let k = first; k < last; k++) {
                    const start = k * slot;
                    if (start >= duration) break;
                    const a = start / duration, b = (start + slot) / duration;
                    let bar = barHeight(row, a, b, rowHeight, ratio);
                    if (old) bar = barHeight(old[index], a, b, rowHeight, ratio) * (1 - grown) + bar * grown;
                    const middle = start + slot / 2;
                    const inLoop = tinted && middle >= tinted[0] && middle <= tinted[1];
                    // How much a beat moves this column: the most at the playhead, fading over about 18 points behind it
                    // and a few ahead of it. The columns rise and fall together, so nothing travels along them.
                    const fromHead = head - xOf(middle);
                    const kick = moving && bar ? meter.pulse * Math.exp(-(fromHead >= 0 ? fromHead / 18 : -fromHead / 4)) : 0;
                    const shown = bar ? bar * (1 + 0.35 * kick) : 1.5 * ratio;
                    const alpha = !bar ? 0.18 : inLoop ? (k < played ? 1 : 0.6) : k < played ? 0.85 : looped ? 0.18 : 0.3;
                    const x = Math.round(((start - from) / span) * width), y = top + (rowHeight - shown) / 2;
                    context.fillStyle = inLoop ? honey : k < played ? ink : muted;
                    context.globalAlpha = opacity * Math.min(1, alpha + kick * 0.3);
                    context.fillRect(x, y, barWidth, shown);
                    if (kick > 0.01 && !inLoop) {
                        context.fillStyle = honey;
                        context.globalAlpha = opacity * Math.min(1, alpha + kick * 0.3) * Math.min(1, kick * 0.5);
                        context.fillRect(x, y, barWidth, shown);
                    }
                }
            });
        };
        const glides = before && before.length === rows.length;
        if (before && !glides) paint(before, 1 - grown, null);
        paint(rows, before && !glides ? grown : 1, glides ? before : null);
        context.globalAlpha = 1;
    }

    /** The height of a row's bar for the part of the song between `a` and `b` (shares of its length), or 0 for a moment
     * that wasn't heard yet or an instrument that is silent there. A bar shows the highest of the heights under it. */
    function barHeight(row, a, b, height, ratio) {
        const levels = row?.levels;
        if (!levels?.length) return 0;
        const from = Math.floor(a * levels.length), to = Math.min(levels.length, Math.max(from + 1, Math.floor(b * levels.length)));
        let level = 0;
        for (let j = from; j < to; j++) level = Math.max(level, levels[j]);
        return level > 0 ? Math.max(2 * ratio, level * height) : 0;
    }

    function drawEnds(width, xOf) {
        const loop = currentLoop();
        for (const end of ["start", "end"]) {
            const element = $(`end-${end}`);
            const time = loop ? (end === "start" ? loop.start : loop.end) : null;
            const x = time == null ? null : xOf(time);
            element.hidden = x == null || x < -2 || x > width + 2;
            if (element.hidden) continue;
            element.style.left = `${x}px`;
            element.classList.toggle("flip", end === "start" ? x < 24 : x > width - 24);
            element.classList.toggle("selected", pickedEnd === end);
        }
    }

    let moveTimer = 0;
    let moveSentAt = 0;
    /** Moves an end here at once, and on the Mac at most every 150 ms while a finger drags it, then where it stops. */
    function moveEnd(end, time, final) {
        const loop = currentLoop();
        if (!loop || (end === "end" && loop.end == null)) return;
        const seconds = clampEnd(loop, end, time);
        changeLoop({ ...loop, [end]: seconds });
        clearTimeout(moveTimer);
        const send = () => {
            moveSentAt = performance.now();
            api("/api/loop", { action: "move", which: end, seconds }).catch(() => {});
        };
        if (final || performance.now() - moveSentAt > 150) send();
        else moveTimer = setTimeout(send, 150);
    }

    function timeAt(clientX) {
        const box = $("wave").getBoundingClientRect();
        const { from, span } = viewRange();
        return Math.min(songDuration(), from + Math.min(1, Math.max(0, (clientX - box.left) / box.width)) * span);
    }

    // A tap moves the song there, and so does a slide, with the playhead under the finger until it lifts. Holding still
    // for a moment and then sliding makes a loop of the part that the finger covers. A drag on a tab moves that end,
    // and a tap on a tab picks it for the buttons beside play, and a second tap lets it go.
    let gesture = null;
    const HOLD_TO_LOOP = 400;
    function showSelection(from, to) {
        const box = $("wave").getBoundingClientRect();
        const a = Math.max(box.left, Math.min(from, to)), b = Math.min(box.right, Math.max(from, to));
        const selection = $("wave-selection");
        selection.hidden = false;
        selection.style.left = `${a - box.left}px`;
        selection.style.width = `${Math.max(2, b - a)}px`;
    }
    // Fingers on the waveform and on the strip of the whole song under a close-up, by touch identifier, or the mouse.
    // A phone's fingers come from touch events, whose list of touches is always whole. With pointer events, the waveform
    // on an iPhone missed the lift of a finger that left it during a pinch (WebKit bug 220196 is about the same capture),
    // and that finger stayed counted, so every later touch read as the second finger of a pinch.
    // Two fingers zoom the waveform in or out, and stop whatever the first finger was doing. The second finger counts
    // wherever it lands while the first is on the waveform, since a pinch rarely fits in the waveform's height.
    const fingers = new Map();
    let pinch = null;
    const fingerDistance = () => {
        const [a, b] = [...fingers.values()];
        return Math.max(24, Math.hypot(a.x - b.x, a.y - b.y));
    };
    const onStrip = (target) => Boolean(target?.closest?.("#zoom-map"));
    const onWave = (target) => Boolean(target?.closest?.("#wave, #zoom-map"));

    /** The moment of the song under `clientX` on the strip of the whole song. */
    function stripTimeAt(clientX) {
        const box = $("zoom-map").getBoundingClientRect();
        return songDuration() * Math.min(1, Math.max(0, (clientX - box.left) / Math.max(1, box.width)));
    }

    function fingerDown(id, x, y, target) {
        if (!songDuration()) return false;
        fingers.set(id, { x, y });
        if (fingers.size === 2) {
            if (gesture) {
                clearTimeout(gesture.hold);
                gesture = null;
                scrubTime = null;
                $("wave-selection").hidden = true;
            }
            frozenFrom = null;
            released = null;
            zoomAnimation = null;
            pinch = { distance: fingerDistance(), zoom };
            drawWave(true);
            return true;
        }
        if (fingers.size > 2 || pinch || !state?.seekable) return true;
        // The strip moves the song over its whole length, as the HUD's does, and the close-up follows.
        if (onStrip(target)) {
            gesture = { id, x, end: null, moved: false, mode: "strip", hold: 0 };
            scrubTime = stripTimeAt(x);
            tick();
            return true;
        }
        const end = target?.closest?.(".loop-end")?.dataset.end ?? null;
        if (currentZoom() > 1.001) frozenFrom = viewRange().from;
        gesture = { id, x, end, moved: false, mode: end ? "end" : "tap", hold: 0 };
        if (!end) {
            const mine = gesture;
            mine.hold = setTimeout(() => {
                if (gesture !== mine || mine.mode !== "tap") return;
                mine.mode = "select";
                showSelection(mine.x, mine.x);
            }, HOLD_TO_LOOP);
        }
        return true;
    }

    function fingerMove(id, x, y) {
        const finger = fingers.get(id);
        if (!finger) return;
        finger.x = x;
        finger.y = y;
        if (pinch) {
            if (fingers.size < 2) return;
            autoZoomed = false;
            return setZoom((pinch.zoom * fingerDistance()) / pinch.distance, false);
        }
        if (!gesture || id !== gesture.id) return;
        if (gesture.mode === "strip") {
            scrubTime = stripTimeAt(x);
            return tick();
        }
        if (!gesture.moved && Math.abs(x - gesture.x) < 6) return;
        gesture.moved = true;
        if (gesture.mode === "end") return moveEnd(gesture.end, timeAt(x), false);
        if (gesture.mode === "tap") {
            clearTimeout(gesture.hold);
            gesture.mode = "scrub";
        }
        if (gesture.mode === "select") return showSelection(gesture.x, x);
        scrubTime = timeAt(x);
        tick();
    }

    function fingerUp(id, x, cancelled) {
        if (!fingers.delete(id)) return;
        if (pinch) {
            if (fingers.size < 2) {
                pinch = null;
                // A pinch that barely zoomed shows the whole song.
                if (zoom < 1.1) setZoom(1, true);
            }
            return;
        }
        if (!gesture || id !== gesture.id) return;
        const { x: startX, end, moved, mode, hold } = gesture;
        gesture = null;
        clearTimeout(hold);
        if (frozenFrom != null) {
            released = { from: frozenFrom, at: performance.now() };
            frozenFrom = null;
        }
        scrubTime = null;
        $("wave-selection").hidden = true;
        if (cancelled) return drawWave(true);
        if (mode === "end") {
            if (moved) return moveEnd(end, timeAt(x), true);
            pickedEnd = pickedEnd === end ? null : end;
            return drawTransport();
        }
        if (mode === "select") {
            const a = timeAt(Math.min(startX, x)), b = timeAt(Math.max(startX, x));
            if (b - a < 0.25) return;
            pickedEnd = null;
            changeLoop({ start: a, end: b });
            zoomToLoop({ start: a, end: b });
            api("/api/loop", { action: "set", start: a, end: b }).catch((error) => failIcon($("loop-button"), error));
            return;
        }
        pickedEnd = null;
        const seconds = mode === "strip" ? stripTimeAt(x) : timeAt(x);
        state.position = seconds;
        stateAt = performance.now();
        drawTransport();
        transport({ action: "seek", seconds });
    }

    // A finger that the screen no longer has lifted where the page heard nothing of it.
    function forgetLifted(touches) {
        const down = new Set([...touches].map((touch) => touch.identifier));
        for (const [id, finger] of [...fingers]) if (id !== "mouse" && !down.has(id)) fingerUp(id, finger.x, true);
    }
    function touchStart(event) {
        forgetLifted(event.touches);
        let used = false;
        for (const touch of event.changedTouches) {
            if (fingers.has(touch.identifier) || (!onWave(touch.target) && fingers.size !== 1)) continue;
            used = fingerDown(touch.identifier, touch.clientX, touch.clientY, touch.target) || used;
        }
        if (used) event.preventDefault();
        followTouches(fingers.size > 0);
    }
    function touchMove(event) {
        let ours = false;
        for (const touch of event.changedTouches) {
            if (!fingers.has(touch.identifier)) continue;
            ours = true;
            fingerMove(touch.identifier, touch.clientX, touch.clientY);
        }
        if (ours) event.preventDefault();
    }
    function touchEnd(event) {
        for (const touch of event.changedTouches) fingerUp(touch.identifier, touch.clientX, event.type === "touchcancel");
        forgetLifted(event.touches);
        if (!fingers.size) followTouches(false);
    }
    // The whole page's touches are followed only while a finger is on the waveform, so that scrolling elsewhere never
    // waits for the page.
    let following = false;
    function followTouches(on) {
        if (on === following) return;
        following = on;
        const method = on ? "addEventListener" : "removeEventListener";
        document[method]("touchstart", touchStart, { capture: true, passive: false });
        document[method]("touchmove", touchMove, { capture: true, passive: false });
        document[method]("touchend", touchEnd, { capture: true });
        document[method]("touchcancel", touchEnd, { capture: true });
    }
    for (const element of [$("wave"), $("zoom-map")]) {
        element.addEventListener("touchstart", touchStart, { passive: false });
        // A mouse or a pen: one pointer, held by the element that it pressed.
        element.addEventListener("pointerdown", (event) => {
            if (event.pointerType === "touch" || event.button > 0) return;
            if (!fingerDown("mouse", event.clientX, event.clientY, event.target)) return;
            element.setPointerCapture(event.pointerId);
            event.preventDefault();
        });
        element.addEventListener("pointermove", (event) => { if (event.pointerType !== "touch") fingerMove("mouse", event.clientX, event.clientY); });
        element.addEventListener("pointerup", (event) => { if (event.pointerType !== "touch") fingerUp("mouse", event.clientX, false); });
        element.addEventListener("pointercancel", (event) => { if (event.pointerType !== "touch") fingerUp("mouse", event.clientX, true); });
    }
    addEventListener("resize", () => drawWave(true));

    /** A long press on the loop button loops the whole song, which repeats it. */
    function loopWholeSong() {
        const duration = songDuration();
        if (!duration) return;
        // A hair before the end, so that another player loops before it moves on to the next song.
        const end = Math.max(0.3, duration - 0.1);
        pickedEnd = null;
        changeLoop({ start: 0, end });
        api("/api/loop", { action: "set", start: 0, end }).catch((error) => failIcon($("loop-button"), error));
    }

    /** The loop spans the whole song, as a long press on the loop button or on the record makes it. */
    function wholeSongLooped(loop = currentLoop()) {
        const duration = songDuration();
        return Boolean(loop && loop.end != null && duration && loop.start <= 0.05 && loop.end >= duration - 0.35);
    }

    /** Repeat song, the web remote's way: a loop of the whole song, which the loop button's long press turns on and off. */
    function toggleRepeat() {
        if (!state?.title || !songDuration() || !state.seekable) return;
        if (!wholeSongLooped()) return loopWholeSong();
        pickedEnd = null;
        changeLoop(null);
        if (autoZoomed) zoomOut();
        api("/api/loop", { action: "clear" }).catch((error) => failIcon($("loop-button"), error));
    }

    function loopButton() {
        const button = $("loop-button");
        let held = 0;
        let wholeSong = false;
        button.addEventListener("pointerdown", () => {
            if (button.disabled) return;
            wholeSong = false;
            clearTimeout(held);
            held = setTimeout(() => {
                wholeSong = true;
                navigator.vibrate?.(10);
                toggleRepeat();
            }, 500);
        });
        for (const name of ["pointerup", "pointercancel", "pointerleave"]) button.addEventListener(name, () => clearTimeout(held));
        button.addEventListener("contextmenu", (event) => event.preventDefault());
        button.addEventListener("click", () => {
            if (wholeSong) {
                wholeSong = false;
                return;
            }
            pressLoop();
        });
    }

    /** The loop button works as R does on the Mac: it starts the loop where the song is, ends it, then clears it. */
    function pressLoop() {
        const loop = currentLoop();
        const position = heardPosition() ?? 0;
        if (!loop) changeLoop({ start: position, end: null });
        else if (loop.end == null) {
            const ended = { ...loop, end: Math.max(position, loop.start + 0.25) };
            changeLoop(ended);
            zoomToLoop(ended);
        } else {
            pickedEnd = null;
            changeLoop(null);
            if (autoZoomed) zoomOut();
        }
        // The Mac is ahead of what the phone plays, so it is told by how much the press is behind it.
        const behind = output === "phone" && state?.playing ? player.lag() * (state.speed || 1) : 0;
        api("/api/loop", { action: "press", behind }).catch((error) => failIcon($("loop-button"), error));
    }

    /** The pair of buttons beside play, as the iPhone's Skip buttons setting picks it: "seconds" for 5 seconds back and
     * forward, "songs" for the previous and the next song. Kept on this phone. */
    const SKIP_KEY = "muskey:skip-buttons";
    function skipPair() {
        try {
            return localStorage.getItem(SKIP_KEY) === "songs" ? "songs" : "seconds";
        } catch {
            return "seconds";
        }
    }
    function setSkipPair(pair) {
        try {
            localStorage.setItem(SKIP_KEY, pair);
        } catch {}
        drawTransport();
        drawLoopControls();
        if (!$("settings").hidden) drawSettings();
    }

    /** When a swipe last flipped the pair, so that the tap that its lift may make doesn't skip. */
    let flippedAt = -Infinity;

    /** A swipe up or down on either button turns both over to the other pair, around their horizontal middle: a swipe
     * up turns their tops away, a swipe down turns them towards the eye, as on the iPhone. */
    function flipSkips(up) {
        flippedAt = performance.now();
        navigator.vibrate?.(10);
        const next = skipPair() === "songs" ? "seconds" : "songs";
        const buttons = [$("mac-back"), $("mac-forward")];
        if (matchMedia("(prefers-reduced-motion: reduce)").matches || !buttons[0].animate) return setSkipPair(next);
        const half = 150, away = up ? 90 : -90;
        const turns = buttons.map((button) => button.animate(
            [{ transform: "perspective(160px) rotateX(0deg)" }, { transform: `perspective(160px) rotateX(${away}deg)` }],
            { duration: half, easing: "cubic-bezier(0.4, 0, 1, 1)", fill: "forwards" },
        ));
        turns[0].finished.then(() => {
            setSkipPair(next);
            buttons.forEach((button, index) => {
                button.animate(
                    [{ transform: `perspective(160px) rotateX(${-away}deg)` }, { transform: "perspective(160px) rotateX(0deg)" }],
                    { duration: half * 1.4, easing: "cubic-bezier(0.2, 0.9, 0.3, 1)" },
                );
                turns[index].cancel();
            });
        }, () => setSkipPair(next));
    }

    /**
     * Runs `action` as a finger or the mouse goes down on `element`, for a control whose tap means one thing only: no
     * hold, double tap or swipe of its own, and no scrolling list under it. The click after the lift is skipped; a
     * click with no press before it, from Enter, Space, a screen reader or `element.click()`, still acts. A press that
     * slid off never gets its click, so it counts only while its lift is under a second old.
     */
    function onPress(element, action) {
        let pressed = false;
        let liftedAt = 0;
        element.addEventListener("pointerdown", (event) => {
            if (!event.isPrimary || event.button > 0 || element.disabled) return;
            pressed = true;
            liftedAt = 0;
            action(event);
        });
        for (const type of ["pointerup", "pointercancel"]) element.addEventListener(type, () => { liftedAt = performance.now(); });
        element.addEventListener("click", (event) => {
            const skip = pressed && (liftedAt === 0 || performance.now() - liftedAt < 1000);
            pressed = false;
            if (!skip) action(event);
        });
    }

    /** The buttons beside play: 5 seconds back or forward, the previous or the next song, or while a tab is picked, its
     * end by 20 ms, again and again while the finger stays down. */
    function stepButton(id, direction) {
        const button = $(id);
        let delay = 0;
        let repeat = 0;
        // The finger that holds the button, and when it went down. Any release stops the nudges: on the button, after
        // it moved off the button, or one that the page never heard because the page went away.
        let finger = null;
        let since = 0;
        const stop = () => {
            clearTimeout(delay);
            clearInterval(repeat);
            delay = repeat = 0;
        };
        const release = (event) => {
            if (finger == null || (event?.pointerId != null && event.pointerId !== finger)) return;
            finger = null;
            stop();
            const loop = currentLoop();
            if (loop && pickedEnd) moveEnd(pickedEnd, pickedEnd === "start" ? loop.start : loop.end, true);
        };
        const nudge = () => {
            const loop = currentLoop();
            if (finger == null || !loop || !pickedEnd || performance.now() - since > 15000) return release();
            const time = pickedEnd === "start" ? loop.start : loop.end;
            moveEnd(pickedEnd, time + direction * 0.02, false);
        };
        // A finger that goes up or down far or fast enough flips the pair when it lifts, wherever it lifts.
        let swipe = null;
        button.addEventListener("pointerdown", (event) => {
            if (event.button > 0) return;
            swipe = pickedEnd ? null : { id: event.pointerId, x: event.clientX, y: event.clientY, at: event.timeStamp };
            if (!pickedEnd || button.classList.contains("off")) return;
            stop();
            finger = event.pointerId;
            since = performance.now();
            button.setPointerCapture?.(event.pointerId);
            nudge();
            delay = setTimeout(() => (repeat = setInterval(nudge, 60)), 400);
        });
        addEventListener("pointerup", (event) => {
            if (!swipe || event.pointerId !== swipe.id) return;
            const dx = event.clientX - swipe.x, dy = event.clientY - swipe.y;
            const fast = Math.abs(dy) / Math.max(1, event.timeStamp - swipe.at) > 0.4;
            swipe = null;
            if (Math.abs(dy) > Math.abs(dx) * 1.2 && (Math.abs(dy) > 22 || (fast && Math.abs(dy) > 10))) flipSkips(dy < 0);
        });
        addEventListener("pointercancel", () => (swipe = null));
        for (const name of ["pointerup", "pointercancel", "lostpointercapture"]) button.addEventListener(name, release);
        for (const name of ["pointerup", "pointercancel"]) addEventListener(name, release);
        for (const name of ["touchend", "touchcancel", "blur"]) addEventListener(name, () => release());
        document.addEventListener("visibilitychange", () => release());
        button.addEventListener("contextmenu", (event) => event.preventDefault());
        button.addEventListener("click", () => {
            if (pickedEnd || button.classList.contains("off") || performance.now() - flippedAt < 600) return;
            if (skipPair() === "seconds") return transport({ action: direction < 0 ? "back" : "forward" });
            // Next on the last song of Muskey Player's list and Previous on its first one do nothing, as on the record.
            if (!state?.title || (direction > 0 ? state.hasNext === false : state.hasPrevious === false)) return;
            navigator.vibrate?.(10);
            skipSong(direction > 0);
        });
    }

    // MARK: Output: the Mac, or this phone through a live stream of the Mac's output

    let output = "mac";

    /** WebCodecs decodes the compressed stream without a delay, and browsers offer it only on secure pages: HTTPS, or
     * this device's own address. Safari has `AudioDecoder` on a plain HTTP page as well, where it decodes nothing, so
     * the page asks the decoder, and a decoder that fails once makes the page ask for PCM from then on. */
    let webCodecs = window.isSecureContext && typeof AudioDecoder === "function";
    const decodesAAC = (async () => {
        try {
            if (!webCodecs) return false;
            return (await AudioDecoder.isConfigSupported({ codec: "mp4a.40.2", sampleRate: 48000, numberOfChannels: 2 })).supported === true;
        } catch {
            return false;
        }
    })();
    decodesAAC.then((supported) => {
        webCodecs = supported;
        if (!$("settings").hidden) drawSettings();
    });
    const STREAM_KEY = "muskey:stream";

    /** The stream picked in Settings: compressed by default where WebCodecs decodes it, uncompressed otherwise, since the
     * audio element plays the compressed stream seconds behind the Mac. */
    function streamChoice() {
        try {
            const picked = localStorage.getItem(STREAM_KEY);
            if (picked === "compressed" || picked === "uncompressed") return picked;
        } catch {}
        return webCodecs ? "compressed" : "uncompressed";
    }

    /** The output that was picked by hand in the output menu, kept for the next visits. Without one, a phone plays every
     * new song itself: a song of Recents or Files, a link, an upload, Play on a paused song, or the playing song that
     * the Now row opens. */
    const OUTPUT_KEY = "muskey:output";
    function pickedOutput() {
        try {
            return localStorage.getItem(OUTPUT_KEY);
        } catch {
            return null;
        }
    }
    function pickOutput(next) {
        try {
            localStorage.setItem(OUTPUT_KEY, next);
        } catch {}
        setOutput(next);
    }
    /** This page plays new songs on the phone: a touch screen, and Mac never picked by hand. */
    function phoneByDefault() {
        return pickedOutput() !== "mac" && matchMedia("(pointer: coarse)").matches;
    }
    /** Called first in a tap that starts a song, since iOS lets Web Audio start only inside one. */
    function preferPhone() {
        if (output !== "phone" && phoneByDefault()) setOutput("phone");
    }

    /** Plays /api/stream, read from one long request and scheduled about a quarter of a second ahead in an AudioContext,
     * which starts inside the tap, as iOS asks. The stream is AAC that WebCodecs decodes here, about 70 MB an hour, or
     * 16-bit stereo PCM, ten times that, in a browser without the decoder. */
    const player = (() => {
        let context = null;
        let gain = null;
        let abort = null;
        let playAt = 0;
        let generation = 0;
        /** After a pause tapped on the phone: what was scheduled fades out in 60 ms, and what still arrives from the Mac,
         * the end of its fade and the silence after it, is left out until a play. */
        let held = false;
        const sources = new Set();
        // What arrived since the last report, for the Mac's log: seconds of audio, their loudest sample, and the data.
        let receivedSeconds = 0;
        let receivedBytes = 0;
        let peak = 0;
        let format = "pcm";
        setInterval(() => {
            if (!context || abort === null) return;
            const db = peak > 0 ? Math.round(20 * Math.log10(peak)) : -Infinity;
            report(`stream: ${receivedSeconds.toFixed(1)} s received in 10 s as ${format} (${Math.round(receivedBytes / 1000)} kB), peak ${db} dB, ${Math.round((playAt - context.currentTime) * 1000)} ms ahead${leftOut ? `, ${leftOut.toFixed(2)} s left out` : ""}`, "debug");
            leftOut = 0;
            receivedSeconds = 0;
            receivedBytes = 0;
            peak = 0;
        }, 10000);

        let aacFailed = false;
        /** When the last bytes of the stream arrived, to notice a stream that stopped without an error. */
        let lastBytesAt = 0;

        // The meter of what the stream plays, for the waveform's motion, as the iPhone app measures its output. It reads
        // the sound before the volume, so the tests' muted stream still moves the waveform.
        let analyser = null;
        let samples = null;
        const metered = { at: 0, level: 0, average: 0, pulse: 0 };
        /** The readings of the last moments, by the context's time, since the output is heard later than it is read. */
        const readings = [];

        function ensureContext() {
            if (!context) {
                if (navigator.audioSession) navigator.audioSession.type = "playback";
                context = new AudioContext();
                gain = context.createGain();
                gain.gain.value = testMute ? 0 : 1;
                gain.connect(context.destination);
                analyser = context.createAnalyser();
                analyser.fftSize = 1024;
                samples = new Float32Array(analyser.fftSize);
                context.onstatechange = () => {
                    if (abort === null) return;
                    report(`stream: the audio is ${context.state}`, "info");
                    wake("the audio stopped");
                };
            }
            return context.resume();
        }

        /** iOS stops the page's audio when another app plays sound or the phone switches apps ("interrupted", or
         * "suspended"), and doesn't start it again, so the phone went quiet while the Mac played on. The page starts it
         * again as soon as iOS allows: when the audio changes state, when the page shows again, on any tap, and every
         * second until it runs. */
        function wake(reason) {
            if (abort === null && !element) return;
            if (element) {
                if (element.paused && !held) element.play().catch(() => {});
                return;
            }
            if (!context || context.state === "running" || context.state === "closed") return;
            context.resume().then(() => {
                // The clock stopped while the audio did, so the next frames are scheduled from now.
                playAt = 0;
                report(`stream: the audio runs again (${reason})`, "info");
            }).catch(() => {});
        }
        document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") wake("the page shows again"); });
        addEventListener("pageshow", () => wake("the page shows again"));
        addEventListener("focus", () => wake("the page has focus again"));
        addEventListener("pointerdown", () => wake("a tap"), true);
        setInterval(() => {
            wake("a second passed");
            // A stream that sent nothing for 4 seconds is connected again; iOS can end the request in the background
            // without an error, and the reader then waits forever.
            if (abort !== null && !element && lastBytesAt && performance.now() - lastBytesAt > 4000) {
                report("stream: nothing arrived for 4 s, connecting again", "info");
                lastBytesAt = 0;
                abort.abort();
            }
        }, 1000);

        async function run(mine) {
            // Failures in a row, which space the tries out up to 5 seconds while the Mac sleeps or is away.
            let failures = 0;
            while (mine === generation) {
                const request = new AbortController();
                abort = request;
                try {
                    const asked = !aacFailed && streamChoice() === "compressed" && (await decodesAAC);
                    const response = await fetch(asked ? "/api/stream?format=aac" : "/api/stream", { cache: "no-store", signal: request.signal });
                    if (!response.ok) throw new Error(`the stream answered ${response.status}`);
                    failures = 0;
                    // The Mac sends PCM when it can't encode AAC at its output's rate.
                    const aac = (response.headers.get("Content-Type") || "").startsWith("audio/aac");
                    const rate = Number(response.headers.get("X-Sample-Rate")) || 48000;
                    format = aac ? "aac" : "pcm";
                    report(`stream connected at ${rate} Hz as ${format}, the context runs at ${context.sampleRate} Hz (${context.state})`, "info");
                    const reader = response.body.getReader();
                    playAt = 0;
                    lastBytesAt = performance.now();
                    if (aac) {
                        await readAAC(reader, rate, mine);
                    } else {
                        let carry = new Uint8Array(0);
                        for (;;) {
                            const { value, done } = await reader.read();
                            if (done || mine !== generation) break;
                            receivedBytes += value.length;
                            lastBytesAt = performance.now();
                            const bytes = new Uint8Array(carry.length + value.length);
                            bytes.set(carry);
                            bytes.set(value, carry.length);
                            const usable = bytes.length - (bytes.length % 4);
                            carry = bytes.slice(usable);
                            schedule(new DataView(bytes.buffer, 0, usable), usable / 4, rate);
                        }
                    }
                } catch (error) {
                    if (mine !== generation) return;
                    if (failures++ === 0) report(`stream: ${error.message}`);
                }
                // A request that the page stopped reading, after a failed decoder, would still count as a listener.
                request.abort();
                // The Mac closes the stream when its output changes rate, and the page connects again at once.
                if (mine === generation) await new Promise((resolve) => setTimeout(resolve, Math.min(5000, 300 * 2 ** Math.min(failures, 5))));
            }
        }

        /** Splits the stream into its ADTS frames, which carry their length, and decodes them in order. */
        async function readAAC(reader, rate, mine) {
            let failed = null;
            const decoder = new AudioDecoder({
                output: (data) => {
                    try {
                        scheduleDecoded(data);
                    } finally {
                        data.close();
                    }
                },
                error: (error) => (failed = error),
            });
            decoder.configure({ codec: "mp4a.40.2", sampleRate: rate, numberOfChannels: 2 });
            let carry = new Uint8Array(0);
            let timestamp = 0;
            try {
                for (;;) {
                    const { value, done } = await reader.read();
                    if (done || mine !== generation) break;
                    if (failed) {
                        aacFailed = true;
                        throw new Error(`the AAC decoder failed (${failed.message}), switching to PCM`);
                    }
                    receivedBytes += value.length;
                    lastBytesAt = performance.now();
                    const bytes = new Uint8Array(carry.length + value.length);
                    bytes.set(carry);
                    bytes.set(value, carry.length);
                    let at = 0;
                    while (bytes.length - at >= 7) {
                        // A frame starts with 12 bits set; anything else is skipped until the next one.
                        if (bytes[at] !== 0xff || (bytes[at + 1] & 0xf0) !== 0xf0) {
                            at++;
                            continue;
                        }
                        const length = ((bytes[at + 3] & 0x03) << 11) | (bytes[at + 4] << 3) | (bytes[at + 5] >> 5);
                        if (length < 7) {
                            at++;
                            continue;
                        }
                        if (bytes.length - at < length) break;
                        decoder.decode(new EncodedAudioChunk({ type: "key", timestamp, data: bytes.slice(at, at + length) }));
                        timestamp += (1024 / rate) * 1e6;
                        at += length;
                    }
                    carry = bytes.slice(at);
                }
            } finally {
                if (decoder.state !== "closed") decoder.close();
            }
        }

        function scheduleDecoded(data) {
            const frames = data.numberOfFrames;
            if (!frames || !context) return;
            const buffer = context.createBuffer(2, frames, data.sampleRate);
            for (let channel = 0; channel < 2; channel++) {
                data.copyTo(buffer.getChannelData(channel), { planeIndex: Math.min(channel, data.numberOfChannels - 1), format: "f32-planar" });
            }
            let loudest = 0;
            for (const samples of [buffer.getChannelData(0), buffer.getChannelData(1)]) {
                for (let i = 0; i < frames; i++) loudest = Math.max(loudest, Math.abs(samples[i]));
            }
            queue(buffer, loudest);
        }

        function schedule(view, frames, rate) {
            if (!frames || !context) return;
            const buffer = context.createBuffer(2, frames, rate);
            const left = buffer.getChannelData(0);
            const right = buffer.getChannelData(1);
            let loudest = 0;
            for (let i = 0; i < frames; i++) {
                left[i] = view.getInt16(i * 4, true) / 32768;
                right[i] = view.getInt16(i * 4 + 2, true) / 32768;
                loudest = Math.max(loudest, Math.abs(left[i]), Math.abs(right[i]));
            }
            queue(buffer, loudest);
        }

        /** Audio was left out and the sound is faded out up to `playAt`. */
        let cut = false;
        /** Seconds of audio left out since the last report. */
        let leftOut = 0;
        function queue(buffer, loudest) {
            receivedSeconds += buffer.duration;
            peak = Math.max(peak, loudest);
            if (held) return;
            const now = context.currentTime;
            // Too close to the speaker after a gap: start again a quarter second ahead. Too far ahead after a burst, like
            // the first frames out of the AAC decoder or a stall on Wi-Fi: leave this part out, so that the phone stays
            // close to the Mac. Moving playAt back instead would play two parts over each other.
            if (playAt < now + 0.03) {
                playAt = now + 0.25;
                if (cut) {
                    // The fade out before the part left out has played, and nothing after it faded back in.
                    cut = false;
                    gain.gain.cancelScheduledValues(now);
                    gain.gain.setValueAtTime(testMute ? 0 : 1, now);
                }
            } else if (playAt > now + (cut ? 0.28 : 0.45)) {
                // The sound fades out over the last 8 ms before the part left out and back in after it, since a
                // waveform cut in the middle clicks. Once audio is left out, it is left out until the phone is back
                // near a quarter second: stopping right under the limit would cut again at every late packet.
                if (!cut) {
                    cut = true;
                    if (!testMute) {
                        gain.gain.setValueAtTime(1, playAt - 0.008);
                        gain.gain.linearRampToValueAtTime(0, playAt);
                    }
                }
                leftOut += buffer.duration;
                return;
            }
            if (cut) {
                cut = false;
                if (!testMute) {
                    gain.gain.setValueAtTime(0, playAt);
                    gain.gain.linearRampToValueAtTime(1, playAt + 0.008);
                }
            }
            const source = context.createBufferSource();
            source.buffer = buffer;
            source.connect(gain);
            source.connect(analyser);
            source.start(playAt);
            sources.add(source);
            source.onended = () => sources.delete(source);
            playAt += buffer.duration;
        }

        /** The compressed stream without WebCodecs: the browser's audio element plays it, a few seconds behind the Mac,
         * since it buffers a compressed stream before it starts. iOS lets an element play only after a tap played it,
         * so the tap of an upload primes one for the stream that starts once the file is picked. */
        let element = null;
        let primed = null;
        let elementAt = 0;
        /** Seconds from asking for the stream to hearing it, which is how far the element plays behind the Mac. */
        let elementDelay = 0;
        /** The element failed twice in a row, as it does at an output rate that the Mac can't compress: PCM from then on. */
        let elementFailed = false;
        let elementFailures = 0;
        const elementMode = () => streamChoice() === "compressed" && !webCodecs && !elementFailed;

        function startElement(mine) {
            element = primed ?? new Audio();
            primed = null;
            element.muted = testMute;
            element.src = `/api/stream?format=aac&element=1&t=${Date.now()}`;
            elementAt = performance.now();
            format = "aac in the audio element";
            const started = element;
            started.addEventListener("playing", () => {
                if (mine !== generation) return;
                elementFailures = 0;
                elementDelay = (performance.now() - elementAt) / 1000 - started.currentTime;
                report(`stream: the audio element plays, ${elementDelay.toFixed(1)} s after it asked`, "info");
            }, { once: true });
            // The Mac ends the stream when its output changes rate, and a network that dropped ends it with an error. An
            // element starts neither again, so the page gives it the stream once more.
            const again = (why) => {
                if (mine !== generation || element !== started) return;
                if (++elementFailures >= 2) {
                    report(`stream: the audio element ${why} again, switching to PCM`, "info");
                    elementFailed = true;
                    started.pause();
                    started.removeAttribute("src");
                    element = null;
                    ensureContext().catch(() => {});
                    return run(mine);
                }
                report(`stream: the audio element ${why}, connecting again`, "info");
                setTimeout(() => {
                    if (mine !== generation || element !== started) return;
                    started.src = `/api/stream?format=aac&element=1&t=${Date.now()}`;
                    elementAt = performance.now();
                    started.play().catch(() => {});
                }, 1000);
            };
            started.addEventListener("error", () => again(`failed (${started.error?.code ?? "unknown"})`));
            started.addEventListener("ended", () => again("reached the end of the stream"));
            return started.play();
        }

        return {
            /** Called from the tap on Phone. */
            start() {
                const mine = ++generation;
                if (elementMode()) return startElement(mine);
                const resumed = ensureContext();
                run(mine);
                return resumed;
            },
            /** Called from a tap that may start the stream later, outside of it. */
            unlock() {
                if (!elementMode()) return ensureContext().catch(() => {});
                primed = primed ?? new Audio();
                primed.play().catch(() => {});
            },
            /** The stream that `unlock` prepared for never started. */
            relock() {
                if (abort === null && !element) context?.suspend();
            },
            stop() {
                generation++;
                abort?.abort();
                abort = null;
                lastBytesAt = 0;
                context?.suspend();
                if (element) {
                    element.pause();
                    element.removeAttribute("src");
                    element.load();
                    element = null;
                }
            },
            hold() {
                if (held) return;
                held = true;
                if (element) element.muted = true;
                if (!context || !gain) return;
                const now = context.currentTime;
                gain.gain.cancelScheduledValues(now);
                gain.gain.setValueAtTime(gain.gain.value, now);
                gain.gain.linearRampToValueAtTime(0, now + 0.06);
                for (const source of sources) {
                    try {
                        source.stop(now + 0.07);
                    } catch {}
                }
                sources.clear();
                playAt = 0;
                cut = false;
            },
            release() {
                if (!held) return;
                held = false;
                if (element) element.muted = testMute;
                if (!context || !gain) return;
                const now = context.currentTime;
                gain.gain.cancelScheduledValues(now);
                gain.gain.setValueAtTime(testMute ? 0 : 1, now);
            },
            /**
             * How loud the stream plays at the moment that is heard, read once a frame: `level` from 0 (−48 dBFS or
             * quieter) to 1, and `pulse` from 0 to 1, which jumps on a beat or a hit by how much louder it is than the
             * last half second, then falls to a third every 120 ms. Null while the stream doesn't play here, and with
             * the audio element, whose sound the page can't read.
             */
            meter() {
                if (!analyser || element || held || abort === null || context.state !== "running") {
                    metered.at = 0;
                    readings.length = 0;
                    return null;
                }
                const now = context.currentTime;
                const first = !metered.at;
                const seconds = first ? 0 : Math.min(0.1, Math.max(0, now - metered.at));
                metered.at = now;
                analyser.getFloatTimeDomainData(samples);
                let sum = 0;
                for (const sample of samples) sum += sample * sample;
                const rms = Math.sqrt(sum / samples.length);
                metered.level = rms > metered.level ? rms : metered.level * Math.exp(-seconds / 0.25);
                // A beat stands out from the sound around it: the rise over the average of the last half second or so,
                // which a long loud part catches up with. Near silence, noise would count, so it doesn't.
                metered.average = first ? rms : metered.average + (rms - metered.average) * (1 - Math.exp(-seconds / 0.6));
                const rise = rms > 0.003 && metered.average > 1e-5 ? 20 * Math.log10(rms / metered.average) : 0;
                const hit = Math.min(1, Math.max(0, (rise - 1) / 5));
                metered.pulse = Math.max(hit, metered.pulse * Math.exp(-seconds / 0.12));
                const level = metered.level > 0 ? Math.min(1, Math.max(0, (20 * Math.log10(metered.level) + 48) / 48)) : 0;
                readings.push({ at: now, level, pulse: metered.pulse });
                // What the page reads now is heard after the output's latency, a quarter of a second over Bluetooth.
                const heard = now - (context.outputLatency || 0);
                while (readings.length > 1 && readings[1].at <= heard) readings.shift();
                return readings[0];
            },
            /** Seconds between the Mac playing a moment and this phone playing it. */
            lag() {
                // The element's clock tells when it fell further behind. A muted element in the iOS simulator never
                // moves it (an unmuted one does), so the delay at the start stands in until the clock moves.
                if (element) return element.currentTime > 0.5 ? Math.max(0, (performance.now() - elementAt) / 1000 - element.currentTime) : elementDelay;
                // The encoder on the Mac holds back about 60 ms of AAC.
                // Headphones over Bluetooth play later still, by what the browser reports for its output.
                return context && playAt ? Math.max(0, playAt - context.currentTime) + (format === "aac" ? 0.11 : 0.05) + (context.outputLatency || 0) : 0;
            },
        };
    })();

    function setOutput(next) {
        if (next === output) return;
        output = next;
        clearFailures();
        if (output === "phone") {
            // Inside the tap: iOS lets Web Audio start only from one.
            player.start().catch((error) => {
                report(`audio refused: ${error.name} ${error.message}`);
                player.stop();
                output = "mac";
                drawOutput();
                failIcon($("output-button"), new Error("This phone refused to play the sound. Tap the output button to try again"));
            });
        } else {
            player.stop();
            // The Mac plays out loud again at once, instead of waiting to see whether the stream comes back.
            api("/api/leave", {}).catch(() => {});
        }
        drawOutput();
        setTimeout(refreshState, 400);
    }

    function drawOutput() {
        $("out-mac").setAttribute("aria-checked", String(output === "mac"));
        $("out-phone").setAttribute("aria-checked", String(output === "phone"));
        $("output-icon").style.setProperty("--symbol", symbol(output === "phone" ? "iphone" : "macbook"));
        $("output-button").classList.toggle("phone", output === "phone");
        $("output-button").setAttribute("aria-label", output === "phone" ? "Output: this phone" : "Output: Mac");
    }

    function showOutputMenu(shown) {
        $("output-menu").hidden = !shown;
        $("output-button").setAttribute("aria-expanded", String(shown));
    }

    // MARK: Save

    /** Save and Transcribe take the loop once it has an end, and the whole song otherwise. */
    /** What a save would write: the key, the tempo, the instruments and the loop. */
    function saveSettings() {
        const loop = currentLoop();
        return JSON.stringify([shift, speed, [...muted].sort(), loop?.end != null ? [loop.start, loop.end] : null]);
    }
    /** The song that the last save wrote, which Share offers until the key, tempo, instruments or loop change. */
    let shared = null;

    /** Share in the top row writes the song as it plays, or its loop, and then shares the file that it wrote. */
    function drawSaveAndNotes() {
        const looped = currentLoop()?.end != null;
        const save = $("save");
        const busy = save.classList.contains("failed") || save.classList.contains("working");
        if (shared && shared.settings !== saveSettings()) shared = null;
        save.hidden = !state?.song;
        save.classList.toggle("ready", Boolean(shared));
        if (!busy) save.setAttribute("aria-label", shared ? "Share" : looped ? "Save loop" : "Save song");
        drawTranscribeLabel();
    }

    /** The song as it plays on the Mac, with its key, tempo and instruments, or only its loop, written on the Mac
     * and then shared from the phone, or downloaded where the browser can't share files. */
    async function save() {
        const button = $("save");
        if (!state?.song || button.classList.contains("working")) return;
        if (shared) return share(shared);
        clearFailures();
        const loop = currentLoop();
        const body = {
            song: state.song,
            format: "m4a",
            key: signed(shift),
            speed,
            stems: shownStems().some((s) => muted.has(s.name)) ? shownStems().map((s) => s.name).filter((n) => !muted.has(n)) : undefined,
            ...(loop?.end != null ? { from: loop.start, to: loop.end } : {}),
        };
        try {
            const settings = saveSettings();
            const job = await follow(await api("/api/write", body), button);
            // The file is fetched now, because sharing it has to happen inside the next tap.
            let file = null;
            try {
                const response = await fetch(job.file);
                const name = /filename\*=UTF-8''([^;]+)/.exec(response.headers.get("Content-Disposition") || "")?.[1];
                const blob = await response.blob();
                file = new File([blob], name ? decodeURIComponent(name) : "Song.m4a", { type: blob.type || "audio/mp4" });
            } catch (error) {
                report(`share: ${error.message}`);
            }
            shared = { settings, url: job.file, file };
            drawSaveAndNotes();
        } catch (error) {
            if (error.message !== "Stopped") fail(button, $("save-error"), error);
        }
    }

    function share({ url, file }) {
        if (file && navigator.canShare?.({ files: [file] })) {
            navigator.share({ files: [file] }).catch((error) => {
                if (error.name !== "AbortError" && error.name !== "NotAllowedError") report(`share: ${error.name} ${error.message}`);
            });
            return;
        }
        const link = document.createElement("a");
        link.href = url;
        link.download = file?.name || "";
        link.click();
    }

    // MARK: Notes

    /** The instrument that Transcribe writes: the only one that plays, since its stem is already separated. While
     * several play, Muskey picks the one with the most notes. Drums have no notes. */
    function notesTarget() {
        const playing = shownStems().filter((s) => !muted.has(s.name));
        return playing.length === 1 && playing[0].name !== "drums" ? playing[0] : null;
    }

    function transcriptionKey(target) {
        if (!state?.song || !target) return null;
        const loop = currentLoop();
        const part = loop?.end != null ? `${Math.round(loop.start * 100)}-${Math.round(loop.end * 100)}` : "song";
        return `${state.song}|${target.name}|${part}`;
    }

    /** Transcribe names the instrument that plays alone, and the loop once it has an end. */
    function drawTranscribeLabel() {
        const button = $("transcribe");
        const target = notesTarget();
        const finished = !button.classList.contains("working") && !button.classList.contains("failed") && transcriptions.has(transcriptionKey(target));
        if (button.classList.contains("done") !== finished) {
            button.classList.toggle("done", finished);
            drawTranscribeArt();
        }
        $("transcribe-done").hidden = !finished;
        const art = target && TAB_STEMS.has(target.name) ? "tab" : "staff";
        if (button.dataset.art !== art) {
            button.dataset.art = art;
            drawTranscribeArt();
        }
        // Transcribe needs one instrument playing alone. While several play, the button waits for a long press on one,
        // since Muskey would otherwise pick the instrument with the most notes by itself.
        const working = button.classList.contains("working");
        button.disabled = !target && !working;
        if (working) {
            // The Mac transcribes, and its name shows with its symbol, the way the iPhone app shows the device.
            const sub = $("transcribe-sub");
            const line = state?.mac ? `${state.mac} · tap to stop` : "tap to stop";
            if (sub.dataset.line !== line) {
                sub.dataset.line = line;
                sub.replaceChildren(...(state?.mac ? [icon("macbook")] : []), line);
            }
            sub.hidden = false;
            return;
        }
        delete $("transcribe-sub").dataset.line;
        // The reason shows in the error line under a failed button, with Retry on it.
        if (button.classList.contains("failed")) {
            $("transcribe-sub").hidden = true;
            return;
        }
        const looped = currentLoop()?.end != null;
        const what = target ? `Transcribe ${target.full.toLowerCase()}` : "Transcribe";
        const label = finished ? `${target.full} notes${looped ? " in loop" : ""}` : looped ? (target ? `${what} in loop` : "Transcribe loop") : what;
        const renamed = $("transcribe-label").textContent !== label || $("transcribe-sub").hidden !== Boolean(target);
        if (renamed) $("transcribe-label").textContent = label;
        $("transcribe-sub").textContent = "long press an instrument to transcribe";
        $("transcribe-sub").hidden = Boolean(target);
        // The notes keep clear of the words.
        if (renamed) drawTranscribeArt();
    }

    // The made-up notes on the button: a staff for most instruments and a tab for guitar and bass. They light up
    // with the notes window's glow as the transcription passes them.
    const ART_NOTES = (() => {
        let seed = 7;
        const next = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
        return Array.from({ length: 30 }, (_, i) => ({ x: (i + 0.5 + (next() - 0.5) * 0.4) / 30, place: Math.floor(next() * 9), string: Math.floor(next() * 6), fret: Math.floor(next() * 13) }));
    })();
    const art = { shown: 0, passed: new Map(), running: false, reported: 0, reportedAt: 0, rate: 0, step: 0, lastFrame: 0, opened: 0, waiting: 0 };

    function resetArt() {
        Object.assign(art, { shown: 0, reported: 0, reportedAt: 0, rate: 0, step: 0, lastFrame: 0, opened: 0, waiting: 0 });
        art.passed.clear();
    }

    /** The front of the light, which glides between the job's progress reports at the pace that they came at, instead of
     * jumping to each one: it runs at most one report ahead, no faster than a few times that pace, and never goes back. */
    function artFront(target, now) {
        if (!(target > 0)) {
            if (art.reportedAt) resetArt();
            if (!art.waiting) art.waiting = now;
            return 0;
        }
        // A lower report is a new transcription.
        if (target < art.reported - 0.02) resetArt();
        if (target > art.reported) {
            if (!art.reportedAt && art.waiting && now - art.waiting > 500) {
                art.rate = target / ((now - art.waiting) / 1000);
                art.step = target;
            } else if (art.reportedAt && art.reported > 0 && now - art.reportedAt > 50) {
                const pace = (target - art.reported) / ((now - art.reportedAt) / 1000);
                art.rate = art.rate ? art.rate * 0.6 + pace * 0.4 : pace;
                art.step = art.step ? art.step * 0.6 + (target - art.reported) * 0.4 : target - art.reported;
            }
            art.reported = target;
            art.reportedAt = now;
        }
        // The button showed with the work under way: start at the report, and the notes behind it don't flash.
        if (!art.lastFrame) {
            art.shown = Math.max(art.shown, target);
            art.opened = now;
        }
        const ahead = art.rate > 0 ? Math.min((art.rate * (now - art.reportedAt)) / 1000, Math.max(art.step, 0.01)) : 0;
        const goal = Math.min(0.995, art.reported + ahead);
        const elapsed = art.lastFrame ? Math.min(0.1, Math.max(0, (now - art.lastFrame) / 1000)) : 0;
        art.lastFrame = now;
        const fastest = Math.max(art.rate * 3, 0.03) * elapsed;
        art.shown = Math.max(art.shown, art.shown + Math.min(fastest, (goal - art.shown) * (1 - Math.exp(-elapsed / 0.35))));
        return art.shown;
    }

    function drawTranscribeArt() {
        const canvas = $("transcribe-art");
        const button = $("transcribe");
        const width = canvas.clientWidth, height = canvas.clientHeight;
        if (!width || !height) return;
        const scale = devicePixelRatio || 1;
        if (canvas.width !== Math.round(width * scale) || canvas.height !== Math.round(height * scale)) {
            canvas.width = Math.round(width * scale);
            canvas.height = Math.round(height * scale);
        }
        const ctx = canvas.getContext("2d");
        ctx.setTransform(scale, 0, 0, scale, 0, 0);
        ctx.clearRect(0, 0, width, height);
        const dark = matchMedia("(prefers-color-scheme: dark)").matches;
        const working = button.classList.contains("working");
        // Every note lit and still, without the progress tint: the notes are transcribed.
        const finished = !working && button.classList.contains("done");
        // Without a share of the work done, a light sweeps across the notes again and again.
        const unknown = working && (button.classList.contains("unknown") || !(parseFloat(button.style.getPropertyValue("--done")) > 0));
        const sweep = (performance.now() % 2600) / 2600;
        const ink = dark ? "255 247 245" : "33 20 26";
        const theme = dark
            ? { accent: [0.76, 0.18, 62], hot: [0.86, 0.18, 76], glow: "oklch(0.78 0.19 60" }
            : { accent: [0.58, 0.24, 16], hot: [0.6, 0.26, 20], glow: "oklch(0.7 0.2 16" };
        const edge = 18;
        const done = working ? edge + art.shown * (width - 2 * edge) : -1;
        const tint = dark ? "oklch(0.66 0.13 74 / 0.2)" : "oklch(0.74 0.13 74 / 0.2)";
        const tab = button.dataset.art === "tab";
        const lines = tab ? 6 : 5;
        const gap = Math.min(tab ? 7 : 8, (height - 14) / (lines - 1));
        const top = (height - gap * (lines - 1)) / 2;
        ctx.strokeStyle = `rgb(${ink} / 0.12)`;
        ctx.lineWidth = 1;
        for (let line = 0; line < lines; line++) {
            ctx.beginPath();
            ctx.moveTo(edge, Math.round(top + line * gap) + 0.5);
            ctx.lineTo(width - edge, Math.round(top + line * gap) + 0.5);
            ctx.stroke();
        }
        ctx.font = `700 ${Math.round(gap * 1.35)}px ui-rounded, system-ui, sans-serif`;
        ctx.textAlign = "center";
        ctx.textBaseline = "middle";
        // The staff fades out under the words and a note there is left out, since a lit note is as dark as the words.
        const words = button.classList.contains("failed") ? 0 : Math.max(0, ...[...$("transcribe-text").children].map((line) => line.offsetWidth));
        const covered = (x) => words > 0 && Math.abs(x - width / 2) < words / 2 + 5 + gap * 0.7;
        if (words) {
            const fade = 14, wide = words + 8 + 2 * fade, left = (width - wide) / 2;
            const clear = ctx.createLinearGradient(left, 0, left + wide, 0);
            clear.addColorStop(0, "transparent");
            clear.addColorStop(fade / wide, "black");
            clear.addColorStop(1 - fade / wide, "black");
            clear.addColorStop(1, "transparent");
            ctx.save();
            ctx.globalCompositeOperation = "destination-out";
            ctx.fillStyle = clear;
            ctx.fillRect(left, 0, wide, height);
            ctx.restore();
        }
        // The numbers open gaps in the staff while it is alone on the canvas, so they never show through a glow.
        if (tab) {
            ctx.save();
            ctx.globalCompositeOperation = "destination-out";
            for (const note of ART_NOTES) {
                const x = edge + 6 + note.x * (width - 2 * edge - 12);
                if (covered(x)) continue;
                const y = top + note.string * gap;
                const half = ctx.measureText(String(note.fret)).width / 2 + 1.5;
                ctx.fillRect(x - half, y - gap * 0.45, half * 2, gap * 0.9);
            }
            ctx.restore();
        }
        // The same moment as the front's, so the notes that it passed on the first frame are known.
        const now = working && art.lastFrame ? art.lastFrame : performance.now();
        let flashing = false;
        /** A glow around a note or number that the transcription passed: strong as it lights, then fading to a faint
         * ember that stays while the button works. */
        const ember = (reached, flash) => {
            if (!reached) return;
            const strength = Math.min(1, (unknown ? 0 : 0.2) + flash * 0.8);
            if (strength < 0.02) return;
            ctx.shadowColor = `${theme.glow} / ${((dark ? 0.75 : 0.55) * strength).toFixed(3)})`;
            ctx.shadowBlur = gap * (0.6 + 1.6 * strength);
        };
        ART_NOTES.forEach((note, index) => {
            const x = edge + 6 + note.x * (width - 2 * edge - 12);
            if (covered(x)) return;
            let color = `rgb(${ink} / 0.2)`;
            let flash = 0;
            const reached = finished || unknown || (working && x <= done);
            if (finished) {
                color = `oklch(${theme.accent.join(" ")})`;
            } else if (reached) {
                if (!art.passed.has(index)) art.passed.set(index, now === art.opened ? -Infinity : now);
                // Like phosphor on the Mac's notes: a flash a little past full brightness when the front touches the
                // note, and an afterglow over about a second. A sweep lights each note when it passes it, and the note
                // fades until the next sweep.
                const age = unknown ? ((sweep - (x - edge) / (width - 2 * edge) + 1) % 1) * 2.6 : (now - art.passed.get(index)) / 1000;
                flash = age < 5 ? Math.min(1.35, Math.exp(-age / 1.1) * (1 + 0.45 * Math.exp(-age / 0.09))) : 0;
                if (flash > 0.02) flashing = true;
                const [l, c, h] = theme.accent.map((value, i) => value + (theme.hot[i] - value) * Math.min(1, flash) * (dark ? 0.75 : 0.5));
                color = `oklch(${l} ${c} ${h} / ${unknown ? Math.min(1, 0.2 + flash) : 1})`;
            }
            const y = tab ? top + note.string * gap : top + gap * 4 - note.place * (gap / 2);
            if (flash > 0.02) {
                const radius = gap * 2.4;
                const gradient = ctx.createRadialGradient(x, y, 0, x, y, radius);
                const alpha = (dark ? 0.34 : 0.3) * flash;
                gradient.addColorStop(0, `${theme.glow} / ${Math.min(1, alpha * 1.8)})`);
                gradient.addColorStop(0.3, `${theme.glow} / ${alpha * 0.7})`);
                gradient.addColorStop(1, `${theme.glow} / 0)`);
                ctx.save();
                if (dark) ctx.globalCompositeOperation = "lighter";
                ctx.fillStyle = gradient;
                ctx.fillRect(x - radius, y - radius, radius * 2, radius * 2);
                ctx.restore();
            }
            if (tab) {
                const text = String(note.fret);
                ctx.save();
                ember(reached, flash);
                ctx.fillStyle = color;
                ctx.fillText(text, x, y + 0.5);
                ctx.restore();
            } else {
                ctx.save();
                ember(reached, flash);
                ctx.fillStyle = color;
                ctx.strokeStyle = color;
                ctx.beginPath();
                ctx.ellipse(x, y, gap * 0.62, gap * 0.44, -0.35, 0, Math.PI * 2);
                ctx.fill();
                ctx.lineWidth = 1.2;
                ctx.beginPath();
                ctx.moveTo(x + gap * 0.56, y - 0.5);
                ctx.lineTo(x + gap * 0.56, y - gap * 2.6);
                ctx.stroke();
                ctx.restore();
            }
        });
        // The progress tint goes in under everything, so it stays whole behind the words.
        ctx.save();
        ctx.globalCompositeOperation = "destination-over";
        if (unknown) {
            const x = edge + sweep * (width - 2 * edge);
            const band = ctx.createLinearGradient(x - 90, 0, x, 0);
            band.addColorStop(0, "transparent");
            band.addColorStop(1, tint);
            ctx.fillStyle = band;
            ctx.fillRect(x - 90, 0, 90, height);
        } else if (working) {
            // The fill brightens towards a soft front, like the light of the line on the Mac's notes.
            const soft = 26;
            const fill = ctx.createLinearGradient(0, 0, done + soft, 0);
            const [l, c, h] = dark ? [0.66, 0.13, 74] : [0.74, 0.13, 74];
            fill.addColorStop(0, `oklch(${l} ${c} ${h} / 0.18)`);
            fill.addColorStop(Math.max(0, (done - soft * 2) / (done + soft)), `oklch(${l} ${c} ${h} / 0.2)`);
            fill.addColorStop(Math.max(0.001, done / (done + soft)), `oklch(${l} ${c} ${h} / 0.3)`);
            fill.addColorStop(1, `oklch(${l} ${c} ${h} / 0)`);
            ctx.fillStyle = fill;
            ctx.fillRect(0, 0, done + soft, height);
        }
        ctx.restore();
        return working || flashing;
    }

    /** Moves the light across the button towards the job's progress, and lets the last notes fade after it ends. */
    function animateArt() {
        if (art.running) return;
        art.running = true;
        const step = () => {
            const button = $("transcribe");
            const target = parseFloat(button.style.getPropertyValue("--done")) / 100 || 0;
            if (button.classList.contains("working")) artFront(target, performance.now());
            if (button.classList.contains("working")) {
                $("transcribe-label").textContent = target > 0 ? `${Math.round(art.shown * 100)}%` : button.dataset.transcribing;
            }
            if (drawTranscribeArt()) return requestAnimationFrame(step);
            art.running = false;
        };
        requestAnimationFrame(step);
    }

    /** The transcription that runs on the Mac, which a tap on the working button stops. */
    let notesJob = null;
    /** Counts the transcriptions started and stopped, so a run that was stopped leaves the button to the next one. */
    let notesRun = 0;

    function stopTranscribing() {
        const button = $("transcribe");
        notesRun++;
        if (notesJob) api(`/api/cancel/${notesJob}`, {}).catch(() => {});
        notesJob = null;
        // The job's follower stops at its next check, and the button is back at once.
        button.token = null;
        progress(button, null);
        if (button.dataset.label) $("transcribe-label").textContent = button.dataset.label;
        delete button.dataset.label;
        drawTranscribeLabel();
        drawTranscribeArt();
    }

    async function transcribe() {
        const button = $("transcribe");
        if (button.classList.contains("working")) return stopTranscribing();
        if (button.classList.contains("failed")) clearFailures();
        const target = notesTarget();
        if (!state?.song || !target) return;
        const key = transcriptionKey(target);
        if (transcriptions.has(key)) return openNotes(transcriptions.get(key));
        button.dataset.label = $("transcribe-label").textContent;
        button.dataset.transcribing = `Transcribing ${target.full.toLowerCase()}`;
        resetArt();
        const run = ++notesRun;
        button.classList.add("working");
        drawTranscribeLabel();
        animateArt();
        try {
            const loop = currentLoop();
            const part = loop?.end != null ? { from: loop.start, to: loop.end } : {};
            const started = await api("/api/write", { song: state.song, notes: target.name, format: "json", ...part });
            // Stopped before the Mac answered: the job that it started is stopped too.
            if (run !== notesRun) {
                api(`/api/cancel/${started.job}`, {}).catch(() => {});
                throw new Error("Stopped");
            }
            notesJob = started.job;
            const job = await follow(started, button);
            const data = await fetch(job.file).then((response) => response.json()).catch(() => {
                throw new Error(UNREACHABLE);
            });
            if (run !== notesRun) return;
            // Only the song that plays keeps its notes.
            for (const kept of transcriptions.keys()) if (!kept.startsWith(`${state?.song}|`)) transcriptions.delete(kept);
            transcriptions.set(key, data);
            openNotes(data);
        } catch (error) {
            if (error.message !== "Stopped") fail(button, $("notes-error"), new Error(notesFailure(error)));
        } finally {
            // A stop already put the button back, and a transcription started after it keeps the button.
            if (run === notesRun) {
                notesJob = null;
                if (!button.classList.contains("failed")) delete button.dataset.label;
                drawTranscribeLabel();
                drawTranscribeArt();
            }
        }
    }

    /** The notes take the record's place, as when a transcription ends. */
    function openNotes(data) {
        closeSheet();
        $("sheet").hidden = false;
        showSheet(true);
        setDock(0);
        sheet = MuskeySheet.mount($("sheet"), data, {
            shift,
            relative,
            onSeek: (time) => {
                if (state?.seekable) transport({ action: "seek", seconds: Math.max(0, time) });
            },
            onChange: (next) => {
                if (next.shift !== shift || next.relative !== relative) setKey(next.shift, next.relative);
            },
        });
        drawTransport();
    }

    /** The short reason under a failed Transcribe, the same as the iPhone app's pills. The Mac's own error, which can
     * be a framework's sentence, only goes to the log (`report` in `follow`). */
    function notesFailure(error) {
        const message = error?.message ?? "";
        if (message === UNREACHABLE) return "Mac not reachable";
        if (/model/i.test(message) && /(missing|download|install)/i.test(message)) return "Notes model missing";
        if (/memory/i.test(message)) return "Not enough memory";
        return "Transcribe failed";
    }

    /** The notes take the record's place, and Back closes them. */
    function showSheet(on) {
        $("stage").classList.toggle("notes", on);
        $("close").setAttribute("aria-label", on ? "Close notes" : "Close song");
    }

    function closeSheet() {
        sheet?.destroy();
        sheet = null;
        $("sheet").replaceChildren();
        $("sheet").hidden = true;
        showSheet(false);
    }

    // MARK: Dock

    /** How far the dock is open, from 0 for the floating transport to 1 for the sheet of tempo, instruments and notes. */
    let dockOpen = 0;
    /** The dock's state when it last came to rest, so a drag that crosses the middle doesn't count as an opening. */
    let dockSettledOpen = false;

    /** The wide Transcribe button shows the first three times the dock opens on this phone, and a pill beside
     * Instruments does after that, as on the iPhone. The pill opens the wide button until the dock opens again. */
    const TRANSCRIBE_SEEN_KEY = "muskey:transcribe-seen";
    let transcribePill = false;
    function dockOpened() {
        let seen = 0;
        try {
            seen = Number(localStorage.getItem(TRANSCRIBE_SEEN_KEY)) || 0;
            if (seen < 3) localStorage.setItem(TRANSCRIBE_SEEN_KEY, String(seen + 1));
        } catch {}
        transcribePill = seen >= 3;
        drawTranscribePill();
        // The menu on the Instruments name needs a fresh answer about the Mac's accurate separation.
        if (state?.song && Date.now() - accurate.askedAt > 5000) refreshAccurate();
    }
    /** The notes need the song's file, which links and files have, and other players' songs don't. Without one,
     * neither the wide button nor the pill shows. */
    function drawTranscribePill() {
        const button = $("transcribe");
        const notes = Boolean(state?.song);
        // Notes transcribed for the song keep the wide button, which opens them.
        const kept = [...transcriptions.keys()].some((key) => key.startsWith(`${state?.song}|`));
        const wide = !transcribePill || kept || button.classList.contains("working") || button.classList.contains("failed");
        // The separation's progress needs the header's room while it runs, and Transcribe waits for it anyway. So does
        // the accurate separation's.
        const separating = !$("separating").hidden || !$("accurate").hidden;
        const parts = [button, $("notes-section"), $("transcribe-pill")];
        const hidden = [!wide, !notes || (!wide && $("notes-error").hidden), !notes || wide || separating];
        if (parts.every((part, index) => part.hidden === hidden[index])) return;
        if (notes && wide && button.hidden) requestAnimationFrame(drawTranscribeArt);
        parts.forEach((part, index) => { part.hidden = hidden[index]; });
        // The open dock is as tall as what it holds, and the wide button changes that.
        if (dockOpen > 0) $("song").style.setProperty("--more-h", `${moreRoom()}px`);
    }

    function setDock(value, animate = true) {
        dockOpen = Math.max(0, Math.min(1, value));
        // A drag moves the dock without animation and settles with it. A song that opens closes the dock at once.
        if (animate || dockOpen === 0) {
            const open = dockOpen > 0.5;
            if (open && !dockSettledOpen) dockOpened();
            dockSettledOpen = open;
        }
        const song = $("song");
        song.classList.toggle("dragging", !animate);
        song.style.setProperty("--more-h", `${moreRoom()}px`);
        song.style.setProperty("--open", dockOpen.toFixed(3));
        song.classList.toggle("dock-open", dockOpen > 0.5);
        $("handle").setAttribute("aria-expanded", String(dockOpen > 0.5));
        $("more").inert = dockOpen < 0.5;
        if (dockOpen > 0) requestAnimationFrame(drawTranscribeArt);
    }

    /** The sheet's height: all of it, or the room between the top row and the transport, where it then scrolls. */
    function moreRoom() {
        const natural = $("more-in").scrollHeight;
        const top = $("top").getBoundingClientRect().bottom;
        const wave = $("wave");
        const shown = Boolean(wave.offsetParent);
        // The dock without its sheet and its waveform. The waveform grows to the height of three lanes as the dock
        // opens.
        const rest = $("dock").offsetHeight - $("more").offsetHeight - (shown ? wave.offsetHeight : 0);
        const room = (waveHeight) => innerHeight - top - rest - waveHeight - 12;
        // On a short screen, like an iPhone SE in a Safari tab, the grown waveform left the sheet so little room that
        // its edge cut the instrument names in half. There the waveform keeps the height of its rows.
        const short = shown && natural > room(124);
        $("song").classList.toggle("short-dock", short);
        return Math.max(160, Math.min(natural, room(short ? rowsHeight(wave) : shown ? 124 : 0)));
    }

    /** The height of the waveform's rows, as `.wave`, `.lanes-2` and `.lanes-3` set it in remote.css. */
    function rowsHeight(wave) {
        return wave.classList.contains("lanes-3") ? 124 : wave.classList.contains("lanes-2") ? 96 : 64;
    }

    /** The room that the closed dock takes at the bottom of the screen, which the record stays above. */
    function measureDock() {
        if (!open || dockOpen > 0) return;
        const song = $("song");
        // While the dock slides closed, it is still taller than when closed. Measured then, it padded the record by the
        // height of the half closed dock, and the record shrank and grew back as the dock closed. The end of the slide
        // measures it again.
        if (parseFloat(getComputedStyle(song).getPropertyValue("--open")) > 0.001) return;
        // The dock floats above the bottom edge, so the room it takes runs from its top to the bottom of the view.
        const room = song.getBoundingClientRect().bottom - $("dock").getBoundingClientRect().top;
        song.style.setProperty("--dock-room", `${Math.ceil(room)}px`);
    }

    /** The handle opens the dock with a tap, or follows a finger and settles open or closed. The handle spans the top of
     * the dock, and the room around the clocks and the buttons drags the dock too, as on the iPhone, where a tap does
     * nothing. */
    function dockHandle() {
        const handle = $("handle");
        let drag = null;
        const begin = (element, event, taps) => {
            element.setPointerCapture(event.pointerId);
            drag = { id: event.pointerId, taps, y: event.clientY, open: dockOpen, moved: false, height: moreRoom(), last: event.clientY, at: event.timeStamp, velocity: 0 };
        };
        const move = (event) => {
            if (!drag || event.pointerId !== drag.id) return;
            const travel = drag.y - event.clientY;
            if (!drag.moved && Math.abs(travel) < (drag.taps ? 4 : 8)) return;
            drag.moved = true;
            const elapsed = event.timeStamp - drag.at;
            if (elapsed > 0) drag.velocity = (drag.last - event.clientY) / elapsed;
            drag.last = event.clientY;
            drag.at = event.timeStamp;
            setDock(drag.open + travel / drag.height, false);
        };
        const end = (event) => {
            if (!drag || event.pointerId !== drag.id) return;
            const { moved, velocity, taps } = drag;
            drag = null;
            if (!moved) return taps && setDock(dockOpen > 0.5 ? 0 : 1);
            const target = Math.abs(velocity) > 0.4 ? (velocity > 0 ? 1 : 0) : dockOpen > 0.5 ? 1 : 0;
            requestAnimationFrame(() => setDock(target));
        };
        handle.addEventListener("pointerdown", (event) => {
            if (event.button > 0) return;
            begin(handle, event, true);
        });
        for (const zone of [$("transport").querySelector(".clocks"), $("transport").querySelector(".transport-buttons")]) {
            zone.addEventListener("pointerdown", (event) => {
                if (event.button > 0 || event.target.closest("button")) return;
                begin(zone, event, false);
            });
            zone.addEventListener("pointermove", move);
            zone.addEventListener("pointerup", end);
            zone.addEventListener("pointercancel", end);
        }
        handle.addEventListener("pointermove", move);
        handle.addEventListener("pointerup", end);
        handle.addEventListener("pointercancel", end);
        // A click from the keyboard has no pointer before it.
        handle.addEventListener("click", (event) => {
            if (event.detail === 0) setDock(dockOpen > 0.5 ? 0 : 1);
        });
        $("scrim").addEventListener("click", () => setDock(0));
    }

    // MARK: Open

    /** A link of Spotify or of any site that yt-dlp reads plays on the Mac. A playlist or an album plays all its songs. */
    async function playLink(event) {
        event.preventDefault();
        const button = $("link-play");
        const text = $("link").value.trim();
        if (!text) return $("link").focus();
        const found = findLink(text);
        const details = found && linkRead?.link === found ? linkRead.details : null;
        if (details?.kind === "list") return playAll(details, button);
        let link = found || text;
        // A link copied without its scheme, like youtube.com/watch?v=…, is a web link.
        if (!/^[a-z][a-z0-9+.-]*:/i.test(link) && /^[\w-]+(\.[\w-]+)+(\/|$)/.test(link)) link = `https://${link}`;
        await openOnMac({ link }, button, $("open-error"));
    }

    /** Plays a link or the links of a list on the Mac, with the job's progress in `control`, and opens the song once it
     * plays. A failure turns `control` red with Retry, and the error shows in `line`. */
    async function openOnMac(body, control, line) {
        preferPhone();
        clearFailures();
        const button = $("link-play");
        button.disabled = true;
        const asked = ++songAsked;
        let stop = null;
        try {
            const job = await api("/api/open", body);
            stop = stopJob(control, job);
            await follow(job, control);
            $("link").value = "";
            showLink(null);
            await refreshState();
            if (asked === songAsked) openSong();
        } catch (error) {
            if (error.message !== "Stopped") fail(control, line, error);
        } finally {
            stop?.remove();
            button.disabled = !$("link").value.trim();
        }
    }

    // MARK: Link details

    /** The link in the field, also with words or spaces around it, as a link shared from another app often comes with
     * its title. A Spotify URI becomes its link. Without its scheme, a link counts only with a path, like `youtu.be/…`,
     * since a title with a dot in it would read as a link too. */
    function findLink(text) {
        text = text.trim();
        const uri = text.match(/spotify:(track|album|playlist|artist):([A-Za-z0-9]+)/);
        if (uri) return `https://open.spotify.com/${uri[1]}/${uri[2]}`;
        const strip = (link) => link.replace(/[.,;:!?)\]'"]+$/, "");
        const full = text.match(/https?:\/\/[^\s<>"]+/i);
        if (full) return strip(full[0]);
        const bare = text.match(/(?:^|\s)((?:[\w-]+\.)+[a-z]{2,}\/[^\s<>"]*)/i);
        return bare ? `https://${strip(bare[1])}` : null;
    }

    /** What the Mac read from the link in the field: `{ link, details }`, `{ link, reading }` or `{ link, error }`. */
    let linkRead = null;
    let linkTimer = 0;

    /** Reads the link in the field on the Mac, a moment after the text stops changing. */
    function readLinkSoon() {
        clearTimeout(linkTimer);
        const link = findLink($("link").value);
        if (!link) return showLink(null);
        if (linkRead?.link === link) return;
        linkTimer = setTimeout(() => readLink(link), 300);
    }

    async function readLink(link) {
        linkRead = { link, reading: true };
        renderLink();
        let answer;
        try {
            // yt-dlp reads a long playlist page by page, which the Mac allows 40 seconds for.
            answer = await api("/api/link", { link }, 50000);
        } catch (error) {
            answer = { error: error.message };
        }
        if (linkRead?.link !== link) return;
        linkRead = answer.details ? { link, details: answer.details } : { link, error: answer.error || "The Mac couldn't read the link" };
        if (answer.error) report(`reading a link failed: ${answer.error}`, "info");
        renderLink();
    }

    function showLink(read) {
        linkRead = read;
        renderLink();
    }

    /** A cover that the Mac named for the link, loaded through the Mac, since the page loads pictures only from it. */
    const linkCover = (address, large = false) => cover(address ? `/api/linkcover?url=${encodeURIComponent(address)}` : null, large);

    function songTexts(title, artist) {
        const box = document.createElement("div");
        box.className = "grow";
        const name = document.createElement("div");
        name.className = "song-title";
        name.textContent = title;
        const by = document.createElement("div");
        by.className = "song-artist";
        by.textContent = artist || "";
        box.append(name, by);
        return box;
    }

    /** A song's length on the right of the line under its title, in a column as wide as the list's longest length. */
    function lengthColumn(length, widest) {
        const column = document.createElement("span");
        column.className = "length";
        const template = document.createElement("span");
        template.className = "tpl";
        template.setAttribute("aria-hidden", "true");
        template.textContent = widest;
        const text = document.createElement("span");
        text.textContent = length;
        column.append(template, text);
        return column;
    }

    /** The tints of the covers of pasted lists, by the cover's address, or null for a grey cover. */
    const listTints = new Map();

    /** The songs of a pasted list sit in a well tinted with the cover's colour, and their numbers take the same tint.
     * A list without a cover, or with a grey one, keeps the neutral fill. */
    function tintList(list, address) {
        const apply = (tint) => {
            list.classList.toggle("tinted", !!tint);
            if (!tint) return;
            list.style.setProperty("--tint-c", tint.chroma.toFixed(4));
            list.style.setProperty("--tint-h", tint.hue.toFixed(1));
        };
        list.dataset.cover = address || "";
        if (!address) return apply(null);
        if (listTints.has(address)) return apply(listTints.get(address));
        apply(null);
        const image = new Image();
        image.onload = () => {
            const tones = coverTones(image);
            const tint = tones ? listTint(tones.vivid) : null;
            listTints.set(address, tint);
            if (list.dataset.cover === address) apply(tint);
        };
        image.src = `/api/linkcover?url=${encodeURIComponent(address)}`;
    }

    /** The tint of a list: the hue of the cover's most colourful tone at a low OKLCH chroma, which the page draws
     * light enough for the numbers in the dark and dark enough in the light. Null for a grey cover. Same as the iPhone's
     * track lists. */
    function listTint([red, green, blue]) {
        const linear = (c) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
        const r = linear(red / 255), g = linear(green / 255), b = linear(blue / 255);
        const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
        const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
        const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
        const A = 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s;
        const B = 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s;
        const chroma = Math.hypot(A, B);
        if (chroma <= 0.02) return null;
        const hue = (Math.atan2(B, A) * 180) / Math.PI;
        return { chroma: Math.min(0.06, Math.max(0.035, chroma * 0.5)), hue: hue < 0 ? hue + 360 : hue };
    }

    function lengthPills(seconds) {
        const pills = document.createElement("div");
        pills.className = "pills";
        if (seconds > 0) pills.append(pill(clock(seconds)));
        return pills;
    }

    function renderLink() {
        const box = $("link-details");
        const read = linkRead;
        // The songs of a list go in a card of their own under its head, which splits the Open card in two.
        const list = $("link-rows");
        if (!read?.details?.entries || read.details.kind === "song") {
            list.hidden = true;
            list.replaceChildren();
            tintList(list, null);
        }
        if (!read || read.error) {
            box.hidden = true;
            box.replaceChildren();
            if (read?.error) {
                $("open-error").textContent = capitalized(read.error);
                $("open-error").hidden = false;
            }
            return;
        }
        box.hidden = false;
        if (read.reading) {
            const row = document.createElement("div");
            row.className = "row song-row link-reading working unknown";
            row.id = "link-reading";
            let host = read.link;
            try {
                host = new URL(read.link).host.replace(/^www\./, "");
            } catch {}
            row.append(linkCover(null), songTexts(host, ""));
            return box.replaceChildren(row);
        }
        const details = read.details;
        if (details.kind === "song") {
            const row = document.createElement("button");
            row.className = "row song-row";
            row.id = "link-song";
            row.append(linkCover(details.cover), songTexts(details.title, details.artist), lengthPills(details.duration));
            row.onclick = () => playEntry({ link: details.link, uri: details.uri }, row, details);
            return box.replaceChildren(row);
        }
        const head = document.createElement("div");
        head.className = "row song-row link-head";
        head.id = "link-head";
        const names = songTexts(details.title, details.artist);
        const listed = details.entries.length;
        // The songs that the site lists and that can't be played, like the videos of a YouTube playlist that were taken
        // down, are left out of the count and named after it.
        const unavailableCount = Math.max(0, details.unavailable || 0);
        const playable = Math.max((details.count || listed) - unavailableCount, listed);
        const count = playable > listed ? `${spaced(listed)} of ${spaced(playable)} songs` : listed === 1 ? "1 song" : `${spaced(listed)} songs`;
        const unavailable = unavailableCount > 0 && `${spaced(unavailableCount)} unavailable`;
        // The count of songs and the length go on the artist's line, on its right, in the longest form that leaves the
        // whole artist showing.
        const minutes = listMinutes(details.entries, playable);
        const info = document.createElement("span");
        info.className = "link-info";
        info.id = "link-count";
        info.setAttribute("aria-label", [count, unavailable, minutes != null && lengthText(minutes)].filter(Boolean).join(", "));
        const number = playable > listed ? `${spaced(listed)} of ${spaced(playable)}` : spaced(listed);
        const joined = (...parts) => parts.filter(Boolean).join(" · ");
        // The unavailable songs are a button of their own in the count, which opens the reasons that the site gives for
        // them. The line is one span, so the spaces around its dots stay in the flex box.
        const withUnavailable = (trail) => () => {
            const line = document.createElement("span");
            line.append(`${count} · `, unavailableButton(unavailable, details));
            if (trail) line.append(` · ${trail}`);
            return [line];
        };
        const form = (trail) => (unavailable ? withUnavailable(trail) : joined(count, trail));
        info.forms = [
            minutes != null && form(lengthText(minutes)),
            minutes != null && form(shortLength(minutes)),
            unavailable && withUnavailable(null),
            count,
            () => [icon("music.note"), number],
        ].filter(Boolean);
        const artistLine = names.querySelector(".song-artist");
        const sub = document.createElement("div");
        sub.className = "link-sub";
        artistLine.replaceWith(sub);
        sub.append(artistLine, info);
        const all = document.createElement("button");
        all.className = "button compact primary";
        all.id = "link-play-all";
        const label = document.createElement("span");
        label.className = "label-text";
        label.textContent = "Play all";
        all.append(icon("play.fill"), label);
        all.onclick = () => playAll(details, all);
        const actions = document.createElement("div");
        actions.className = "link-actions";
        actions.append(all);
        // Every row has a second line: the song's artist in a list of several artists, with the length in a column on
        // the right, and the length in a list of one artist, whose name the head shows.
        const owner = (details.artist || "").toLowerCase();
        const artists = details.entries.some((entry) => entry.artist && entry.artist.toLowerCase() !== owner);
        const digits = Math.max(2, String(details.entries.length).length);
        const widest = artists ? details.entries.map((entry) => (entry.duration > 0 ? clock(entry.duration) : "")).reduce((a, b) => (b.length > a.length ? b : a), "") : "";
        const rows = details.entries.map((entry, index) => {
            const row = document.createElement("button");
            row.className = "row song-row link-entry";
            row.dataset.link = entry.link;
            row.dataset.title = entry.title;
            const number = document.createElement("span");
            number.className = "number";
            // Padded with zeros to the list's largest number, two digits at least: 01, 02, 117.
            number.textContent = String(index + 1).padStart(digits, "0");
            const length = entry.duration > 0 ? clock(entry.duration) : "";
            row.append(number, songTexts(entry.title, artists ? entry.artist : length));
            if (artists) row.append(lengthColumn(length, widest));
            const pills = document.createElement("div");
            pills.className = "pills";
            row.append(pills);
            row.onclick = () => playEntry(entry, row, details);
            return row;
        });
        const well = document.createElement("div");
        well.className = "link-well";
        well.append(...rows);
        const place = document.createElement("div");
        place.className = "link-place";
        place.id = "link-album-place";
        place.hidden = true;
        if (details.album) actions.append(albumButton(read.link, rows, place));
        head.append(linkCover(details.cover, true), names, actions, place);
        const sync = details.playlist ? playlistSync(read.link, details.title, place) : [];
        box.replaceChildren(head, ...sync);
        list.replaceChildren(...(rows.length ? [well] : []));
        list.hidden = rows.length === 0;
        tintList(list, details.cover);
        const title = names.querySelector(".song-title");
        fitTitle(title);
        titleFit.observe(title);
        fitCount(sub);
        titleFit.observe(sub);
    }

    /** `8 unavailable ⓘ` in the count beside a list's artist, which opens the reasons that the site gives for them. Its
     * target is taller than the line, which keeps its height. */
    function unavailableButton(text, details) {
        const button = document.createElement("button");
        button.className = "link-unavailable";
        button.id = "link-unavailable";
        button.append(text, icon("info.circle"));
        button.onclick = () => showUnavailable(details);
        return button;
    }

    let unavailableAsked = 0;

    /** The unavailable songs of a pasted list: a section for each reason that the site gives, headed by how many songs
     * have it, as the iPhone app shows them. The Mac reads each song alone, a few at once, so a spinner shows first. */
    async function showUnavailable(details) {
        const asked = ++unavailableAsked;
        const total = Math.max(0, details.unavailable || 0);
        const links = details.unavailableLinks || [];
        const spinner = document.createElement("div");
        spinner.className = "card unavailable-loading";
        const ring = document.createElement("span");
        ring.className = "key-reading";
        ring.setAttribute("role", "progressbar");
        ring.setAttribute("aria-label", "Loading");
        spinner.append(ring);
        $("unavailable-list").replaceChildren(spinner);
        $("unavailable").hidden = false;
        $("unavailable").querySelector(".settings-sheet").scrollTop = 0;
        let groups = [];
        if (links.length) {
            try {
                // The Mac reads up to 50 songs, 8 at once, for at most 20 seconds each.
                groups = (await api("/api/linkreasons", { links }, 150000)).groups || [];
            } catch {}
        }
        if (asked !== unavailableAsked) return;
        // Every unavailable song is in a group: the ones that couldn't be asked about join the songs without a reason.
        const missing = total - groups.reduce((sum, group) => sum + group.count, 0);
        if (missing > 0) {
            const none = groups.find((group) => !group.reason);
            if (none) none.count += missing;
            else groups.push({ count: missing });
        }
        $("unavailable-list").replaceChildren(...groups.map((group) => {
            const section = document.createElement("div");
            const label = document.createElement("div");
            label.className = "settings-label";
            label.textContent = group.count === 1 ? "1 song" : `${spaced(group.count)} songs`;
            const card = document.createElement("div");
            card.className = "card";
            const row = document.createElement("div");
            row.className = "row unavailable-reason";
            row.classList.toggle("none", !group.reason);
            row.textContent = group.reason || "No reason given";
            card.append(row);
            section.append(label, card);
            return section;
        }));
    }

    function closeUnavailable() {
        unavailableAsked++;
        $("unavailable").hidden = true;
    }

    $("unavailable-close").onclick = closeUnavailable;
    $("unavailable").addEventListener("click", (event) => {
        if (event.target === $("unavailable")) closeUnavailable();
    });

    /** The count beside the artist in its longest form that leaves the artist whole: `6 songs · 2 unavailable ·
     * 24 minutes`, then `6 songs · 2 unavailable · 24m`, `6 songs · 2 unavailable`, `6 songs`, and a note with `6`,
     * beside which the artist is cut. */
    function fitCount(sub) {
        const artist = sub.querySelector(".song-artist");
        const info = sub.querySelector(".link-info");
        for (const [index, form] of info.forms.entries()) {
            if (typeof form === "function") info.replaceChildren(...form());
            else info.textContent = form;
            if (index === info.forms.length - 1 || !artist.textContent || artist.scrollWidth <= artist.clientWidth) return;
        }
    }

    /** A pasted list's title on one line at 21 points, smaller down to 16 to stay on one line, and on two lines at 16
     * when even that is too wide. */
    function fitTitle(title) {
        title.classList.remove("wraps");
        for (let size = 21; size >= 16; size--) {
            title.style.fontSize = `${size}px`;
            if (title.scrollWidth <= title.clientWidth) return;
        }
        title.style.fontSize = "";
        title.classList.add("wraps");
    }

    /** A subtitle on two lines: its text gets smaller, down to 9 px, rather than taking a third line. */
    function fitTwoLines(element) {
        for (let size = 13; size >= 9; size -= 0.5) {
            element.style.fontSize = `${size}px`;
            if (element.scrollHeight <= Math.ceil(size * 1.3 * 2) + 1) return;
        }
    }

    /** Fits a subtitle on two lines again when its width changes, as when it shows or the phone turns. */
    const twoLines = new ResizeObserver((entries) =>
        entries.forEach((entry) => {
            if (entry.target.fittedWidth === entry.contentRect.width) return;
            entry.target.fittedWidth = entry.contentRect.width;
            fitTwoLines(entry.target);
        })
    );

    /** Fits the title and the count again when their width changes, as when the phone turns. */
    const titleFit = new ResizeObserver((entries) =>
        entries.forEach((entry) => {
            if (entry.target.fittedWidth === entry.contentRect.width) return;
            entry.target.fittedWidth = entry.contentRect.width;
            if (entry.target.classList.contains("link-sub")) fitCount(entry.target);
            else fitTitle(entry.target);
        })
    );

    /** What a pasted list is, named as on the iPhone: Album, Playlist or Artist. */
    function listKind(link) {
        if (/^spotify:/i.test(link)) return /^spotify:album:/i.test(link) ? "Album" : /^spotify:artist:/i.test(link) ? "Artist" : "Playlist";
        let url;
        try {
            url = new URL(link);
        } catch {
            return "Playlist";
        }
        const host = url.host.toLowerCase().replace(/^www\./, "");
        const path = url.pathname.toLowerCase();
        if (host.endsWith("spotify.com")) return path.includes("/album/") ? "Album" : path.includes("/artist/") ? "Artist" : "Playlist";
        if (host.endsWith("soundcloud.com")) {
            const parts = path.split("/").filter(Boolean);
            return !parts.includes("sets") && parts.length === 1 && host !== "on.soundcloud.com" ? "Artist" : "Playlist";
        }
        if (host.endsWith("bandcamp.com")) return path.startsWith("/album/") || path.startsWith("/track/") ? "Album" : "Artist";
        if (host.endsWith("youtube.com") || host === "youtu.be") {
            if (/^\/(@|channel\/|c\/|user\/)/.test(path)) return "Artist";
            if (url.searchParams.get("list")?.startsWith("OLAK5uy_") || path.startsWith("/browse/mpreb")) return "Album";
        }
        return "Playlist";
    }

    /** The length of the whole list in minutes, when every song has a length and the site listed them all. */
    function listMinutes(entries, total) {
        if (!entries.length || total > entries.length || entries.some((entry) => entry.duration == null)) return null;
        return Math.round(entries.reduce((sum, entry) => sum + entry.duration, 0) / 60);
    }

    /** Days, hours and minutes of a length in minutes. From a day up, the minutes are rounded into the hours, as
     * ListLength does on the Mac and the iPhone. */
    function lengthParts(all) {
        if (all < 24 * 60) return { days: 0, hours: Math.floor(all / 60), minutes: all % 60 };
        const hours = Math.round(all / 60);
        return { days: Math.floor(hours / 24), hours: hours % 24, minutes: 0 };
    }

    /** `47 minutes`, `1 hour 5 minutes` or `2 days 3 hours`. */
    function lengthText(all) {
        const { days, hours, minutes } = lengthParts(all);
        const count = (n, unit) => (n === 1 ? `1 ${unit}` : `${n} ${unit}s`);
        if (days) return hours ? `${count(days, "day")} ${count(hours, "hour")}` : count(days, "day");
        if (!hours) return count(minutes, "minute");
        return minutes ? `${count(hours, "hour")} ${count(minutes, "minute")}` : count(hours, "hour");
    }

    /** `47m`, `1h 5m` or `2d 3h`. */
    function shortLength(all) {
        const { days, hours, minutes } = lengthParts(all);
        if (days) return hours ? `${days}d ${hours}h` : `${days}d`;
        if (!hours) return `${minutes}m`;
        return minutes ? `${hours}h ${minutes}m` : `${hours}h`;
    }

    // MARK: Playlist sync

    /** The albums that the Mac keeps in sync with their playlist, by link, as `/api/playlists` lists them. */
    const playlistSyncs = new Map();
    /** Playlists whose switch was turned on before their album was added: sync turns on once the add finishes. */
    const syncWanted = new Set();
    /** Redraws the playlist's switch and Sync button after the list changes. */
    let drawSync = null;

    function takeSyncs(answer) {
        playlistSyncs.clear();
        for (const playlist of answer?.playlists || []) playlistSyncs.set(playlist.link, playlist);
        drawSync?.();
    }

    async function readSyncs() {
        try {
            takeSyncs(await api("/api/playlists"));
        } catch {}
    }

    /** An add that finished: the playlist whose switch was turned on meanwhile starts to sync. */
    async function syncAdded(link) {
        if (!syncWanted.has(link)) return;
        try {
            takeSyncs(await api("/api/playlists", { link, on: true }));
            syncWanted.delete(link);
        } catch {}
        drawSync?.();
    }

    /** Sync from YouTube Playlist under a playlist's head, with a Sync button before its switch while it is on. The
     * songs added to the playlist later download into the album that Add Album made. */
    function playlistSync(link, title, place) {
        const row = document.createElement("div");
        row.className = "row switch-row link-sync";
        row.id = "link-sync";
        const text = document.createElement("span");
        text.className = "grow";
        const label = document.createElement("span");
        label.className = "row-label";
        label.id = "link-sync-label";
        label.textContent = "Sync from YouTube Playlist";
        const sub = document.createElement("span");
        sub.className = "row-sub";
        sub.id = "link-sync-sub";
        sub.textContent = "Periodically check and download new songs added to this playlist on YouTube";
        text.append(label, sub);
        twoLines.observe(sub);
        const toggle = document.createElement("button");
        toggle.className = "switch";
        toggle.id = "link-sync-switch";
        toggle.setAttribute("role", "switch");
        toggle.setAttribute("aria-labelledby", label.id);
        toggle.setAttribute("aria-describedby", sub.id);
        row.append(text, toggle);
        const error = document.createElement("div");
        error.className = "error-line";
        error.hidden = true;
        const now = document.createElement("button");
        now.className = "button compact";
        now.id = "link-sync-now";
        now.setAttribute("aria-label", "Sync from YouTube Playlist");
        const nowLabel = document.createElement("span");
        nowLabel.className = "label-text";
        nowLabel.textContent = "Sync";
        now.append(icon("arrow.triangle.2.circlepath"), nowLabel);
        let asking = false;
        const draw = () => {
            const synced = playlistSyncs.get(link);
            toggle.setAttribute("aria-checked", String(!!synced || syncWanted.has(link)));
            toggle.disabled = asking;
            const syncing = !!synced?.syncing;
            if (synced && !now.isConnected) toggle.before(now);
            if (!synced) now.remove();
            if (!now.classList.contains("failed")) progress(now, syncing ? undefined : null);
        };
        drawSync = draw;
        const set = async (on) => {
            if (asking) return;
            error.hidden = true;
            asking = true;
            draw();
            try {
                if (on) {
                    try {
                        takeSyncs(await api("/api/playlists", { link, on: true }));
                    } catch (failure) {
                        // The Mac doesn't know the album yet: sync turns on once Add Album finishes.
                        if (albums.get(link)?.done && !albums.get(link)?.error) throw failure;
                        syncWanted.add(link);
                    }
                } else {
                    syncWanted.delete(link);
                    if (playlistSyncs.has(link)) takeSyncs(await api("/api/playlists", { link, on: false }));
                }
            } catch (failure) {
                error.textContent = failure.message;
                error.hidden = false;
            }
            asking = false;
            draw();
        };
        row.onclick = () => set(toggle.getAttribute("aria-checked") !== "true");
        now.onclick = async (event) => {
            // The row turns sync off when tapped anywhere else.
            event.stopPropagation();
            if (now.classList.contains("working")) return;
            clearFailures();
            progress(now, undefined);
            try {
                takeSyncs(await api("/api/playlists", { link, now: true }));
                work.askedAt = 0;
                // The Mac lists the playlist as syncing until its new songs are in the album, for at most ten minutes.
                const deadline = Date.now() + 600000;
                let synced = playlistSyncs.get(link);
                while (synced?.syncing && Date.now() < deadline) {
                    await new Promise((resolve) => setTimeout(resolve, 1000));
                    takeSyncs(await api("/api/playlists"));
                    synced = playlistSyncs.get(link);
                }
                progress(now, null);
                if (synced?.error) throw new Error(synced.error);
                const name = `“${synced?.album || title}”`;
                const added = synced?.added || 0;
                setPlace(place, added > 0 ? `Added ${added === 1 ? "1 song" : `${spaced(added)} songs`} to ${name}` : `No new songs in ${name}`);
                place.hidden = false;
                setTimeout(() => (place.hidden = true), 8000);
            } catch (failure) {
                fail(now, $("open-error"), failure);
            }
        };
        draw();
        readSyncs();
        return [row, error];
    }

    /** The song of an album that is being added that a row of the list is: the one with the same page, or the one at
     * the same place when the titles agree, as a Spotify album's songs download from pages that a search found. */
    function albumTrack(status, row, index) {
        const tracks = status?.tracks;
        if (!tracks) return null;
        const same = tracks.find((track) => track.link && track.link === row.dataset.link);
        if (same) return same;
        const letters = (text) => (text || "").normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");
        const track = tracks[index];
        if (!track) return null;
        const a = letters(track.title), b = letters(row.dataset.title);
        return a && b && (a.includes(b) || b.includes(a)) ? track : null;
    }

    /** Where a song of an album that is being added got to, on the right of its row: Waiting, its percent while it
     * downloads (Slow when it hasn't moved for a while), Added, In library or Failed. */
    function trackPill(track) {
        const percent = track.progress != null ? `${Math.round(track.progress * 100)}%` : null;
        switch (track.state) {
            case "downloading": return pill(track.slow ? `Slow · ${percent || "0%"}` : percent || "0%", "honey");
            case "done": return pill("Added", "sage");
            case "skipped": return pill("In library");
            case "failed": return pill("Failed", "red");
            default: return pill(percent || "Waiting", "muted");
        }
    }

    /** Add Album, for each link: the job on the Mac, kept while the link is shown again. */
    const albums = new Map();

    /** Add Album: the Mac downloads every song of the album into its synced folder, which the iPhone's folder sync
     * brings over. The button shows the songs done (`3 of 12`), then Added, and each row shows where its song got to.
     * A failure turns it red with Retry, which downloads the songs that are still missing, and an add that stopped
     * gets Resume, which goes on from where it stopped. */
    function albumButton(link, rows, place) {
        const button = document.createElement("button");
        button.className = "button compact";
        button.id = "link-add-album";
        const label = document.createElement("span");
        label.className = "label-text";
        button.append(icon("plus"), label);
        const line = document.createElement("div");
        line.className = "link-album-line";
        line.append(button);
        const draw = (status) => {
            const done = status?.done && !status.error;
            const running = status && !status.done;
            const kept = status?.ended === "kept" ? (status.added === 1 ? "1 song added" : `${spaced(status.added)} songs added`) : null;
            label.textContent = kept || (done ? "Added" : running && status.total > 0 ? `${status.completed} of ${status.total}` : status?.stopped ? "Resume" : "Add to Library");
            button.classList.toggle("added", !!done);
            button.disabled = !!done;
            progress(button, running ? (status.total > 0 ? status.progress : undefined) : null);
            // Once an add started, the button reads like the iPhone's pill: `2 of 6` or Added, with no plus, and with an
            // arrow that keeps dropping while the songs download.
            button.classList.toggle("started", !!status);
            let drop = button.querySelector(".drop");
            if (running && status.total > 0) {
                if (!drop) label.before((drop = downloadGlyph()));
            } else drop?.remove();
            // Under the buttons, on a line of its own that fills the same width.
            line.querySelector(".pill.downloads")?.remove();
            if (status?.total > 0 && !status.synced) line.append(pill("In Downloads on the Mac", "honey downloads"));
            // The Mac adds the album whatever the page does meanwhile.
            if (running) setAlbumPlace(place, status);
            place.hidden = !running;
            rows.forEach((row, index) => {
                const track = albumTrack(status, row, index);
                // A song that the add hasn't added yet waits for it, rather than downloading a second time on its own.
                row.toggleAttribute("data-waits", !!(running && track && track.state !== "done" && track.state !== "skipped"));
                const pills = row.querySelector(".pills");
                if (!pills) return;
                pills.querySelector(".track")?.remove();
                // The pill takes the place of the length on the right, in a list of several artists.
                row.querySelector(".length")?.toggleAttribute("hidden", !!track);
                if (track) {
                    const shown = trackPill(track);
                    shown.classList.add("track");
                    pills.append(shown);
                }
                progress(row, track?.state === "downloading" ? track.progress || 0 : null);
            });
        };
        draw(albums.get(link));
        // The Stop menu of the add: Keep ends it with the songs that finished, Delete deletes what the Mac downloaded, and
        // a tap outside the menu leaves the add running.
        let choice = null;
        let stop = null;
        const outside = (event) => {
            if (!event.target.closest(".album-choice, .stop-menu")) closeChoice();
        };
        const closeChoice = () => {
            choice?.remove();
            choice = null;
            document.removeEventListener("click", outside, true);
        };
        const end = (status, how) => {
            closeChoice();
            stop?.remove();
            stop = null;
            api(`/api/album/${status.id}`, { end: how }).catch((error) => fail(button, $("open-error"), error));
        };
        const ask = (status) => {
            if (choice) return closeChoice();
            const finished = status.added || 0;
            const item = (text, className, action, disabled = false) => {
                const b = document.createElement("button");
                b.className = className;
                b.setAttribute("role", "menuitem");
                b.textContent = text;
                b.disabled = disabled;
                b.onclick = action;
                return b;
            };
            const menu = document.createElement("div");
            menu.className = "menu album-stop-menu";
            menu.setAttribute("role", "menu");
            menu.setAttribute("aria-label", "Stop adding the album");
            menu.append(
                item(`Keep currently downloaded songs (${spaced(finished)})`, "", () => end(albums.get(link) || status, "keep"), finished === 0),
                item("Delete downloaded songs", "danger", () => end(albums.get(link) || status, "delete"))
            );
            choice = document.createElement("div");
            choice.className = "album-choice";
            choice.append(menu);
            line.after(choice);
            document.addEventListener("click", outside, true);
        };
        button.onclick = async () => {
            if (button.classList.contains("working")) return;
            clearFailures();
            draw({ done: false, total: 0 });
            try {
                let status = await api("/api/album", { link });
                // The home view's card shows the add too.
                work.askedAt = 0;
                const token = (button.token = {});
                stop = addStopMenu(button, () => ask(albums.get(link) || status));
                while (!status.done) {
                    albums.set(link, status);
                    if (button.token === token && button.isConnected) draw(status);
                    await new Promise((resolve) => setTimeout(resolve, 1000));
                    status = await api(`/api/album/${status.id}`);
                }
                closeChoice();
                stop?.remove();
                stop = null;
                // Delete, here or on the Mac, leaves the link as it was before the add.
                if (status.ended === "deleted") {
                    albums.delete(link);
                    if (button.isConnected) draw(null);
                    return;
                }
                albums.set(link, status);
                if (!status.error) syncAdded(link);
                if (!button.isConnected) return;
                draw(status);
                if (status.error) {
                    const message = status.stopped ? `Stopped at ${status.completed} of ${status.total}` : status.error;
                    fail(button, $("open-error"), new Error(message));
                    // Resume goes on from the songs that the Mac kept.
                    if (status.stopped) label.textContent = "Resume";
                }
            } catch (error) {
                closeChoice();
                stop?.remove();
                stop = null;
                albums.delete(link);
                if (button.isConnected) fail(button, $("open-error"), error);
            }
        };
        return line;
    }

    /** A download symbol whose arrow keeps dropping onto its line while songs download, as on the iPhone. */
    function downloadGlyph() {
        const glyph = document.createElement("span");
        glyph.className = "drop";
        glyph.setAttribute("aria-hidden", "true");
        const shaft = document.createElement("span");
        shaft.className = "shaft";
        shaft.append(icon("arrow.down"), icon("arrow.down"));
        const base = document.createElement("span");
        base.className = "base";
        glyph.append(shaft, base);
        return glyph;
    }

    /** The Mac that adds an album on the left and `Safe to leave` on the right, close above a bar along the bottom
     * edge of the card that fills as the songs download. */
    function setAlbumPlace(place, status) {
        const share = status.total > 0 ? (status.progress ?? status.completed / status.total) : 0;
        place.style.setProperty("--done", `${Math.round(Math.min(Math.max(share, 0), 1) * 100)}%`);
        if (place.classList.contains("album")) return;
        place.classList.add("album");
        delete place.dataset.text;
        const where = document.createElement("span");
        where.className = "where";
        const name = document.createElement("span");
        name.textContent = `On ${state?.mac || "the Mac"}`;
        where.append(icon("desktopcomputer"), name);
        const advice = document.createElement("span");
        advice.className = "advice";
        advice.textContent = "Safe to leave";
        const edge = document.createElement("span");
        edge.className = "link-edge";
        edge.setAttribute("aria-hidden", "true");
        place.replaceChildren(where, advice, edge);
    }

    /** The dim line under a pasted album's head: on one line when it fits, or else broken at its dot, rather than in
     * the middle of `safe to leave`. */
    function setPlace(place, text) {
        if (place.classList.contains("album")) {
            place.classList.remove("album");
            delete place.dataset.text;
        }
        if (place.dataset.text === text) return;
        place.dataset.text = text;
        fitPlace(place);
        placeFit.observe(place);
    }

    function fitPlace(place) {
        if (place.classList.contains("album")) return;
        const text = place.dataset.text || "";
        place.textContent = text;
        place.style.whiteSpace = "nowrap";
        const fits = place.scrollWidth <= place.clientWidth;
        place.style.whiteSpace = "";
        if (!fits) place.replaceChildren(...text.split(" · ").flatMap((part, index) => (index ? [document.createElement("br"), part] : [part])));
    }

    /** Fits the line again when its width changes, as when it shows or the phone turns. */
    const placeFit = new ResizeObserver((entries) =>
        entries.forEach((entry) => {
            if (entry.target.fittedWidth === entry.contentRect.width) return;
            entry.target.fittedWidth = entry.contentRect.width;
            fitPlace(entry.target);
        })
    );

    /** A Spotify song plays in Spotify on the Mac, and a song of another site in Muskey Player. */
    async function playEntry(entry, row, details) {
        if (row.classList.contains("working") || row.hasAttribute("data-waits")) return;
        const artist = row.querySelector(".song-artist");
        const link = details.site === "Spotify" && entry.uri ? entry.uri : entry.link;
        preferPhone();
        clearFailures();
        const asked = ++songAsked;
        let stop = null;
        try {
            const job = await api("/api/open", { link });
            stop = stopJob(row, job);
            await follow(job, row);
            stop.remove();
            $("link").value = "";
            showLink(null);
            $("link-play").disabled = true;
            await refreshState();
            if (asked === songAsked) openSong();
        } catch (error) {
            stop?.remove();
            if (error.message === "Stopped") return;
            progress(row, null);
            row.classList.add("failed");
            artist.dataset.artist = artist.textContent;
            artist.textContent = error.message;
            setTimeout(() => {
                row.classList.remove("failed");
                artist.textContent = artist.dataset.artist;
            }, 6000);
        }
    }

    /** Play all: a Spotify list plays in Spotify, and the songs of another site's list play one after the other in
     * Muskey Player, each downloaded when its turn comes. */
    function playAll(details, control) {
        const body = details.site === "Spotify" && details.uri ? { link: details.uri } : { links: details.entries.map((entry) => entry.link) };
        return openOnMac(body, control, $("open-error"));
    }

    /** The file of the last upload that failed, which Retry sends again. */
    let uploadFile = null;

    function chooseFile(event) {
        const row = $("upload");
        if (row.classList.contains("working")) return;
        // The ✕ of a failed upload forgets the file, and the next tap picks another one.
        if (event?.target?.closest?.("#upload-dismiss")) {
            uploadFile = null;
            return clearFailures();
        }
        if (row.classList.contains("failed") && uploadFile) {
            preferPhone();
            return sendFile(uploadFile);
        }
        // The picker answers outside the tap, so the audio is allowed to start here and plays once a file is picked.
        if (output !== "phone" && phoneByDefault()) player.unlock();
        $("upload-file").value = "";
        // A picker closed without a file leaves the audio that was started for it running, which on iOS keeps another
        // app's music paused. One handler, so that pickers opened again don't pile them up.
        $("upload-file").oncancel = () => { if (output !== "phone") player.relock(); };
        $("upload-file").click();
    }

    /** Counts the songs asked for. A song that took long to download or to send opens the song view only when no
     * other song was asked for meanwhile, or it would close the view of the song that the person moved on to. */
    let songAsked = 0;

    /** A file of this phone is sent to the Mac, with its progress as a fill in the row, and plays there. */
    async function sendFile(file) {
        const asked = ++songAsked;
        const row = $("upload");
        uploadFile = file;
        clearFailures();
        progress(row, 0);
        report(`sending ${file.name} (${(file.size / 1e6).toFixed(1)} MB)`, "info");
        try {
            const job = await new Promise((resolve, reject) => {
                const request = new XMLHttpRequest();
                request.open("POST", "/api/upload");
                request.setRequestHeader("Content-Type", "application/octet-stream");
                request.setRequestHeader("X-File-Name", encodeURIComponent(file.name));
                request.upload.onprogress = (event) => {
                    if (event.lengthComputable) progress(row, event.loaded / event.total);
                };
                request.onload = () => {
                    if (request.status === 200) return resolve(JSON.parse(request.responseText));
                    reject(new Error(request.responseText || `The Mac answered ${request.status}`));
                };
                request.onerror = () => reject(new Error("The file didn't reach the Mac"));
                request.send(file);
            });
            progress(row, undefined);
            await follow(job, row);
            uploadFile = null;
            await refreshState();
            if (asked === songAsked) openSong();
        } catch (error) {
            if (error.message === "Stopped") return;
            report(`sending ${file.name} failed: ${error.message}`);
            fail(row, $("open-error"), error);
        }
    }

    // MARK: Settings

    // MARK: Song title

    /** Where the song view shows the title and artist: below the record, on the dimmed cover, in the top row, or
     * along the grooves. Kept on this phone. */
    const TITLE_KEY = "muskey.songTitle";
    const TITLE_PLACES = ["below", "cover", "bar", "grooves"];
    function titlePlace() {
        try {
            const place = localStorage.getItem(TITLE_KEY);
            return TITLE_PLACES.includes(place) ? place : "below";
        } catch {
            return "below";
        }
    }
    document.documentElement.dataset.songTitle = titlePlace();
    $("title-choice").addEventListener("click", (event) => {
        const button = event.target.closest("button[data-title]");
        if (!button) return;
        try {
            localStorage.setItem(TITLE_KEY, button.dataset.title);
        } catch {}
        document.documentElement.dataset.songTitle = button.dataset.title;
        drawSettings();
    });

    function drawSettings() {
        const place = document.documentElement.dataset.songTitle;
        for (const button of $("title-choice").querySelectorAll("button")) button.setAttribute("aria-pressed", String(button.dataset.title === place));
        const choice = streamChoice();
        for (const button of $("stream-choice").querySelectorAll("button")) button.setAttribute("aria-pressed", String(button.dataset.stream === choice));
        $("stream-note").textContent = choice === "uncompressed" ? "~700MB/h (can stutter on slower connections)" : webCodecs ? "~70MB/h" : "~70MB/h with a 5 second buffering delay";
        $("stream-https").hidden = webCodecs || location.protocol === "https:";
        const pair = skipPair();
        for (const button of $("skip-choice").querySelectorAll("button")) button.setAttribute("aria-pressed", String(button.dataset.skip === pair));
    }

    $("skip-choice").addEventListener("click", (event) => {
        const button = event.target.closest("button[data-skip]");
        if (button && button.dataset.skip !== skipPair()) setSkipPair(button.dataset.skip);
    });

    // MARK: Gestures

    /** The sheet that lists what the touches of the song view do. A pill in the song view's top row shows it on the
     * first songs opened, until the pill is dismissed or the sheet is seen. */
    const GESTURES_KEY = "muskey:gestures-hint";
    const GESTURES_HINT_OPENS = 3;
    function gesturesHintShown() {
        try {
            const count = Number(localStorage.getItem(GESTURES_KEY) || 0);
            return count < GESTURES_HINT_OPENS ? count : null;
        } catch {
            return null;
        }
    }
    function forgetGesturesHint() {
        $("gestures-hint").hidden = true;
        try {
            localStorage.setItem(GESTURES_KEY, String(GESTURES_HINT_OPENS));
        } catch {}
    }
    /** Shows the pill for a song view that just opened, and counts the opening. */
    function offerGestures() {
        const count = gesturesHintShown();
        $("gestures-hint").hidden = count == null;
        if (count == null) return;
        try {
            localStorage.setItem(GESTURES_KEY, String(count + 1));
        } catch {}
    }
    function showGestures(shown) {
        $("gestures").hidden = !shown;
        if (!shown) return;
        forgetGesturesHint();
        $("gestures").querySelector(".settings-sheet").scrollTop = 0;
    }
    $("settings-gestures").onclick = () => {
        showSettings(false);
        showGestures(true);
    };
    $("dock-gestures").onclick = () => showGestures(true);
    $("gestures-hint-open").onclick = () => showGestures(true);
    $("gestures-hint-close").onclick = forgetGesturesHint;
    $("gestures-close").onclick = () => showGestures(false);
    $("gestures").addEventListener("click", (event) => {
        if (event.target === $("gestures")) showGestures(false);
    });

    function showSettings(shown) {
        $("settings").hidden = !shown;
        watchTVs(shown);
        if (!shown) return;
        drawSettings();
        $("online-error").hidden = true;
        readSettings();
    }

    // MARK: Noiseblend integration

    /** The Mac's Noiseblend integration, read again each time Settings opens, and null until the Mac answered once, while
     * the switch stays dimmed. A change that the Mac didn't make goes back, with the error under the switch. */
    let onlineKeys = null;
    let onlineAsking = false;
    function drawOnline() {
        const button = $("online-switch");
        button.setAttribute("aria-checked", String(onlineKeys === true));
        button.disabled = onlineKeys === null;
        $("online-details").classList.toggle("off", onlineKeys !== true);
    }
    /** The Mac's settings, read again each time Settings opens: Noiseblend integration and the App Store link. */
    async function readSettings() {
        try {
            const answer = await api("/api/settings");
            if (!onlineAsking && typeof answer?.onlineKeys === "boolean") onlineKeys = answer.onlineKeys;
            drawAppStore(answer?.appStore);
        } catch {}
        drawOnline();
    }
    async function setOnline(on) {
        if (onlineKeys === null || onlineAsking) return;
        const error = $("online-error");
        error.hidden = true;
        const before = onlineKeys;
        onlineAsking = true;
        onlineKeys = on;
        drawOnline();
        try {
            const answer = await api("/api/settings", { onlineKeys: on });
            onlineKeys = typeof answer?.onlineKeys === "boolean" ? answer.onlineKeys : on;
            report(`noiseblend integration: ${onlineKeys ? "on" : "off"}`, "info");
        } catch (failure) {
            onlineKeys = before;
            error.textContent = failure.message;
            error.hidden = false;
        }
        onlineAsking = false;
        drawOnline();
    }
    // The whole row flips the switch, as a tap on the label of a checkbox does, except the arrow that opens the site.
    $("online-row").addEventListener("click", (event) => {
        if (event.target.closest("#online-site")) return;
        setOnline(!onlineKeys);
    });

    // MARK: App Store

    /** Muskey on the App Store shows once the Mac found the iPhone app listed there, and never on Android. On an iPhone
     * or iPad the row opens the App Store app with an itms-apps link, which also works from the Home Screen web app,
     * where Safari shows no app banner. iPadOS reports itself as a Mac, so a touch screen tells the two apart. */
    function drawAppStore(link) {
        const shown = typeof link === "string" && link.startsWith("https://apps.apple.com/") && !/Android/i.test(navigator.userAgent);
        const row = $("app-store-link");
        $("app-store").hidden = !shown;
        if (!shown) {
            row.removeAttribute("href");
            return;
        }
        const id = link.match(/\/id(\d+)/)?.[1];
        const ua = navigator.userAgent;
        const onIOS = /iPhone|iPad|iPod/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1);
        if (onIOS && id) {
            row.href = `itms-apps://apps.apple.com/app/id${id}`;
            row.removeAttribute("target");
        } else {
            row.href = link;
            row.target = "_blank";
        }
    }

    // MARK: Apple TV

    /** The Mac's Apple TVs, with the rows of its Settings > Remote > Apple TV, so a Mac without a screen is paired with a
     * TV from here. They are read when Settings opens and every 10 seconds while it shows, which also brings the PIN
     * field of a pairing that started on another device. The Mac looks for TVs for 2 seconds before each answer. */
    let tvs = [];
    /** The speakers that the Mac sees, as `{id, name}`. */
    let tvSpeakers = [];
    /** A speaker on its way to the Mac, which a listing that answers meanwhile mustn't undo. */
    let tvChoosing = 0;
    /** The pairing that runs on the Mac: `{tv, phase, error}`, with the phase `connecting`, `pin`, `finishing` or
     * `failed`. */
    let tvPairing = null;
    /** A failed Unpair, whose reason shows under the TV's row while Unpair stays there to try again. */
    let tvNotice = null;
    /** A Pair, PIN or Cancel waits for the Mac's answer, which a listing that answers meanwhile mustn't undo. */
    let tvActing = 0;
    /** The volume of the TVs that play music, from 0 to 1, by their ids, and the change that waits for the Mac. */
    const tvLevels = new Map();
    let tvVolume = null;
    let tvUnpairing = null;
    let tvTimer = null;
    let tvDrawn = "";

    async function readTVs() {
        if ($("settings").hidden) return watchTVs(false);
        try {
            const answer = await api("/api/tv", undefined, 15000);
            if (tvChoosing) return;
            tvs = Array.isArray(answer?.tvs) ? answer.tvs : [];
            tvSpeakers = Array.isArray(answer?.speakers) ? answer.speakers : [];
            if (!tvActing) tvPairing = answer?.pairing ?? null;
        } catch {}
        drawTVs();
        readTVVolumes();
    }

    async function readTVVolumes() {
        for (const tv of tvs.filter((item) => item.paired && item.playing)) {
            if (tvVolume) return;
            try {
                const answer = await api("/api/tv/volume", { tv: tv.id }, 12000);
                if (!tvVolume) tvLevels.set(tv.id, answer?.level ?? null);
            } catch {}
        }
        drawTVs();
        for (const slider of document.querySelectorAll(".tv-volume input")) {
            const level = tvLevels.get(slider.dataset.tv);
            if (!tvVolume && level != null) slider.value = level;
        }
    }

    /** Sends the last place of the slider, one request at a time. */
    async function setTVVolume(tv, level) {
        tvLevels.set(tv.id, level);
        if (tvVolume) {
            tvVolume.level = level;
            return;
        }
        tvVolume = { level };
        while (tvVolume.level != null) {
            const next = tvVolume.level;
            tvVolume.level = null;
            await askTV("/api/tv/volume", { tv: tv.id, level: String(next) }, 12000);
        }
        tvVolume = null;
    }

    /** The volume of the speaker that the TV plays on, while music plays there. */
    function volumeRow(tv) {
        const line = document.createElement("label");
        line.className = "tv-volume";
        const icon = document.createElement("span");
        icon.className = "icon";
        icon.style.setProperty("--symbol", "url(/api/symbol/speaker.wave.2)");
        const title = document.createElement("span");
        title.className = "grow";
        title.textContent = "Volume";
        const slider = document.createElement("input");
        Object.assign(slider, { type: "range", min: 0, max: 1, step: 0.01, value: tvLevels.get(tv.id) });
        slider.dataset.tv = tv.id;
        slider.oninput = () => setTVVolume(tv, slider.valueAsNumber);
        line.append(icon, title, slider);
        return line;
    }
    function watchTVs(on) {
        clearInterval(tvTimer);
        tvTimer = null;
        if (!on) return;
        readTVs();
        tvTimer = setInterval(readTVs, 10000);
    }

    /** A POST about pairing, which the Mac answers with `{ok, error}`. Gives the reason when it failed, or null. */
    async function askTV(path, body, timeout) {
        try {
            const answer = await api(path, body, timeout);
            return answer?.ok ? null : answer?.error || "Pairing failed";
        } catch (error) {
            return error.message;
        }
    }

    async function pairTV(tv) {
        tvActing++;
        tvNotice = null;
        tvPairing = { tv: tv.id, phase: "connecting" };
        drawTVs();
        const error = await askTV("/api/tv/pair", { tv: tv.id }, 35000);
        tvActing--;
        // Cancel on the Mac or on another device ended this pairing meanwhile.
        if (tvPairing?.tv !== tv.id) return;
        tvPairing = error ? { tv: tv.id, phase: "failed", error } : { tv: tv.id, phase: "pin" };
        drawTVs();
        if (!error) $("tv-list").querySelector(".tv-pin input")?.focus();
    }

    async function sendPIN(tv, pin) {
        if (!/^\d{4}$/.test(pin)) return;
        tvActing++;
        tvPairing = { tv: tv.id, phase: "finishing" };
        drawTVs();
        const error = await askTV("/api/tv/pin", { pin }, 30000);
        tvActing--;
        if (tvPairing?.tv !== tv.id) return;
        if (error) {
            tvPairing = { tv: tv.id, phase: "failed", error };
            return drawTVs();
        }
        tvPairing = null;
        tvs = tvs.map((item) => (item.id === tv.id ? { ...item, paired: true } : item));
        drawTVs();
        report(`paired with ${tv.name}`, "info");
        // The Mac lists the TV under the identifier of its Keychain item from now on, which pairing can change.
        readTVs();
    }

    function cancelTVPairing() {
        tvPairing = null;
        drawTVs();
        askTV("/api/tv/cancel", {}, 10000);
    }

    async function unpairTV(tv) {
        tvActing++;
        tvNotice = null;
        tvUnpairing = tv.id;
        drawTVs();
        const error = await askTV("/api/tv/unpair", { tv: tv.id }, 10000);
        tvActing--;
        tvUnpairing = null;
        if (error) tvNotice = { tv: tv.id, text: error };
        else tvs = tv.found ? tvs.map((item) => (item.id === tv.id ? { ...item, paired: false } : item)) : tvs.filter((item) => item.id !== tv.id);
        drawTVs();
    }

    async function chooseSpeaker(tv, id) {
        const speaker = tvSpeakers.find((item) => item.id === id) ?? (tv.speaker?.id === id ? tv.speaker : null);
        const change = (fields) => {
            tvs = tvs.map((item) => (item.id === tv.id ? { ...item, ...fields } : item));
            drawTVs();
        };
        tvChoosing++;
        change({ speaker, speakerError: null });
        const error = await askTV("/api/tv/speaker", { tv: tv.id, ...(speaker ? { speaker: speaker.id, name: speaker.name } : {}) }, 25000);
        tvChoosing--;
        if (error) change({ speaker: tv.speaker, speakerError: error });
    }

    /** The speaker that a paired TV plays Muskey's music on: the ones that the Mac sees, and the picked one also while it
     * is away. */
    function speakerButton(tv) {
        const button = document.createElement("label");
        button.className = `tv-speaker${tv.speaker ? " picked" : ""}`;
        const icon = document.createElement("span");
        icon.className = "icon";
        icon.style.setProperty("--symbol", `url(/api/symbol/hifispeaker${tv.speaker ? ".fill" : ""})`);
        const select = document.createElement("select");
        select.setAttribute("aria-label", "Speaker for music");
        const group = document.createElement("optgroup");
        group.label = "Speaker for music";
        const listed = tv.speaker && !tvSpeakers.some((item) => item.id === tv.speaker.id) ? [tv.speaker, ...tvSpeakers] : tvSpeakers;
        group.append(new Option("Set on the TV", ""), ...listed.map((item) => new Option(item.name, item.id)));
        select.append(group);
        select.value = tv.speaker?.id ?? "";
        select.onchange = () => chooseSpeaker(tv, select.value);
        button.append(icon, select);
        return button;
    }

    function tvStatus(kind, text, spinning) {
        const status = document.createElement("span");
        status.className = `tv-status ${kind}`;
        const mark = document.createElement("span");
        mark.className = spinning ? "spin" : "dot";
        status.append(mark, text);
        return status;
    }
    function tvButton(text, kind, action) {
        const button = document.createElement("button");
        button.className = `small-button ${kind}`.trim();
        button.textContent = text;
        button.onclick = action;
        return button;
    }

    /** Draws the rows again only when something on them changed, so a PIN being typed keeps its field. */
    function drawTVs() {
        const list = $("tv-list");
        $("tv-section").hidden = tvs.length === 0;
        const drawn = JSON.stringify([tvs, tvSpeakers, tvPairing, tvNotice, tvUnpairing, tvs.map((tv) => tvLevels.get(tv.id) != null)]);
        if (drawn === tvDrawn) return;
        tvDrawn = drawn;
        const sorted = [...tvs].sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" }));
        list.replaceChildren(...sorted.map((tv) => {
            const pairing = tvPairing?.tv === tv.id ? tvPairing : null;
            const row = document.createElement("div");
            row.className = "row tv-row";
            const icon = document.createElement("span");
            icon.className = "icon";
            icon.style.setProperty("--symbol", "url(/api/symbol/appletv)");
            const name = document.createElement("span");
            name.className = "grow tv-name";
            const label = document.createElement("span");
            label.className = "row-label";
            label.textContent = tv.name;
            name.append(label);
            row.append(icon, name);
            const phase = pairing?.phase;
            if (phase === "connecting") name.append(tvStatus("", "Connecting", true));
            else if (phase === "finishing") name.append(tvStatus("", "Pairing", true));
            else if (phase === "failed") {
                name.append(tvStatus("failed", "Pairing failed"));
                row.append(tvButton("Retry", "retry", () => pairTV(tv)));
            } else if (phase === "pin") row.append(tvButton("Cancel", "", cancelTVPairing));
            else if (tv.paired) {
                name.append(tv.found ? tvStatus("paired", "Paired") : tvStatus("", "Not found"));
                if (tvSpeakers.length || tv.speaker) row.append(speakerButton(tv));
                const unpair = tvButton("Unpair", "", () => unpairTV(tv));
                unpair.disabled = tvUnpairing === tv.id;
                row.append(unpair);
            } else if (tv.found) row.append(tvButton("Pair", "honey", () => pairTV(tv)));
            if (phase === "pin") {
                // The digits are typed on a number pad, which has no return key, so Pair sends them.
                const line = document.createElement("div");
                line.className = "tv-pin";
                const field = document.createElement("input");
                field.inputMode = "numeric";
                field.autocomplete = "off";
                field.maxLength = 4;
                field.placeholder = "PIN";
                field.setAttribute("aria-label", "PIN");
                const hint = document.createElement("span");
                hint.className = "hint";
                hint.textContent = "PIN shown on the TV";
                const pair = tvButton("Pair", "honey", () => sendPIN(tv, field.value));
                pair.disabled = true;
                field.oninput = () => {
                    const digits = field.value.replace(/\D/g, "").slice(0, 4);
                    if (digits !== field.value) field.value = digits;
                    pair.disabled = digits.length !== 4;
                };
                field.onkeydown = (event) => {
                    if (event.key === "Enter") sendPIN(tv, field.value);
                };
                line.append(field, hint, pair);
                row.append(line);
            }
            if (!phase && tv.paired && tv.playing && tvLevels.get(tv.id) != null) row.append(volumeRow(tv));
            const reason = phase === "failed" ? pairing.error : tvNotice?.tv === tv.id ? tvNotice.text : !phase ? tv.speakerError : null;
            if (reason) {
                const line = document.createElement("div");
                line.className = "tv-reason";
                line.textContent = reason;
                row.append(line);
            }
            return row;
        }));
    }

    // MARK: Jump to

    const JUMP_KINDS = {
        artist: { pill: "Artist", section: "Artists", symbol: "person.fill" },
        album: { pill: "Album", section: "Albums", symbol: "square.stack.fill" },
        song: { pill: "Song", section: "Songs", symbol: "music.note" },
    };
    let jumpAsked = 0;
    let jumpTimer;
    let jumpResults = [];
    let jumpSelected = -1;

    function showJump(shown) {
        $("jump").hidden = !shown;
        if (!shown) return;
        $("jump-field").value = "";
        jumpResults = [];
        $("jump-list").replaceChildren();
        loadJump();
        $("jump-field").focus();
    }

    /** The results of the words in the field, ranked on the Mac, or the songs played last while it is empty. */
    async function loadJump() {
        const query = $("jump-field").value.trim();
        const asked = ++jumpAsked;
        let answer;
        try {
            answer = await api(`/api/jump?q=${encodeURIComponent(query)}`);
        } catch (error) {
            answer = { results: [], folders: -1, error: error.message };
        }
        if (asked !== jumpAsked) return;
        jumpResults = answer.results;
        jumpSelected = query && jumpResults.length ? answer.best ?? 0 : -1;
        const examples = answer.examples ? [jumpExamples(answer.examples)] : [];
        if (!jumpResults.length && examples.length) return $("jump-list").replaceChildren(...examples);
        if (!jumpResults.length) {
            const empty = document.createElement("div");
            empty.className = "empty";
            empty.textContent = answer.error ?? (answer.folders === 0 ? "Add a music folder in Muskey's Settings > Library" : query ? "No songs, albums or artists match" : "");
            $("jump-list").replaceChildren(...(empty.textContent ? [empty] : []));
            return;
        }
        // A card for each kind, which the Mac lists together. The songs played last are one card.
        const sections = [];
        let card;
        jumpResults.forEach((result, index) => {
            if (!index || (!answer.recent && result.kind !== jumpResults[index - 1].kind)) {
                const kind = answer.recent ? null : JUMP_KINDS[result.kind];
                const section = document.createElement("section");
                section.className = "section";
                const head = document.createElement("div");
                head.className = "label";
                const title = document.createElement("span");
                title.className = `jump-title${kind ? ` kind-${result.kind}` : ""}`;
                if (kind) title.append(icon(kind.symbol));
                title.append(kind?.section ?? "Recent");
                head.append(title);
                card = document.createElement("div");
                card.className = "card";
                section.append(head, card);
                sections.push(section);
            }
            card.append(jumpRow(result, index));
        });
        $("jump-list").replaceChildren(...examples, ...sections);
        if (jumpSelected > 0) $("jump-list").querySelectorAll(".jump-row")[jumpSelected].scrollIntoView({ block: "nearest" });
        else $("jump-list").closest(".settings-sheet").scrollTop = 0;
    }

    /** Searches by the sound of the songs, which fill the field when they are tapped. */
    function jumpExamples(examples) {
        const section = document.createElement("section");
        section.className = "section";
        const head = document.createElement("div");
        head.className = "label";
        head.textContent = "Sound, tempo and key";
        const buttons = document.createElement("div");
        buttons.className = "jump-examples";
        buttons.append(...examples.map((example) => {
            const button = document.createElement("button");
            button.textContent = example;
            button.onclick = () => {
                $("jump-field").value = example;
                loadJump();
                $("jump-field").focus();
            };
            return button;
        }));
        section.append(head, buttons);
        return section;
    }

    function jumpRow(result, index) {
        const row = document.createElement("button");
        row.className = "row song-row jump-row";
        row.classList.toggle("selected", index === jumpSelected);
        const art = cover(result.cover);
        if (result.kind === "artist") art.classList.add("round");
        const texts = document.createElement("div");
        texts.className = "grow";
        const title = document.createElement("div");
        title.className = "song-title";
        title.textContent = result.title;
        const subtitle = document.createElement("div");
        subtitle.className = "song-artist";
        subtitle.textContent = result.subtitle;
        if (result.values) {
            // What the song's sound has of the search keeps its width, and the artist is cut before it.
            const names = document.createElement("span");
            names.textContent = result.subtitle;
            const values = document.createElement("span");
            values.className = "jump-values";
            values.textContent = ` · ${result.values}`;
            subtitle.classList.add("has-values");
            subtitle.replaceChildren(names, values);
        }
        texts.append(title, subtitle);
        row.append(art, texts);
        if (result.openIn) row.append(openInButton({ kind: result.kind, id: result.id }));
        row.append(pill(JUMP_KINDS[result.kind].pill, `kind-${result.kind}`));
        row.onclick = () => playJump(result, row);
        // Only a pointer that moves highlights a row, so rows that change under a still pointer keep the highlight.
        row.onpointermove = (event) => {
            if (event.pointerType === "mouse") selectJump(index);
        };
        return row;
    }

    function selectJump(index) {
        if (index === jumpSelected) return;
        jumpSelected = index;
        const rows = $("jump-list").querySelectorAll(".jump-row");
        rows.forEach((row, at) => row.classList.toggle("selected", at === index));
        rows[index]?.scrollIntoView({ block: "nearest" });
    }

    /** A song, an album or an artist's albums play on the Mac, and the song view opens once the first song plays. */
    async function playJump(result, row) {
        if (row.classList.contains("working")) return;
        preferPhone();
        clearFailures();
        const subtitle = row.querySelector(".song-artist");
        const asked = ++songAsked;
        try {
            await follow(await api("/api/jump", { kind: result.kind, id: result.id }), row);
            showJump(false);
            await refreshState();
            if (asked === songAsked) openSong();
        } catch (error) {
            if (error.message === "Stopped") return;
            progress(row, null);
            row.classList.add("failed");
            subtitle.dataset.subtitle = subtitle.textContent;
            subtitle.textContent = error.message;
            setTimeout(() => {
                row.classList.remove("failed");
                subtitle.textContent = subtitle.dataset.subtitle;
            }, 6000);
        }
    }

    $("jump-open").onclick = () => showJump(true);
    $("jump-close").onclick = () => showJump(false);
    $("jump").addEventListener("click", (event) => {
        if (event.target === $("jump")) showJump(false);
    });
    $("jump-field").oninput = () => {
        clearTimeout(jumpTimer);
        jumpTimer = setTimeout(loadJump, 120);
    };
    $("jump-field").addEventListener("keydown", (event) => {
        if (event.key === "ArrowDown" || event.key === "ArrowUp") {
            event.preventDefault();
            if (!jumpResults.length) return;
            const step = event.key === "ArrowDown" ? 1 : -1;
            selectJump(Math.min(Math.max(jumpSelected + step, 0), jumpResults.length - 1));
        } else if (event.key === "Enter" && event.shiftKey) {
            // ⇧↩ opens the highlighted result on other sites, as on the Mac.
            event.preventDefault();
            const result = jumpResults[jumpSelected];
            if (result?.openIn) showOpenIn({ kind: result.kind, id: result.id });
        } else if (event.key === "Enter") {
            event.preventDefault();
            const row = $("jump-list").querySelectorAll(".jump-row")[jumpSelected];
            if (row) playJump(jumpResults[jumpSelected], row);
        } else if (event.key === "Escape") {
            event.preventDefault();
            showJump(false);
        }
    });
    // J on a keyboard opens Jump to, unless a field has the keyboard, and Escape closes it.
    document.addEventListener("keydown", (event) => {
        if (event.metaKey || event.ctrlKey || event.altKey) return;
        if (event.key === "Escape" && !$("open-in").hidden) return closeOpenIn();
        if (event.key === "Escape" && !$("unavailable").hidden) return closeUnavailable();
        if (event.key === "Escape" && !$("jump").hidden) return showJump(false);
        if (event.key !== "j" && event.key !== "J") return;
        const target = event.target;
        if (target instanceof HTMLElement && (target.isContentEditable || ["INPUT", "TEXTAREA", "SELECT"].includes(target.tagName))) return;
        if (!$("jump").hidden) return;
        event.preventDefault();
        showJump(true);
    });

    $("settings-open").onclick = () => showSettings(true);
    $("settings-close").onclick = () => showSettings(false);
    $("settings").addEventListener("click", (event) => {
        if (event.target === $("settings")) showSettings(false);
    });
    $("stream-choice").addEventListener("click", (event) => {
        const button = event.target.closest("button[data-stream]");
        if (!button || button.dataset.stream === streamChoice()) return;
        try {
            localStorage.setItem(STREAM_KEY, button.dataset.stream);
        } catch {}
        drawSettings();
        report(`stream: ${button.dataset.stream} picked`, "info");
        // A phone that listens switches streams inside this tap, which iOS asks of a sound that starts.
        if (output !== "phone") return;
        player.stop();
        player.start().catch((error) => report(`audio refused: ${error.name} ${error.message}`));
    });

    // MARK: Install

    /** Install Muskey floats at the bottom of Home, as on legume, 2 seconds after the page loads: with Install where the
     * browser offers its install dialog (Chrome, Android, over HTTPS), or with the steps of the Share menu on an iPhone
     * or iPad. Android always gets the button, and without the dialog (Incognito, plain HTTP) a tap on it shows the
     * steps of Chrome's menu. A hidden pill stays away for 21 days. */
    const INSTALL_HIDDEN_KEY = "muskey:install-hidden";
    const INSTALL_QUIET_DAYS = 21;
    const appleTouch = /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
    const android = /Android/i.test(navigator.userAgent);
    let installPrompt = null;
    let installReady = false;
    let installSteps = false;

    function installHidden() {
        try {
            const at = Number(localStorage.getItem(INSTALL_HIDDEN_KEY));
            return at > 1 && Date.now() - at < INSTALL_QUIET_DAYS * 86400000;
        } catch {
            return false;
        }
    }

    function hideInstall() {
        try {
            localStorage.setItem(INSTALL_HIDDEN_KEY, String(Date.now()));
        } catch {}
        drawInstall();
    }

    function drawInstall() {
        const pill = $("install");
        const shown = installReady && !standalone && !installHidden() && !$("home").hidden && (installPrompt !== null || appleTouch || android);
        document.documentElement.classList.toggle("has-install-pill", shown);
        if (!shown) {
            pill.classList.remove("open");
            pill.hidden = true;
            return;
        }
        $("install-button").hidden = installSteps || !(installPrompt || android);
        $("install-share").hidden = Boolean(installPrompt) || android || !appleTouch;
        $("install-menu").hidden = !installSteps;
        if (pill.hidden) {
            pill.hidden = false;
            // The next frame, so the pill eases in from below.
            requestAnimationFrame(() => pill.classList.add("open"));
        }
    }

    addEventListener("beforeinstallprompt", (event) => {
        event.preventDefault();
        installPrompt = event;
        installSteps = false;
        drawInstall();
    });
    addEventListener("appinstalled", hideInstall);
    setTimeout(() => {
        installReady = true;
        drawInstall();
    }, 2000);

    // MARK: Files on the Mac

    /** What the Files screen asked for last, so an older answer that comes later is dropped. */
    let filesAsked = null;
    let filesTimer = 0;
    /** The folder that the Files screen shows, by its ID, or null at the top. */
    let filesDir = null;
    const SORT_KEY = "muskey:files-sort";
    let filesSort = (() => {
        try {
            return localStorage.getItem(SORT_KEY) === "added" ? "added" : "name";
        } catch {
            return "name";
        }
    })();

    function openFiles() {
        clearFailures();
        show("files");
        if (history.state?.files !== true) {
            filesDir = null;
            history.pushState({ files: true, dir: null }, "");
        }
        loadFiles();
    }

    /** A folder opens over the one that holds it, which keeps its place in the list for the way back. */
    function openFolder(id) {
        history.replaceState({ ...history.state, scroll: scrollY }, "");
        history.pushState({ files: true, dir: id }, "");
        filesDir = id;
        $("files-search").value = "";
        loadFiles(0);
    }

    /** The search over every folder while the search bar has words, the folder otherwise. */
    async function loadFiles(scroll) {
        const query = $("files-search").value.trim();
        const asked = `${query}|${filesDir}|${filesSort}`;
        filesAsked = asked;
        let answer;
        try {
            answer = query
                ? await api(`/api/files?q=${encodeURIComponent(query)}`)
                : await api(`/api/folder?id=${encodeURIComponent(filesDir ?? "")}&sort=${filesSort}`);
        } catch (error) {
            answer = { folders: -1, files: [], more: false, error: error.message };
        }
        if (asked !== filesAsked) return;
        $("files-title").textContent = (!query && answer.name) || "Files on the Mac";
        $("files-close").setAttribute("aria-label", filesDir ? "Close folder" : "Close files");
        $("files-more").hidden = !answer.more;
        const sections = query ? searchSections(answer) : folderSections(answer);
        if (!sections.length) {
            const empty = document.createElement("div");
            empty.className = "empty";
            empty.textContent = answer.error ?? (answer.folders === 0 ? "Add folders in Muskey's Settings > Remote to list their songs here" : query ? "No songs match" : "No songs");
            if (answer.error) {
                // The list that couldn't load: the reason, and a button that asks again.
                const retry = document.createElement("button");
                retry.className = "button compact retry";
                retry.textContent = "Retry";
                retry.onclick = () => {
                    retry.disabled = true;
                    loadFiles(scrollY);
                };
                empty.append(retry);
            }
            $("files-list").replaceChildren(empty);
        } else {
            $("files-list").replaceChildren(...sections);
        }
        drawLetters();
        restoreTagForm("files");
        if (scroll !== undefined) scrollTo(0, scroll);
    }

    function filesSection(label, rows, extra) {
        const section = document.createElement("section");
        section.className = "section";
        const head = document.createElement("div");
        head.className = "label";
        const text = document.createElement("span");
        text.textContent = label;
        head.append(text);
        if (extra) head.append(extra);
        const card = document.createElement("div");
        card.className = "card";
        card.append(...rows);
        section.append(head, card);
        return section;
    }

    function searchSections(answer) {
        return answer.files.length ? [filesSection("Songs", answer.files.map((file) => fileRow(file, true)))] : [];
    }

    function folderSections(answer) {
        const sections = [];
        if (answer.subfolders?.length) sections.push(filesSection("Folders", answer.subfolders.map(folderRow)));
        if (answer.recent?.length) sections.push(filesSection("Recently added", answer.recent.map((file) => fileRow(file, true))));
        if (answer.files?.length) {
            // A long list sorted by name gets a heading for each letter, and the letters down the right edge.
            const lettered = filesSort === "name" && answer.files.length > 40;
            const rows = [];
            let last = null;
            for (const file of answer.files) {
                const letter = letterOf(file.title);
                if (lettered && letter !== last) {
                    const head = document.createElement("div");
                    head.className = "letter-head";
                    head.dataset.letter = letter;
                    head.textContent = letter;
                    rows.push(head);
                    last = letter;
                }
                rows.push(fileRow(file, false));
            }
            sections.push(filesSection("Songs", rows, sortControl()));
        }
        return sections;
    }

    /** The first letter of a name without its accents, or # for a digit or a symbol. */
    function letterOf(name) {
        const first = name.normalize("NFD").replace(/[\u0300-\u036f]/g, "").charAt(0).toUpperCase();
        return first >= "A" && first <= "Z" ? first : "#";
    }

    /** Counts of five digits and more are grouped by a narrow no-break space. */
    const spaced = (count) => (count >= 10000 ? String(count).replace(/\B(?=(\d{3})+(?!\d))/g, "\u202f") : String(count));

    function fileRow(file, withFolder) {
        const row = document.createElement("button");
        row.className = "row song-row file-row";
        const texts = document.createElement("div");
        texts.className = "grow";
        const title = document.createElement("div");
        title.className = "song-title";
        title.textContent = file.title;
        texts.append(title);
        if (withFolder) {
            const folder = document.createElement("div");
            folder.className = "song-artist";
            folder.textContent = file.folder;
            texts.append(folder);
        }
        row.append(icon("music.note"), texts, openInButton({ kind: "song", id: file.id }));
        tagRow("files", file, row, () => playSong(file, row));
        return row;
    }

    function folderRow(folder) {
        const row = document.createElement("button");
        row.className = "row song-row file-row folder-row";
        const name = document.createElement("div");
        name.className = "grow song-title";
        name.textContent = folder.name;
        const chevron = document.createElement("span");
        chevron.className = "icon chevron";
        row.append(icon("folder"), name, pill(spaced(folder.count)), chevron);
        row.onclick = () => openFolder(folder.id);
        return row;
    }

    function sortControl() {
        const control = document.createElement("div");
        control.className = "sort";
        control.setAttribute("role", "group");
        control.setAttribute("aria-label", "Sort");
        for (const [value, label] of [["name", "Name"], ["added", "Added"]]) {
            const button = document.createElement("button");
            button.textContent = label;
            button.setAttribute("aria-pressed", String(filesSort === value));
            button.onclick = () => {
                if (filesSort === value) return;
                filesSort = value;
                try {
                    localStorage.setItem(SORT_KEY, value);
                } catch {}
                loadFiles(scrollY);
            };
            control.append(button);
        }
        return control;
    }

    /** The letters of the headings down the right edge. A touch on one, or a slide along them, scrolls to its songs. */
    function drawLetters() {
        const heads = [...$("files-list").querySelectorAll(".letter-head")];
        const strip = $("files-letters");
        strip.hidden = heads.length < 2;
        strip.replaceChildren(...heads.map((head) => {
            const letter = document.createElement("span");
            letter.textContent = head.dataset.letter;
            return letter;
        }));
    }

    function scrollToLetter(event) {
        const target = document.elementFromPoint(innerWidth - 12, event.clientY);
        const letter = target?.closest?.("#files-letters span")?.textContent;
        if (!letter) return;
        const head = $("files-list").querySelector(`.letter-head[data-letter="${CSS.escape(letter)}"]`);
        if (!head) return;
        // The heading stops under the bar with the search bar, which stays at the top.
        head.style.scrollMarginTop = `${$("files").querySelector(".files-top").offsetHeight}px`;
        head.scrollIntoView({ block: "start" });
    }

    $("files-letters").addEventListener("pointerdown", (event) => {
        event.preventDefault();
        $("files-letters").setPointerCapture(event.pointerId);
        scrollToLetter(event);
    });
    $("files-letters").addEventListener("pointermove", (event) => {
        if ($("files-letters").hasPointerCapture(event.pointerId)) scrollToLetter(event);
    });

    // MARK: Recording

    // The sensitivity of each kind, in the HUD's order, with its symbols. A double-tap puts a row back at the middle.
    const KINDS = [
        { name: "silence", label: "Silence", symbol: "speaker.slash.fill" },
        { name: "noise", label: "Noise", symbol: "aqi.medium" },
        { name: "speech", label: "Speech", symbol: "text.bubble.fill" },
    ];
    const KIND_TITLES = { music: "Music", speech: "Speech", noise: "Noise", silence: "Silence" };
    const STANDARD_SENSITIVITY = 0.5;
    const cssColor = (name) => getComputedStyle(document.documentElement).getPropertyValue(name).trim();

    /** The phone's name on the Mac's HUD. */
    function deviceName() {
        const agent = navigator.userAgent;
        if (/iPhone/.test(agent)) return "iPhone";
        if (/iPad/.test(agent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1)) return "iPad";
        if (/Android/.test(agent)) return "Android phone";
        return "Browser";
    }

    /** The phone's microphone, recorded on the Mac: the samples go there a quarter second at a time, each with the frame
     * that it starts at, so a request that is lost leaves a gap of silence instead of shifting what follows. Requests
     * that fail are sent again, and up to a minute waits for a Mac that doesn't answer. */
    const phoneMic = (() => {
        let context = null;
        let stream = null;
        let node = null;
        let id = null;
        let queued = [];
        let pending = [];
        let pendingFrames = 0;
        let framesQueued = 0;
        let sending = false;
        let active = false;
        let level = -100;
        let peakAt = 0;
        let ended = null;

        function take(samples) {
            if (!active || !context) return;
            let squares = 0;
            for (let i = 0; i < samples.length; i++) squares += samples[i] * samples[i];
            const db = 10 * Math.log10(Math.max(squares / samples.length, 1e-10));
            if (db >= level || performance.now() - peakAt > 120) {
                level = db;
                peakAt = performance.now();
            }
            pending.push(samples);
            pendingFrames += samples.length;
            if (pendingFrames >= context.sampleRate / 4) cut();
        }

        function cut() {
            if (!pendingFrames || !context) return;
            const data = new Int16Array(pendingFrames);
            let at = 0;
            for (const piece of pending) {
                for (let i = 0; i < piece.length; i++) data[at++] = Math.max(-32768, Math.min(32767, Math.round(piece[i] * 32767)));
            }
            queued.push({ at: framesQueued, data });
            framesQueued += pendingFrames;
            pending = [];
            pendingFrames = 0;
            const limit = context.sampleRate * 60;
            while (queued.length && framesQueued - queued[0].at > limit) queued.shift();
            send();
        }

        async function send() {
            if (sending || !id) return;
            sending = true;
            while (queued.length && id) {
                const chunk = queued[0];
                const mine = id;
                try {
                    const response = await fetch(`/api/mic/samples?id=${mine}&at=${chunk.at}`, {
                        method: "POST",
                        headers: { "Content-Type": "application/octet-stream" },
                        body: chunk.data.buffer,
                    });
                    if (response.status === 410) {
                        // The Mac stopped the recording: Stop or Cancel on the Mac, or it heard nothing for too long.
                        report("recording: the Mac stopped taking this phone's microphone", "info");
                        teardown();
                        ended?.();
                        break;
                    }
                    if (!response.ok) throw new Error(`answered ${response.status}`);
                    if (queued[0] === chunk) queued.shift();
                } catch (error) {
                    if (mine !== id) break;
                    await new Promise((resolve) => setTimeout(resolve, 500));
                }
            }
            sending = false;
        }

        function stopTracks() {
            for (const track of stream?.getTracks() ?? []) {
                track.onended = null;
                track.stop();
            }
            stream = null;
        }

        function teardown() {
            active = false;
            stopTracks();
            try {
                node?.disconnect();
            } catch {}
            node = null;
            context?.close().catch(() => {});
            context = null;
            id = null;
            queued = [];
            pending = [];
            pendingFrames = 0;
            level = -100;
            // The phone's sound plays as music again, not as a call.
            if (navigator.audioSession) navigator.audioSession.type = output === "phone" ? "playback" : "auto";
        }

        return {
            get active() {
                return active;
            },
            get level() {
                return level;
            },
            /** The phone's microphone starts, then the Mac's recording; the first samples wait for the Mac's answer. */
            async start(onEnd) {
                if (active) return;
                if (!window.isSecureContext || !navigator.mediaDevices?.getUserMedia) throw new Error("The phone's microphone needs HTTPS");
                ended = onEnd;
                if (navigator.audioSession) navigator.audioSession.type = "play-and-record";
                // Made in the tap, which iOS needs before it lets the audio run.
                context = new AudioContext();
                const resumed = context.resume().catch(() => {});
                try {
                    // Music needs the sound as it is: no echo removal, no noise removal and no automatic volume.
                    stream = await navigator.mediaDevices.getUserMedia({
                        audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false, channelCount: 1 },
                    });
                } catch (error) {
                    teardown();
                    throw new Error(error.name === "NotAllowedError" ? "Microphone not allowed on this phone" : error.message);
                }
                await resumed;
                const source = context.createMediaStreamSource(stream);
                const silent = context.createGain();
                silent.gain.value = 0;
                silent.connect(context.destination);
                if (context.audioWorklet) {
                    await context.audioWorklet.addModule("/web/mic-worklet.js");
                    node = new AudioWorkletNode(context, "muskey-mic", { numberOfInputs: 1, numberOfOutputs: 1, outputChannelCount: [1] });
                    node.port.onmessage = (event) => take(event.data);
                } else {
                    node = context.createScriptProcessor(4096, 1, 1);
                    node.onaudioprocess = (event) => take(new Float32Array(event.inputBuffer.getChannelData(0)));
                }
                source.connect(node);
                node.connect(silent);
                queued = [];
                pending = [];
                pendingFrames = 0;
                framesQueued = 0;
                active = true;
                for (const track of stream.getAudioTracks()) {
                    // iOS ends the microphone when another app takes it, like a call.
                    track.onended = () => {
                        if (!active) return;
                        report("recording: the phone's microphone ended", "info");
                        stop();
                    };
                }
                try {
                    const answer = await api("/api/mic", { action: "start", source: "phone", rate: context.sampleRate, device: deviceName() });
                    if (!active) return;
                    id = answer?.id ?? null;
                } catch (error) {
                    teardown();
                    throw error;
                }
                report(`recording: this phone's microphone records at ${context.sampleRate} Hz`, "info");
                send();
            },
            /** What was heard reaches the Mac, then the Mac writes the song file. */
            async stop() {
                if (!context) return api("/api/mic", { action: "stop" });
                cut();
                active = false;
                stopTracks();
                const deadline = performance.now() + 6000;
                while (queued.length && id && performance.now() < deadline) {
                    send();
                    await new Promise((resolve) => setTimeout(resolve, 100));
                }
                teardown();
                return api("/api/mic", { action: "stop" });
            },
            cancel() {
                teardown();
                return api("/api/mic", { action: "cancel" });
            },
            /** The audio stopped while the page was hidden: it runs again, or the recording keeps what came. */
            wake() {
                if (!active || !context) return;
                if (context.state !== "running") context.resume().catch(() => {});
                if (stream && stream.getAudioTracks().every((track) => track.readyState === "ended")) stop();
            },
        };
        function stop() {
            phoneMicStop();
        }
    })();
    document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") phoneMic.wake(); });

    let recordOpen = false;
    /** When the recording ended, while the view waits for the Mac to play it. */
    let recordEnded = 0;
    /** Stop or Cancel was pressed on this phone, which shows Finishing until the Mac answers. */
    let recordStopping = false;
    let recordCancelled = false;
    let recordPoll = null;
    /** The paused state that this phone asked for, until the Mac's state shows it. */
    let recordPausing = null;

    function openRecord() {
        if (open) {
            open = false;
            closeSheet();
            setDock(0, false);
        }
        recordOpen = true;
        recordEnded = 0;
        show("record");
        if (history.state?.record !== true) {
            if (history.state?.song === true) history.replaceState({ record: true }, "");
            else history.pushState({ record: true }, "");
        }
        drawRecord();
        pollRecord();
    }

    /** The view closes and the recording goes on, shown on the Now playing row. */
    function leaveRecord() {
        recordOpen = false;
        recordStopping = false;
        recordCancelled = false;
        show("home");
        loadSongs();
    }

    /** While a recording shows or this phone records, the state is asked for every 400 ms. */
    function pollRecord() {
        clearTimeout(recordPoll);
        if (!recordOpen && !phoneMic.active) return;
        recordPoll = setTimeout(async () => {
            if (document.visibilityState === "visible") await refreshState().catch(() => {});
            pollRecord();
        }, 400);
    }

    function recordFailed(message) {
        const line = recordOpen ? $("rec-error") : $("record-error");
        line.textContent = message;
        line.hidden = false;
    }

    async function startRecording(source) {
        $("record-error").hidden = true;
        $("rec-error").hidden = true;
        if (state?.mic) return openRecord();
        const row = $(source === "phone" ? "record-phone" : "record-mac");
        row.disabled = true;
        try {
            if (source === "phone") {
                // The phone's own speaker would be recorded too.
                if (output === "phone") player.hold();
                await phoneMic.start(() => refreshState());
            } else {
                await api("/api/mic", { action: "start", source: "mac" });
            }
            recordStopping = false;
            recordCancelled = false;
            await refreshState().catch(() => {});
            openRecord();
        } catch (error) {
            recordFailed(error.message);
        } finally {
            row.disabled = false;
            drawRecordRows();
        }
    }

    async function phoneMicStop() {
        recordStopping = true;
        drawRecord();
        try {
            await phoneMic.stop();
        } catch (error) {
            recordStopping = false;
            recordFailed(error.message);
        }
        refreshState();
    }

    async function stopRecording() {
        if (phoneMic.active) return phoneMicStop();
        recordStopping = true;
        drawRecord();
        try {
            await api("/api/mic", { action: "stop" });
        } catch (error) {
            recordStopping = false;
            recordFailed(error.message);
        }
        refreshState();
    }

    async function pauseRecording() {
        const pause = !(recordPausing ?? Boolean(state?.mic?.paused));
        recordPausing = pause;
        drawRecord();
        try {
            await api("/api/mic", { action: pause ? "pause" : "resume" });
            await refreshState().catch(() => {});
        } catch (error) {
            recordFailed(error.message);
        }
        recordPausing = null;
        drawRecord();
    }

    async function cancelRecording() {
        recordStopping = true;
        recordCancelled = true;
        drawRecord();
        try {
            await (phoneMic.active ? phoneMic.cancel() : api("/api/mic", { action: "cancel" }));
        } catch (error) {
            recordStopping = false;
            recordCancelled = false;
            recordFailed(error.message);
        }
        refreshState();
    }

    /** The phone's microphone needs a secure page: over plain HTTP, the row says where it works. */
    function drawRecordRows() {
        const secure = window.isSecureContext && Boolean(navigator.mediaDevices?.getUserMedia);
        $("record-phone").disabled = !secure;
        $("record-phone-hint").hidden = secure;
    }

    const recordClock = (s) => {
        const whole = Math.floor(s);
        return whole >= 3600 ? `${Math.floor(whole / 3600)}:${String(Math.floor(whole / 60) % 60).padStart(2, "0")}:${String(whole % 60).padStart(2, "0")}` : clock(whole);
    };

    function drawRecord() {
        if (!recordOpen) return;
        const mic = state?.mic;
        const finishing = Boolean(mic?.finishing) || recordStopping || !mic;
        $("rec-stop").hidden = finishing || false;
        $("rec-cancel").hidden = finishing || Boolean(mic?.failed);
        $("rec-pause").hidden = finishing || Boolean(mic?.failed);
        $("rec-finishing").hidden = !finishing;
        if (!mic) {
            // The recording ended: it plays on the Mac once its song file is written, and the song view shows it.
            if (!recordEnded) recordEnded = performance.now();
            if (!recordCancelled && state?.recording && state.title) {
                recordOpen = false;
                recordStopping = false;
                recordEnded = 0;
                history.replaceState({ song: true }, "");
                return openSong();
            }
            if (recordCancelled || performance.now() - recordEnded > 8000) {
                recordEnded = 0;
                if (history.state?.record === true) history.back();
                else leaveRecord();
            }
            $("rec-orb").classList.add("done");
            return;
        }
        recordEnded = 0;
        // A Pause or Resume that was just tapped shows at once, before the Mac's state says so.
        const paused = recordPausing ?? Boolean(mic.paused);
        $("rec-time").textContent = recordClock(mic.seconds);
        $("rec-time").parentElement.classList.toggle("paused", paused);
        $("rec-pause-label").textContent = paused ? "Resume" : "Pause";
        $("rec-pause-icon").style.setProperty("--symbol", `url(/api/symbol/${paused ? "record.circle" : "pause.fill"})`);
        $("rec-orb").classList.toggle("paused", paused);
        const heard = $("rec-heard");
        heard.textContent = mic.failed ? "No input" : paused ? "Paused" : KIND_TITLES[mic.heard] ?? "Waiting";
        heard.className = `pill${mic.heard && !paused ? ` kind-${mic.heard}` : ""}`;
        const key = parseKey(mic.key);
        const keyLine = $("rec-key");
        keyLine.replaceChildren();
        if (key) keyLine.append(keyName(key));
        else keyLine.textContent = mic.heardMusic ? "Finding the key" : "Waiting for music";
        keyLine.className = `rec-key${key ? " found" : ""}${key && !mic.heardMusic ? " faint" : ""}`;
        const device = $("rec-device");
        device.className = `rec-device${mic.failed || mic.tried ? " failed" : ""}`;
        device.textContent = mic.failed ? "No microphone input" : mic.tried ? `${mic.tried} unavailable → ${mic.device}` : mic.device;
        drawLevel(paused ? -100 : phoneMic.active ? phoneMic.level : mic.level, !paused && mic.heard === "music");
        drawParts($("rec-strip"), mic.parts, true);
        drawSense(recordRows, mic.sensitivity, mic.marks, mic.heard);
    }

    /** The orb glows and the meter fills with the level, from −60 dBFS to 0. */
    function drawLevel(db, music) {
        const glow = Math.min(1, Math.max(0, (db + 50) / 50));
        $("rec-orb").classList.remove("done");
        $("rec-orb").classList.toggle("music", music);
        $("rec-orb").style.setProperty("--glow", glow.toFixed(3));
        const meter = $("rec-level");
        const fill = Math.min(1, Math.max(0, (db + 60) / 60));
        meter.style.width = `${(fill * 100).toFixed(1)}%`;
        meter.classList.toggle("loud", db > -3);
    }

    /** The parts of a recording: bars of its level, each in the colour of its kind, strong where the music is used for
     * the key. A strip that records keeps its scale and doubles it as the recording grows, so its bars stay put. */
    function drawParts(canvas, parts, live) {
        const box = canvas.getBoundingClientRect();
        if (!box.width || !parts) return;
        const ratio = devicePixelRatio || 1;
        if (canvas.width !== Math.round(box.width * ratio) || canvas.height !== Math.round(box.height * ratio)) {
            canvas.width = Math.round(box.width * ratio);
            canvas.height = Math.round(box.height * ratio);
        }
        const context = canvas.getContext("2d");
        context.setTransform(ratio, 0, 0, ratio, 0, 0);
        context.clearRect(0, 0, box.width, box.height);
        let span = parts.duration || 1;
        if (live) {
            span = 30;
            while (span < parts.duration) span *= 2;
        }
        const colors = Object.fromEntries(Object.keys(KIND_TITLES).map((kind) => [kind, cssColor(`--kind-${kind}`)]));
        const ink = cssColor("--ink");
        const xOf = (time) => (time / span) * box.width;
        if (!live) {
            // The line under the waveform: each part in its colour, the music used for the key solid.
            for (const [start, end, kind, used] of parts.pieces) {
                context.globalAlpha = used ? 1 : 0.4;
                context.fillStyle = used ? colors.music : colors[kind];
                const x = xOf(start), width = Math.max(1, xOf(end) - x - 1);
                context.beginPath();
                context.roundRect(x, 3, width, box.height - 6, 3);
                context.fill();
            }
            context.globalAlpha = 1;
            return;
        }
        const levels = bytes(parts.levels || "");
        const cell = 0.25;
        const step = 3;
        let piece = 0;
        for (let x = 0; x < xOf(parts.duration); x += step) {
            const from = (x / box.width) * span, to = ((x + step) / box.width) * span;
            let loudest = 0;
            for (let i = Math.floor(from / cell); i < Math.min(levels.length, Math.ceil(to / cell)); i++) loudest = Math.max(loudest, levels[i]);
            while (piece < parts.pieces.length - 1 && parts.pieces[piece][1] <= from) piece++;
            const [, , kind, used] = parts.pieces[piece] ?? [0, 0, "silence", 0];
            const height = Math.max(2, ((loudest / 255) ** 1.4) * (box.height - 12));
            // The newest quarter seconds wait for the next window of the Mac's classifier, which a pause holds back.
            const waiting = parts.scored !== undefined && from >= parts.scored && kind !== "silence";
            context.globalAlpha = used ? 1 : waiting ? 0.3 : 0.55;
            context.fillStyle = used ? colors.music : waiting ? ink : colors[kind];
            context.beginPath();
            context.roundRect(x, (box.height - height) / 2, step - 1, height, 1);
            context.fill();
        }
        context.globalAlpha = 1;
    }

    /** Three rows that set how readily each kind is heard. A row that was moved keeps its value for a moment, so the
     * answers to the requests sent while it moved don't make it jump back. */
    function senseRows(container) {
        container.replaceChildren();
        const rows = {};
        for (const kind of KINDS) {
            const row = document.createElement("div");
            row.className = "sense";
            row.style.setProperty("--kind", `var(--kind-${kind.name})`);
            row.innerHTML = `<span class="icon" style="--symbol: ${symbol(kind.symbol)}"></span><span class="sense-name">${kind.label}</span><div class="sense-track" role="slider" tabindex="0" aria-label="${kind.label}" aria-valuemin="0" aria-valuemax="100"><span class="sense-fill"></span><span class="sense-mark" hidden></span><span class="sense-thumb"></span></div>`;
            const track = row.querySelector(".sense-track");
            const entry = { row, track, value: STANDARD_SENSITIVITY, heldUntil: 0, sentAt: 0, timer: null };
            const valueAt = (x) => {
                const area = track.getBoundingClientRect();
                return Math.min(1, Math.max(0, (x - area.left) / area.width));
            };
            const set = (value, final) => {
                entry.value = Math.round(value * 100) / 100;
                entry.heldUntil = performance.now() + 1500;
                placeSense(entry);
                clearTimeout(entry.timer);
                const go = () => {
                    entry.sentAt = performance.now();
                    api("/api/mic", { action: "sensitivity", [kind.name]: entry.value }).then(() => refreshState()).catch((error) => recordFailed(error.message));
                };
                if (final || performance.now() - entry.sentAt > 150) go();
                else entry.timer = setTimeout(go, 150);
            };
            let lastTap = { at: 0, x: 0 };
            track.addEventListener("pointerdown", (event) => {
                event.preventDefault();
                const now = performance.now();
                // A second tap where the first one landed; a tap that starts a drag elsewhere moves the row.
                if (now - lastTap.at < 320 && Math.abs(event.clientX - lastTap.x) < 24) {
                    lastTap = { at: 0, x: 0 };
                    return set(STANDARD_SENSITIVITY, true);
                }
                lastTap = { at: now, x: event.clientX };
                set(valueAt(event.clientX));
                const move = (moved) => {
                    if (moved.pointerId === event.pointerId) set(valueAt(moved.clientX));
                };
                const up = (lifted) => {
                    if (lifted.pointerId !== event.pointerId) return;
                    removeEventListener("pointermove", move);
                    removeEventListener("pointerup", up);
                    removeEventListener("pointercancel", up);
                    set(entry.value, true);
                };
                addEventListener("pointermove", move);
                addEventListener("pointerup", up);
                addEventListener("pointercancel", up);
            });
            track.addEventListener("keydown", (event) => {
                const by = { ArrowLeft: -0.05, ArrowDown: -0.05, ArrowRight: 0.05, ArrowUp: 0.05 }[event.key];
                if (by === undefined) return;
                event.preventDefault();
                set(Math.min(1, Math.max(0, entry.value + by)), true);
            });
            rows[kind.name] = entry;
            container.append(row);
        }
        return rows;
    }

    function placeSense(entry) {
        const percent = `${(entry.value * 100).toFixed(1)}%`;
        entry.row.querySelector(".sense-fill").style.width = percent;
        entry.row.querySelector(".sense-thumb").style.left = percent;
        entry.track.setAttribute("aria-valuenow", String(Math.round(entry.value * 100)));
    }

    function drawSense(rows, sensitivity, marks, heard) {
        for (const kind of KINDS) {
            const entry = rows[kind.name];
            if (sensitivity && performance.now() > entry.heldUntil) entry.value = sensitivity[kind.name];
            placeSense(entry);
            const mark = entry.row.querySelector(".sense-mark");
            const at = marks?.[kind.name];
            mark.hidden = at === undefined;
            if (at !== undefined) mark.style.left = `${(at * 100).toFixed(1)}%`;
            entry.row.classList.toggle("lit", heard === kind.name);
        }
    }

    /** The Open in button of the song, which only a song with a title has. */
    function drawOpenInSong() {
        $("open-in-song").hidden = !state?.title;
    }

    const recordRows = senseRows($("rec-sensitivity"));
    const songRows = senseRows($("song-sensitivity"));

    /** A recording that plays: its parts under the waveform, where a tap adds a part to the key or leaves it out, and
     * its sensitivity in the dock. */
    function drawRecordingSong() {
        const recording = state?.recording;
        $("parts-line").hidden = !recording;
        $("recording-section").hidden = !recording;
        if (!recording) return;
        drawParts($("parts-line"), recording.parts, false);
        drawSense(songRows, recording.sensitivity, null, null);
    }

    $("parts-line").addEventListener("click", (event) => {
        const parts = state?.recording?.parts;
        if (!parts?.duration) return;
        const box = $("parts-line").getBoundingClientRect();
        const at = Math.min(parts.duration - 0.01, Math.max(0, ((event.clientX - box.left) / box.width) * parts.duration));
        api("/api/mic", { action: "toggle", at }).then(() => refreshState()).catch(() => {});
    });
    $("record-mac").onclick = () => startRecording("mac");
    $("record-phone").onclick = () => startRecording("phone");
    $("rec-pause").onclick = pauseRecording;
    $("rec-stop").onclick = stopRecording;
    $("rec-cancel").onclick = cancelRecording;
    $("record-close").onclick = () => history.back();
    drawRecordRows();

    // MARK: Wiring

    // Opening the song that the Mac plays moves it to the phone, like a new one. A paused song moves on Play.
    $("now").onclick = () => {
        if (state?.mic) return openRecord();
        if (state?.playing) preferPhone();
        openSong();
    };
    $("close").onclick = () => (sheet ? closeSheet() : history.back());
    addEventListener("popstate", () => {
        if (recordOpen && history.state?.record !== true) return leaveRecord();
        if (open && history.state?.song !== true) closeSong();
        else if (!open && history.state?.files !== true && !$("files").hidden) {
            show("home");
            loadSongs();
        } else if (!open && history.state?.files === true && (history.state.dir ?? null) !== filesDir) {
            // Back from a folder to the one that holds it, at the place in the list that it was left at.
            filesDir = history.state.dir ?? null;
            $("files-search").value = "";
            loadFiles(history.state.scroll ?? 0);
        }
    });
    $("files-close").onclick = () => history.back();
    $("wide-step").addEventListener("click", (event) => {
        const button = event.target.closest("button[data-step]");
        if (button) setSpeed(speed + Number(button.dataset.step) / 100);
    });
    tempoSlider();
    dockHandle();
    ringGestures();
    keyRowGestures();
    $("speed-reset").onclick = () => setSpeed(1);
    // The Mac applies the kept key, tempo and instruments to every song that starts after this one.
    for (const [id, name] of KEEPS) {
        $(id).onclick = () => {
            keeps = { ...keeps, [name]: !keeps[name] };
            drawKeeps();
            live({ [name]: keeps[name] });
        };
    }
    // Every instrument plays again, at 100%.
    $("play-all").onclick = () => {
        for (const s of shownStems()) {
            if (Math.abs(volumeOf(s.name) - 1) < 0.001) continue;
            volumes[s.name] = 1;
            sendVolume(s.name);
        }
        setStems(new Set());
    };
    $("transcribe").onclick = transcribe;
    $("transcribe-pill").onclick = () => {
        transcribePill = false;
        drawTranscribePill();
    };
    $("link-form").onsubmit = playLink;
    // Return in the link field plays the link, as in a single-line field.
    $("link").addEventListener("keydown", (event) => {
        if (event.key !== "Enter") return;
        event.preventDefault();
        $("link-form").requestSubmit();
    });
    $("link").oninput = () => {
        clearFailures();
        $("link-play").disabled = !$("link").value.trim();
        readLinkSoon();
    };
    // While a link that shows its songs is edited, a tap outside the field only ends the editing, so the tap that puts
    // the keyboard away never plays or downloads the song under it. A field left empty gets its link back.
    let linkBeforeEdit = null;
    let linkLeftAt = 0;
    $("link").addEventListener("focus", () => {
        linkBeforeEdit = !$("link-details").hidden && $("link").value.trim() ? $("link").value : null;
    });
    $("link").addEventListener("blur", () => {
        if (linkBeforeEdit == null) return;
        linkLeftAt = performance.now();
        if (!$("link").value.trim()) {
            $("link").value = linkBeforeEdit;
            $("link").dispatchEvent(new Event("input"));
        }
        linkBeforeEdit = null;
    });
    document.addEventListener(
        "click",
        (event) => {
            if (performance.now() - linkLeftAt > 400 || event.target.closest?.("#link-form")) return;
            event.preventDefault();
            event.stopPropagation();
        },
        true
    );
    $("link-play").disabled = true;
    $("upload").onclick = chooseFile;
    $("upload-file").onchange = () => {
        const file = $("upload-file").files[0];
        if (!file) return;
        preferPhone();
        sendFile(file);
    };
    $("mac-files").onclick = openFiles;
    $("install-button").onclick = async () => {
        // Without the browser's dialog, the steps of Chrome's menu take the button's place.
        if (!installPrompt) {
            installSteps = true;
            return drawInstall();
        }
        // The event works once: a second prompt() on it throws.
        const prompt = installPrompt;
        installPrompt = null;
        try {
            await prompt.prompt();
            const { outcome } = await prompt.userChoice;
            report(`install: ${outcome}`, "info");
            if (outcome === "accepted") return hideInstall();
        } catch (error) {
            report(`install: ${error.message}`);
            installSteps = true;
        }
        drawInstall();
    };
    $("install-hide").onclick = hideInstall;
    $("files-search").oninput = () => {
        clearTimeout(filesTimer);
        filesTimer = setTimeout(loadFiles, 200);
    };
    $("out-mac").onclick = () => {
        showOutputMenu(false);
        pickOutput("mac");
    };
    $("out-phone").onclick = () => {
        showOutputMenu(false);
        $("output-button").classList.remove("failed");
        pickOutput("phone");
    };
    $("output-button").onclick = (event) => {
        event.stopPropagation();
        showOutputMenu($("output-menu").hidden);
    };
    document.addEventListener("pointerdown", (event) => {
        if (!$("output-menu").hidden && !event.target.closest("#output-menu, #output-button")) showOutputMenu(false);
    });
    loopButton();
    stepButton("mac-back", -1);
    stepButton("mac-forward", 1);
    $("save").onclick = save;
    recordButton();
    for (const id of ["names", "bar-names"]) slideSideways($(id));
    onPress($("mac-play"), () => {
        if (!state) return;
        if (stopStartingOver(true)) return;
        if (!state.playing) preferPhone();
        setPlaying(!state.playing);
    });
    // The playhead moves on every frame while the song view shows; the bars draw again only when one changes colour.
    // The frames stop with the song view, so that Home doesn't keep the phone drawing.
    let framing = false;
    function startFrames() {
        if (framing) return;
        framing = true;
        const frame = () => {
            if (!open) {
                framing = false;
                return;
            }
            if (document.visibilityState === "visible") tick();
            requestAnimationFrame(frame);
        };
        requestAnimationFrame(frame);
    }
    setInterval(() => { if (open && document.visibilityState === "visible") drawTransport(); }, 500);
    // The record stays above the closed dock, whose height changes with the waveforms of the instruments.
    new ResizeObserver(() => {
        measureDock();
        drawTranscribeArt();
    }).observe($("dock"));
    $("song").addEventListener("transitionend", (event) => {
        if (event.target === $("song") && event.propertyName === "--open") measureDock();
    });

    // The song view's symbols are fetched while the home view shows, so that its icons are there when a song opens.
    for (const name of [...ALL_STEMS.map((s) => s.symbol), "chevron.down", "wand.and.sparkles", "arrow.uturn.backward", "arrow.clockwise", "chevron.left", "chevron.right", "play.fill", "pause.fill", "macbook", "iphone", "music.note", "minus", "plus", "gobackward.5", "goforward.5", "repeat", "shuffle", "checkmark", "exclamationmark.triangle.fill", "square.and.arrow.up", "arrow.counterclockwise", "mic.fill", "stop.fill", "trash", ...KINDS.map((k) => k.symbol)]) {
        new Image().src = `/api/symbol/${name}`;
    }

    // A reload keeps the history entry of the view that was open, and the page always starts on the home view.
    if (history.state !== null) history.replaceState(null, "");
    loadSongs();
    refreshState();
    // A locked phone that plays the Mac's sound keeps asking too, so that its lock screen shows the next song.
    setInterval(() => { if ((document.visibilityState === "visible" || output === "phone") && !stateWaiting) refreshState(); }, 1500);
    document.addEventListener("visibilitychange", () => {
        if (document.visibilityState !== "visible") return;
        refreshState();
        // Songs played on the Mac while the page was away show in Recents when it comes back.
        if (!$("home").hidden) loadSongs();
    });
})();

/**
 * Downloads on the home view: the songs that the Mac's link hotkey and Add Album downloaded, which wait in the
 * library's Downloads tab until Keep. Each row has the Title, Artist and Album to fix, with Keep and ✕, and Keep All
 * in the heading keeps every one. Return in a field keeps its song, and the section hides while nothing waits.
 */
(() => {
    const home = document.getElementById("home");
    if (!home) return;
    const section = document.createElement("section");
    section.className = "section downloads-section";
    section.hidden = true;
    section.innerHTML = `<div class="label"><span>Downloads</span><span class="label-side"><button class="analyze" id="downloads-keep-all" aria-label="Keep every download">Keep All</button></span></div>
        <div class="card" id="downloads-list"></div>
        <div class="error-line" id="downloads-error" hidden></div>`;
    // Above Recent songs, the last section of the home view.
    const recent = document.getElementById("songs")?.closest(".section");
    if (recent) recent.before(section); else home.append(section);
    const list = section.querySelector("#downloads-list");
    const error = section.querySelector("#downloads-error");
    const keepAll = section.querySelector("#downloads-keep-all");
    let items = [];
    let busy = false;
    /** Fields typed into, kept while the list is read again. */
    const typed = new Map();

    async function call(path, body) {
        const response = await fetch(path, body === undefined ? { cache: "no-store" } : {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(body),
        });
        if (!response.ok) throw new Error((await response.text().catch(() => "")).trim() || `The Mac answered ${response.status}`);
        return response.json();
    }

    function showError(text) {
        error.textContent = text || "";
        error.hidden = !text;
    }

    function field(item, name, placeholder) {
        const input = document.createElement("input");
        input.className = "field download-field";
        input.dataset.field = name;
        input.placeholder = placeholder;
        input.setAttribute("aria-label", placeholder);
        input.autocomplete = "off";
        input.spellcheck = false;
        if (name === "artist") input.dataset.complete = "artists";
        input.value = typed.get(item.id)?.[name] ?? item[name] ?? "";
        input.addEventListener("input", () => {
            const values = typed.get(item.id) || {};
            values[name] = input.value;
            typed.set(item.id, values);
        });
        input.addEventListener("keydown", (event) => {
            if (event.key === "Enter") {
                event.preventDefault();
                keep([item.id]);
            }
        });
        return input;
    }

    function render() {
        section.hidden = items.length === 0;
        keepAll.hidden = items.length < 2;
        // A row that is being typed in keeps its fields.
        const focused = document.activeElement?.closest?.(".download-row")?.dataset.id;
        if (focused && items.some((item) => item.id === focused) && list.querySelector(`[data-id="${focused}"]`)) return;
        list.replaceChildren(...items.map((item) => {
            const row = document.createElement("div");
            row.className = "row download-row";
            row.dataset.id = item.id;
            const fields = document.createElement("div");
            fields.className = "download-fields";
            fields.append(field(item, "title", "Title"), field(item, "artist", "Artist"), field(item, "album", "Album"));
            const side = document.createElement("div");
            side.className = "download-side";
            if (item.source) {
                const source = document.createElement("span");
                source.className = "download-source";
                source.textContent = item.source;
                side.append(source);
            }
            const keepButton = document.createElement("button");
            keepButton.className = "analyze";
            keepButton.textContent = "Keep";
            keepButton.setAttribute("aria-label", "Keep in the library");
            keepButton.addEventListener("click", () => keep([item.id]));
            const remove = document.createElement("button");
            remove.className = "download-remove";
            remove.textContent = "✕";
            remove.setAttribute("aria-label", "Remove download");
            remove.addEventListener("click", () => removeDownload(item.id));
            side.append(keepButton, remove);
            row.append(fields, side);
            return row;
        }));
    }

    async function load() {
        if (busy) return;
        try {
            items = await call("/api/downloads");
            for (const id of [...typed.keys()]) if (!items.some((item) => item.id === id)) typed.delete(id);
            render();
        } catch {
            // The home view's other sections say when the Mac doesn't answer.
        }
    }

    async function keep(ids) {
        if (busy || ids.length === 0) return;
        busy = true;
        showError("");
        const values = {};
        for (const id of ids) if (typed.has(id)) values[id] = typed.get(id);
        for (const id of ids) list.querySelector(`[data-id="${id}"]`)?.classList.add("keeping");
        try {
            const result = await call("/api/downloads/keep", { ids, values });
            if (result.failed?.length) showError(result.failed[0].error);
            for (const kept of result.kept || []) typed.delete(kept.id);
        } catch (failure) {
            showError(failure.message);
        } finally {
            busy = false;
            load();
        }
    }

    async function removeDownload(id) {
        if (busy) return;
        busy = true;
        try {
            await call("/api/downloads/remove", { ids: [id] });
            typed.delete(id);
        } catch (failure) {
            showError(failure.message);
        } finally {
            busy = false;
            load();
        }
    }

    keepAll.addEventListener("click", () => keep(items.map((item) => item.id)));
    load();
    // New downloads show while the home view does.
    setInterval(() => { if (document.visibilityState === "visible" && !home.hidden) load(); }, 4000);
    document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") load(); });
})();
