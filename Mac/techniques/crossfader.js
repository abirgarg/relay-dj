"use strict";
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const curves = ["sCurve", "sharp", "constantPower", "linear", "easeIn", "easeOut", "exp", "log"];
    // djay's Mixer ▸ Crossfade Curve items (the `xf.curve` argument).
    const mixerCurves = ["default", "linear", "constantPower", "dipped", "cut"];
    const curveTitles = {default: "Default", linear: "Linear", constantPower: "Constant Power",
        dipped: "Dipped", cut: "Cut"};
    // Long layered styles keep loudness level through centre; cut styles
    // keep djay's default. Styles that never layer leave the curve alone.
    const styleCurves = {mainstage: "constantPower", techno: "constantPower", hypnotic: "constantPower",
        latin: "constantPower", festival: "default", hardTechno: "default", edit: "default"};
    // Shortest gap between two jump-key presses Relay will schedule.
    const minPressGap = 0.08;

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

    // Bring the incoming up to the centre (or `to`) over `beats`.
    function blendIn({at = -32, beats = 16, to = 0.5, curve = "sCurve"} = {}) {
        if (!(to > 0 && to <= 1)) throw new RangeError("Blend the incoming in to a position above zero");
        const [s] = ramp({at, beats, to, curve});
        s.label = "Blend in";
        return [s];
    }

    // Take the outgoing away: from wherever the fader is to fully incoming.
    function blendOut({at = 0, beats = 16, curve = "sCurve"} = {}) {
        const [s] = ramp({at, beats, to: 1, curve});
        s.label = "Blend out";
        return [s];
    }

    // In to centre, hold both songs layered, then exit to the incoming.
    function centreHold({at = -32, beats = 16, hold = 16, exit = 16, curve = "sCurve"} = {}) {
        const entry = ramp({at, beats, to: 0.5, curve});
        return entry.concat(ramp({at: at + beats + grid(hold, 0.25), beats: exit, to: 1, curve}));
    }
    const ride = centreHold;

    function cut({at = 0, to = 1} = {}) {
        if (to !== 0 && to !== 1) throw new RangeError("Cut to a deck");
        return [step(at, "cut", {to}, to ? "Cut to incoming" : "Cut to outgoing")];
    }

    function slam({at = 0} = {}) {
        if (at !== 0) throw new RangeError("Drop slam must land on the one");
        return [step(at, "slam", {to: 1}, "Drop · crossfader slam")];
    }

    // The only jump to a song that isn't audible yet: the drop on the one.
    function slamOn1({at = 0} = {}) {
        const [s] = slam({at});
        s.label = "Drop · slam on the one";
        return [s];
    }

    // One isolating cut from centre, released through a one-beat ramp.
    function stab({at = -2, beats = 0.5, to = 0} = {}) {
        if (grid(beats, 0.25) > 1) throw new RangeError("Hold a stab for at most one beat");
        const [hit] = cut({at, to});
        hit.arg.stab = 1;
        hit.label = "Crossfader stab";
        return [hit, ...ramp({at: at + beats, beats: 1, to: 0.5, curve: "easeOut"})];
    }

    // Can the jump keys play `every`-beat stabs at this tempo?
    function stabFeasible(bpm, every = 0.5) {
        return Number.isFinite(bpm) && bpm > 0 && (60 / bpm) * every / 2 >= minPressGap;
    }

    // Rhythmic chops from centre for a bar of a build: on every quarter
    // (every 1) or eighth note (every 0.5) the gated song drops out for half
    // the note and comes back. Starts and ends at centre. `bpm` checks the
    // jump keys can keep up.
    function stabs({at = -4, beats = 4, every = 0.5, gate = "in", bpm} = {}) {
        if (![1, 0.5].includes(every)) throw new RangeError("Stab on quarter or eighth notes");
        if (!Number.isInteger(grid(at)) || !Number.isInteger(beats / every) || beats < 1 || beats > 8)
            throw new RangeError("Stabs start on a beat and last 1 to 8 beats");
        if (!["in", "out"].includes(gate)) throw new RangeError("Gate the incoming or the outgoing");
        if (bpm !== undefined && !stabFeasible(bpm, every)) throw new RangeError("Too fast for the jump keys");
        return [step(at, "stab", {beats, every, gate},
            "Crossfader stabs · " + (every === 1 ? "¼" : "⅛") + " notes")];
    }

    // Set djay's Mixer ▸ Crossfade Curve while the fader rests on one side.
    function curve({at = -64, curve: name = "constantPower"} = {}) {
        if (!mixerCurves.includes(name)) throw new RangeError("Unknown crossfade curve");
        return [step(at, "curve", {curve: name}, "Crossfade curve · " + curveTitles[name])];
    }

    function curveFor(style = "mainstage", {at = -64} = {}) {
        const name = styleCurves[style];
        return name ? curve({at, curve: name}) : [];
    }

    // ------------------------------------------------------------ validator
    // Simulates the crossfader (0 = outgoing only, 1 = incoming only) and
    // returns [{beat, do, message}] for anything that breaks the owner's
    // rules: no jump to a song that isn't audible (or wasn't within the last
    // beat), except the slam on the one; no overlapping crossfader moves;
    // stabs from centre; curve changes only at an end; no ramp that the
    // `cut` curve would turn into a jump. `incoming` is the deck number side
    // (1 = right) for absolute `lane.ramp` targets.
    function xfViolations(steps, {start = 0, incoming = 1, curve: startCurve = null} = {}) {
        const out = [];
        let pos = start, busy = -Infinity, mixerCurve = startCurve;
        let heardIn = pos > 0.01 ? -Infinity : null, heardOut = pos < 0.99 ? -Infinity : null;
        const ordered = (steps || []).map((s, i) => [s, i]).sort((a, b) => a[0].beat - b[0].beat || a[1] - b[1]);
        const flag = (s, message) => out.push({beat: s.beat, do: s.do, message});
        const hear = (b, p) => {
            if (p > 0.01) heardIn = b;
            if (p < 0.99) heardOut = b;
        };
        const recent = (h, b) => h !== null && (h === -Infinity ? false : b - h <= 1);
        for (const [s] of ordered) {
            const a = s.arg && typeof s.arg === "object" ? s.arg : {};
            let kind = null, target = null, beats = 0;
            if (s.do === "xf.ramp" || s.do === "fade") { kind = "ramp"; target = a.to; beats = a.beats ?? 4; }
            else if (s.do === "lane.ramp" && ["xf", "crossfader"].includes(a.lane)) {
                kind = "ramp"; target = incoming === 1 ? a.to : 1 - a.to; beats = a.beats ?? 4;
            }
            else if (s.do === "xf.cut") { kind = "jump"; target = a.to; }
            else if (s.do === "xf.slam" || s.do === "slam") { kind = "jump"; target = 1; }
            else if (s.do === "xfade") { kind = "jump"; target = typeof s.arg === "number" ? s.arg : 0.5; }
            else if (s.do === "xf.stab") { kind = "stab"; beats = a.beats ?? 4; }
            else if (s.do === "xf.curve") kind = "curve";
            else continue;
            if (s.beat < busy - 1e-9) flag(s, "Starts before the previous crossfader move has finished");
            const b = s.beat;
            hear(b, pos);
            if (kind === "curve") {
                if (pos > 0.01 && pos < 0.99) flag(s, "Crossfade curve changed mid-mix: an audible loudness jump");
                mixerCurve = a.curve ?? mixerCurve;
                continue;
            }
            if (kind === "stab") {
                if (Math.abs(pos - 0.5) > 0.011) flag(s, "Stabs must start from centre");
                pos = 0.5;
                busy = b + beats;
                hear(busy, pos);
                continue;
            }
            if (!Number.isFinite(target) || target < 0 || target > 1) { flag(s, "Invalid crossfader target"); continue; }
            if (kind === "ramp" && (beats < 1 || mixerCurve === "cut")) {
                // A sub-beat ramp, or any ramp off an end under the cut curve,
                // is heard as a jump.
                if (beats < 1 || pos <= 0.01 || pos >= 0.99) kind = "jump";
            }
            if (kind === "jump") {
                const slamOnOne = (s.do === "xf.slam" || s.do === "slam") && b === 0 && target === 1;
                if (pos <= 0.01 && target > 0.01 && !recent(heardIn, b) && !slamOnOne)
                    flag(s, "Crossfader jumps to the incoming before it is audible");
                if (pos >= 0.99 && target < 0.99 && !recent(heardOut, b))
                    flag(s, "Crossfader jumps back to the outgoing after it left the mix");
                pos = target;
                busy = b;
                hear(b, pos);
            } else {
                const end = b + beats;
                if (pos > 0.01 || target > 0.01) heardIn = end;
                if (pos < 0.99 || target < 0.99) heardOut = end;
                pos = target;
                busy = end;
            }
        }
        return out;
    }

    const api = {ramp, ride, centreHold, blendIn, blendOut, cut, slam, slamOn1, stab, stabs, stabFeasible,
        curve, curveFor, xfViolations, mixerCurves, styleCurves};
    T.crossfader = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
