"use strict";
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});

    // Optional outgoing accents. The underlying move must stand on its own.
    // Slots are deliberately absent. Only the current deck can resolve one.
    const effects = {
        gate:   { cap: "songFXGate",   label: "Gate chops",   before: 4, end: -0.5, wet: 0.35, rate: 0.5 },
        echo:   { cap: "songFXEcho",   label: "Echo tail",    before: 2, end: 1,    wet: 0.25, rate: 1 },
        reverb: { cap: "songFXReverb", label: "Reverb wash",  before: 8, end: -0.5, wet: 0.3 }
    };
    function accent(effect, { at = 0, caps, wet = effects[effect].wet } = {}) {
        const spec = effects[effect];
        if (!Number.isSafeInteger(at * 4) || typeof at !== "number" || Math.abs(at) > 4080)
            throw new RangeError("Place the accent on a quarter beat");
        if (typeof wet !== "number" || !Number.isInteger(wet * 20) || wet < 0.15 || wet > spec.wet)
            throw new RangeError("Use a restrained wet level in 5% steps");
        if (!caps || caps[spec.cap] !== true || caps.fx === false) return [];
        const steps = [];
        const start = at - spec.before, end = at + spec.end;
        function add(beat, verb, arg, label) {
            steps.push({ beat, do: "fxtab." + verb, deck: "out", arg: { effect, ...arg }, label });
        }
        function sweep(beat, parameter, to, beats, curve, label) {
            add(beat, "ramp", { parameter, to, beats, curve }, label);
        }
        add(start - 4, "prepare", spec.rate ? { rate: spec.rate } : {}, "Prepare " + effect);
        add(start, "on", {}, spec.label);
        if (effect === "gate") {
            sweep(start, "wetDry", wet, 2, "easeIn", "Bring in the chops");
            sweep(start, "parameter", 0.45, 2, "sCurve", "Shape the gate");
        } else if (effect === "echo") {
            sweep(start, "wetDry", wet, 0.75, "easeOut", "Catch the last hit");
            sweep(start, "parameter", 0.35, 1, "sCurve", "Let the echo ring");
        } else {
            sweep(start, "wetDry", wet, 4, "sCurve", "Open the space");
            sweep(start, "parameter", 0.5, 4, "easeIn", "Extend the wash");
        }
        const release = effect === "reverb" ? 2.5 : 1;
        sweep(end - release - 0.25, "wetDry", 0, release, "easeOut", "Return to dry");
        add(end, "off", {}, "Release " + effect);
        add(end, "restore", {}, "Restore FX controls");
        return steps;
    }

    const api = {
        gateChop: options => accent("gate", options),
        echoTail: options => accent("echo", options),
        reverbWash: options => accent("reverb", options)
    };
    T.songfx = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
