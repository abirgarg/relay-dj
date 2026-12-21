"use strict";
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const curves = ["sCurve", "easeIn", "easeOut", "exp", "log", "linear"];
    const grid = at => Number.isFinite(at) && Number.isInteger(at * 4) && Math.abs(at) <= 4096;
    const valid = (at, deck, lane, beats, curve) => grid(at) && grid(beats) && beats >= 1 && beats <= 256 && grid(at + beats + 0.5) &&
        ["in", "out"].includes(deck) && (lane === "volume" || (lane === "gain" && deck === "in")) && curves.includes(curve);
    const step = (beat, action, deck, arg, label) => ({ beat, do: action, deck, arg, label });

    // A check costs one read after the last tick. Do not hold the runner during the ride.
    function ride(action, at, deck, arg, label) {
        return [step(at, action, deck, arg, label),
            step(at + arg.beats + 0.5, "fader.check", deck, { lane: arg.lane }, label)];
    }
    function ramp({ at, deck = "in", lane = "volume", to, beats = 4, curve = "sCurve" } = {}) {
        if (!valid(at, deck, lane, beats, curve) || !Number.isFinite(to) ||
            (lane === "volume" ? to < (deck === "out" ? 0.8 : 0.65) || to > 1 : to < 0.35 || to > 0.6)) return [];
        return ride("fader.ramp", at, deck, { lane, to, beats, curve },
            lane === "gain" ? "Trim gain" : deck === "in" ? "Set incoming level" : "Ease outgoing level");
    }
    function restore({ at, deck = "in", lane = "volume", beats = 4, curve = "sCurve" } = {}) {
        if (!valid(at, deck, lane, beats, curve)) return [];
        return ride("fader.restore", at, deck, { lane, beats, curve },
            lane === "gain" ? "Return gain" : "Open channel");
    }
    function matchGain({ at, beats = 4 } = {}) {
        if (!valid(at, "in", "gain", beats, "sCurve")) return [];
        return ride("fader.matchGain", at, "in", { lane: "gain", beats, curve: "sCurve" }, "Match gain");
    }

    // Compare the pitch classes of the relative majors, including Camelot labels.
    function parseKey(raw) {
        if (typeof raw !== "string") return null;
        const name = raw.trim().toLowerCase().replace(/♯|sharp/g, "#").replace(/♭|flat/g, "b");
        const wheel = /^(0?[1-9]|1[0-2])\s*([ab])$/.exec(name);
        if (wheel) return { pc: (+wheel[1] * 7 + 4) % 12, minor: wheel[2] === "a" };
        const note = /^([a-g])\s*([b#]?)\s*(major|maj|minor|min|m)?$/.exec(name);
        if (!note) return null;
        const minor = ["m", "min", "minor"].includes(note[3]);
        const root = { c: 0, d: 2, e: 4, f: 5, g: 7, a: 9, b: 11 }[note[1]];
        return { pc: (root + (minor ? 3 : 0) + (note[2] === "#" ? 1 : note[2] ? -1 : 0) + 12) % 12, minor };
    }
    function tune({ at, caps = {}, key, nextKey } = {}) {
        if (!grid(at) || !caps || caps.keyRestoreSafe !== true || caps.keyShift !== true) return [];
        const out = parseKey(key), incoming = parseKey(nextKey);
        if (!out || !incoming) return [];
        const delta = (out.pc - incoming.pc + 12) % 12;
        if (delta !== 1 && delta !== 11) return [];
        const match = caps.keyMatch === true && out.minor === incoming.minor;
        return [step(at, match ? "key.match" : "key.shift", "in",
            { semitones: delta === 1 ? 1 : -1 }, match ? "Match key" : "Shift one semitone")];
    }
    // Begin two bars before play. Keep the incoming channel completely masked.
    function prepare({ at = -8, caps = {}, key, nextKey } = {}) {
        if (!grid(at) || !caps) return [];
        const steps = tune({ at, caps, key, nextKey });
        if (caps.gain === true) steps.push(...matchGain({ at: at + 2, beats: 3 }));
        return steps;
    }
    function blend({ at = -32, beats = 32, caps = {}, key, nextKey, level = 0.75 } = {}) {
        if (!caps || !grid(at - 8) || !grid(at + beats) || at % 4 || !grid(beats) || beats < 32 || beats > 256 || beats % 32 ||
            !Number.isFinite(level) || level < 0.65 || level > 0.95) return [];
        const steps = prepare({ at: at - 8, caps, key, nextKey });
        const exit = at + beats * 0.75;
        if (caps.volume === true) {
            steps.push(...ramp({ at: at - 5, to: level, beats: 3 }));
            steps.push(...restore({ at: at + 1, beats: beats / 2 - 1, curve: "easeOut" }));
            steps.push(...ramp({ at: exit, deck: "out", to: 0.85, beats: beats / 4 - 1, curve: "easeIn" }));
        }
        // Return gain and key only once the deck is masked and paused.
        return steps.sort((a, b) => a.beat - b.beat);
    }

    const api = { ramp, restore, matchGain, tune, prepare, blend };
    T.faders = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
