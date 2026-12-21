"use strict";
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const curves = ["linear", "easeIn", "easeOut", "sCurve", "exp", "log"];

    function validate(at, deck, band, beats) {
        if (!Number.isSafeInteger(at * 4) || typeof at !== "number" ||
            !Number.isSafeInteger(beats * 4) || typeof beats !== "number" || beats <= 0 ||
            !["in", "out"].includes(deck) || !["low", "mid", "high"].includes(band))
            throw new RangeError("Expected a quarter-beat position, positive duration, deck and EQ band");
    }

    // Allow a tick and AX refresh before checking either endpoint.
    function check(at, deck, band, label) {
        return {beat: at + 0.25, do: "eq.check", deck, arg: {band}, label};
    }

    function sweep({at = 0, deck = "out", band = "low", to, beats = 8, curve = "sCurve"}) {
        validate(at, deck, band, beats);
        if (!Number.isFinite(to) || to < 0 || to > 1 || !curves.includes(curve) ||
            (to === 0 && (beats < 1 || curve === "linear")))
            throw new RangeError("Invalid EQ sweep or abrupt full cut");
        const label = "Sweep " + (deck === "out" ? "outgoing " : "incoming ") + band + " EQ";
        return [{beat: at, do: "eq.ramp", deck, arg: {band, to, beats, curve}, label},
                check(at + beats, deck, band, label)];
    }

    function restore({at = 0, deck = "in", band = "low", beats = 8, curve = "sCurve"} = {}) {
        validate(at, deck, band, beats);
        if (!curves.includes(curve)) throw new RangeError("Unknown EQ curve");
        const label = "Restore " + band + " EQ";
        return [{beat: at, do: "eq.restore", deck, arg: {band, beats, curve}, label},
                check(at + beats, deck, band, label)];
    }

    function exchange(at, beats, prep, band, floor, label) {
        validate(at, "in", band, beats);
        if (prep + 4.25 >= at || !Number.isFinite(floor) || floor < 0.05 || floor >= 0.5)
            throw new RangeError("Leave room to duck the incoming band before the trade");
        return [
            ...sweep({at: prep, deck: "in", band, to: floor, beats: 4}),
            {beat: at, do: "eq.swap", deck: "mix", arg: {band, beats, floor}, label},
            check(at + beats, "mix", band, label)
        ];
    }

    function bassSwap({at = 0, beats = 1, prep = at - 32} = {}) {
        if (at % 4 !== 0) throw new RangeError("Bass swaps start on the one");
        return exchange(at, beats, prep, "low", 0.05, "Bass swap");
    }

    function trade({at = -16, band = "mid", beats = 8, prep = at - 16, floor = 0.3} = {}) {
        if (!["mid", "high"].includes(band)) throw new RangeError("Trade mids or highs");
        return exchange(at, beats, prep, band, floor, "Trade " + band + "s");
    }

    function stab({at = -0.5, deck = "out", band = "mid", beats = 0.5} = {}) {
        validate(at, deck, band, beats);
        if (beats > 1) throw new RangeError("An EQ stab lasts at most one beat");
        return [{beat: at, do: "eq.stab", deck, arg: {band}, label: "Stab " + band + " EQ"},
                {beat: at + beats, do: "eq.release", deck, arg: {band}, label: "Release " + band + " EQ"}];
    }

    const api = {sweep, restore, bassSwap, trade, stab};
    T.eq = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
