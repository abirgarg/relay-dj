"use strict";
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});

    function grid(beat) {
        if (!Number.isSafeInteger(beat * 4) || typeof beat !== "number") throw new RangeError("Use quarter beats");
        return beat;
    }
    function duration(beats) {
        if (grid(beats) < 2) throw new RangeError("Allow at least two beats");
        return beats;
    }
    function cutoff(value, min, max) {
        if (!Number.isInteger(value * 20) || typeof value !== "number" || value < min || value > max)
            throw new RangeError("Use a moderate cutoff in 5% steps");
        return value;
    }

    // The runner continues with the other lanes. Read back half a beat after
    // arrival, clear of the downbeat and of the curve's last slider increment.
    function sweep(deck, start, to, beats, curve, label) {
        return [
            { beat: start, do: "knob.filter", deck, arg: { to, beats, curve }, label },
            { beat: start + beats + 0.5, do: "knob.confirm", deck, arg: { to }, label }
        ];
    }

    function hpfOut({ at = 0, beats = 8, to = 0.7 } = {}) {
        return sweep("out", grid(at) - duration(beats), cutoff(to, 0.55, 0.75), beats, "easeIn", "High-pass out");
    }

    function lpfIn({ at = 0, beats = 16, from = 0.3 } = {}) {
        const start = grid(at) - duration(beats);
        return [
            ...sweep("in", start - 4, cutoff(from, 0.25, 0.45), 2, "sCurve", "Low-pass in"),
            ...sweep("in", start, 0.5, beats, "easeOut", "Open incoming filter")
        ];
    }

    function accent(effect, start, end, label) {
        return [
            { beat: start, do: "fx.on", deck: "out", arg: effect, label },
            { beat: end, do: "fx.off", deck: "out", arg: effect, label: "Release " + effect }
        ];
    }

    function echoThrow({ at = 0 } = {}) {
        return accent("echo", grid(at) - 1, at + 1, "Echo throw");
    }

    function build({ at = 0, beats = 8, effect = "flanger" } = {}) {
        if (effect !== "flanger" && effect !== "gate") throw new RangeError("Choose flanger or gate");
        return accent(effect, grid(at) - duration(beats), at - 1, effect === "gate" ? "Gate build" : "Flanger build");
    }

    function brake({ at = 1 } = {}) {
        if (grid(at) <= 0) throw new RangeError("Brake after the handoff");
        return [{ beat: at, do: "fx.brake", deck: "out", label: "Brake outgoing deck" }];
    }

    const api = { hpfOut, lpfIn, echoThrow, build, brake };
    T.knobs = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
