"use strict";
// An entry is a zero-based section index in the incoming song map. The
// planner supplies the section and the exit. Pads never choose a slot.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const roles = ["drop", "build", "hook"];

    function prepare({ at = -8, entry, role = "drop" } = {}) {
        if (!Number.isSafeInteger(at) || at % 4 || at < -4096 || at > -4 || !roles.includes(role)) return [];
        if (entry !== undefined && (!Number.isSafeInteger(entry) || entry < 0 || entry > 4096)) return [];
        const arg = entry === undefined ? { role } : { role, entry };
        return [{ beat: at, do: "pad.prepare", deck: "in", arg, label: "Cue " + role }];
    }

    // Resolve the pad while masked. The normal play step keeps start
    // confirmation in the move runner and leaves the slam free on beat 0.
    // `ready`: beats between the check of the cue and Play.
    function cueDrop({ at = 0, entry, quantize = true, ready = 8 } = {}) {
        if (quantize !== true || !Number.isSafeInteger(at) || at % 32 || at > 0 || !(ready >= 4)) return [];
        const check = prepare({ at: at - ready, entry });
        if (!check.length) return [];
        check[0].arg.required = 1;
        return check.concat({ beat: at, do: "play", deck: "in", lead: 0.3, label: "Cue drop" });
    }

    // One momentary roll, released before the next action. The playhead
    // continues through it. No loop-length changes or transport toggles.
    function fill(kind, { at = -1, deck = "out", rolls = true } = {}) {
        if (rolls !== true || !["in", "out"].includes(deck) || !Number.isSafeInteger(at) ||
            at < -4096 || at >= 0 || (at + 1) % 32) return [];
        const juggle = kind === "juggle";
        return [{ beat: at, do: "pad." + kind, deck, lead: 0.12,
            arg: { size: juggle ? 3 : 4, beats: juggle ? 1 : 0.75 },
            label: juggle ? "Pad juggle" : "Pad stab" }];
    }
    const api = { prepare, cueDrop, stab: o => fill("stab", o), juggle: o => fill("juggle", o) };
    T.pads = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
