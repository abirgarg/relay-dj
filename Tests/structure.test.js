"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const S = require("../Mac/techniques/structure");
const map = (...pairs) => pairs.map(([name, bars]) => ({ name, bars }));
const track = map(["Trim", 2], ["Intro", 8], ["Buildup", 8], ["Drop", 16],
                  ["Breakdown", 8], ["Vocal Hook", 8], ["Drop", 8], ["Trim", 1]);

test("map preserves native cue indices and starts after Trim on bar zero", () => {
    const before = JSON.stringify(track);
    assert.equal(globalThis.RelayTechniques.structure, S);
    assert.deepEqual(S.profile(track).map(s => [s.index, s.start, s.end]),
        [[1, 0, 8], [2, 8, 16], [3, 16, 32], [4, 32, 40], [5, 40, 48], [6, 48, 56]]);
    assert.deepEqual(S.drops(track).map(s => s.index), [3, 6]);
    assert.deepEqual(S.breakdowns(track).map(s => s.start), [32]);
    assert.deepEqual(S.vocalSections(track).map(s => s.vocal), ["labelled"]);
    assert.equal(JSON.stringify(track), before);
});

test("energy is a role estimate and a hook is not an explicit drop", () => {
    const profile = S.profile(map(["Pre-Chorus", 8], ["Chorus", 8], ["Build Up", 8], ["Drop 2", 16], ["?", 2]));
    assert.deepEqual(profile.map(s => s.role), ["build", "hook", "build", "drop", "unknown"]);
    assert.ok(profile[2].energy < profile[3].energy);
    assert.equal(profile[4].energy, null);
    assert.equal(S.role("Bridge"), "break");
    assert.equal(S.role("Groove"), "groove");
});

test("never infer boundaries across unconfirmed readings", () => {
    for (const invalid of [0, -1, 0.25, NaN, Infinity, 4097, "8"]) {
        assert.deepEqual(S.drops(map(["Intro", 8], ["Verse", invalid], ["Drop", 8])), []);
    }
    assert.deepEqual(S.profile(undefined), []);
    assert.deepEqual(S.profile([null]), []);
    assert.deepEqual(S.drops(map(["Intro", 8], ["Trim", 0], ["Drop", 8])), []);
});

test("vocal risk separates explicit labels, possible vocals and missing evidence", () => {
    assert.equal(S.vocalRisk("Vocal break"), "labelled");
    for (const name of ["Post-Chorus", "Verse", "Hook", "PreChorus"]) assert.equal(S.vocalRisk(name), "possible");
    for (const name of ["No vocals", "Instrumental Chorus", "Non-Vocal"]) assert.equal(S.vocalRisk(name), "low");
    for (const name of ["Drop", "", "Breakdown"]) assert.equal(S.vocalRisk(name), "unknown");
});

test("vocal overlap respects entry offsets, exact edges and finite durations", () => {
    const incoming = map(["Intro", 8], ["Verse", 8]);
    assert.equal(S.vocalClash(track, 40, incoming, 0, 16), false);
    assert.equal(S.vocalClash(track, 40, incoming, 0.25, 8), true);
    assert.equal(S.vocalClash(track, 32, incoming, 0, 8), false);
    assert.equal(S.vocalClash(track, 32, incoming, 0, 16), true);
    assert.equal(S.vocalClash(track, 32, incoming, 0, Infinity), false);
});
