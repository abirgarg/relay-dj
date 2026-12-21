"use strict";
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const curves = ["sCurve", "sharp", "constantPower", "linear", "easeIn", "easeOut", "exp", "log"];

    function grid(n, minimum = -Infinity) {
        if (!Number.isSafeInteger(n * 4) || typeof n !== "number" || n < minimum)
            throw new RangeError("Expected a valid quarter-beat position or duration");
        return n;
    }

    function step(at, action, arg, label) {
        return {beat: grid(at), do: "xf." + action, deck: "mix", arg, label};
    }

    function ramp({at = -32, beats = 32, to = 1, curve = "sCurve"} = {}) {
        if (!Number.isFinite(to) || to < 0 || to > 1 || !curves.includes(curve))
            throw new RangeError("Invalid crossfader target or curve");
        const target = Math.round(to * 50) / 50;
        return [step(at, "ramp", {to: target, beats: grid(beats, 1), curve},
            target === 0.5 ? "Ride to centre" : "Blend to " + Math.round(target * 100) + "%")];
    }

    function ride({at = -32, beats = 16, hold = 16, exit = 16, curve = "sCurve"} = {}) {
        const entry = ramp({at, beats, to: 0.5, curve});
        return entry.concat(ramp({at: at + beats + grid(hold, 0.25), beats: exit, to: 1, curve}));
    }

    function cut({at = 0, to = 1} = {}) {
        if (to !== 0 && to !== 1) throw new RangeError("Cut to a deck");
        return [step(at, "cut", {to}, to ? "Cut to incoming" : "Cut to outgoing")];
    }

    function slam({at = 0} = {}) {
        if (at !== 0) throw new RangeError("Drop slam must land on the one");
        return [step(at, "slam", {to: 1}, "Drop · crossfader slam")];
    }

    function stab({at = -2, beats = 0.5, to = 0} = {}) {
        if (grid(beats, 0.25) > 1) throw new RangeError("Hold a stab for at most one beat");
        const [hit] = cut({at, to});
        hit.arg.stab = 1;
        hit.label = "Crossfader stab";
        return [hit, ...ramp({at: at + beats, beats: 1, to: 0.5, curve: "easeOut"})];
    }

    const api = {ramp, ride, cut, slam, stab};
    T.crossfader = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
