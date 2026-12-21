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

const festival = map(["Trim", 1], ["Intro", 16], ["Groove", 8], ["Verse", 16], ["Buildup", 8],
                     ["Drop", 16], ["Breakdown", 16], ["Buildup", 8], ["Drop", 16], ["Outro", 16], ["Trim", 1]);

test("profile carries a likely-vocal flag and a rising build envelope", () => {
    const p = S.profile(festival);
    assert.deepEqual(p.filter(s => s.likelyVocal).map(s => s.name), ["Verse"]);
    const build = p.find(s => s.role === "build");
    assert.ok(build.energyIn < build.energyOut);
    assert.equal(S.energyAt(festival, build.start), build.energyIn);
    assert.equal(S.energyAt(festival, build.start + 4), (build.energyIn + build.energyOut) / 2);
    assert.equal(S.sectionAt(festival, 24).name, "Verse");
    assert.equal(S.sectionAt(festival, 1000), null);
    assert.equal(S.energyAt(map(["Mystery", 8]), 2), null);
});

test("findDrop prefers a drop set up by a build or breakdown", () => {
    const tease = map(["Intro", 8], ["Drop", 8], ["Verse", 8], ["Buildup", 8], ["Drop", 16]);
    assert.equal(S.findDrop(tease).start, 32);
    assert.equal(S.findDrop(map(["Intro", 8], ["Drop", 8])).start, 8);
    assert.equal(S.findDrop(map(["Intro", 8], ["Drop", 8]), { setUp: true }), null);
    assert.equal(S.findDrop(festival, { from: 50 }).start, 88);
    assert.equal(S.findDrop(map(["Intro", 8], ["Drop", 2])), null);
    assert.equal(S.findDrop(map(["Chorus", 8])), null);
});

test("findBreakdown honours length, start and the instrumental filter", () => {
    assert.equal(S.findBreakdown(festival).start, 64);
    assert.equal(S.findBreakdown(festival, { from: 65 }), null);
    const vocalBreak = map(["Intro", 8], ["Vocal Breakdown", 16], ["Breakdown", 8]);
    assert.equal(S.findBreakdown(vocalBreak).start, 8);
    assert.equal(S.findBreakdown(vocalBreak, { instrumental: true }).start, 24);
    assert.equal(S.findBreakdown(map(["Breakdown", 4])), null);
});

test("mixable intro and outro are phrase-rounded, vocal-free and need a complete map for the outro", () => {
    assert.deepEqual(S.mixableIntro(festival), { start: 0, end: 24, bars: 24, sections: [1, 2], endsInBuild: false });
    assert.equal(S.mixableIntro(map(["Intro", 4], ["Verse", 16])), null);
    assert.equal(S.mixableIntro(map(["Buildup", 16])), null);
    assert.equal(S.mixableIntro(map(["Intro", 12], ["Buildup", 8])).bars, 16);
    assert.equal(S.mixableIntro(map(["Intro", 12], ["Buildup", 8])).endsInBuild, true);
    assert.equal(S.mixableIntro(map(["Vocal Intro", 16])), null);
    assert.deepEqual(S.mixableOutro(festival), { start: 104, end: 120, bars: 16, sections: [9] });
    assert.equal(S.mixableOutro(festival.slice(0, -1)), null, "a prefix says nothing about the end");
    assert.equal(S.mixableOutro(map(["Drop", 16], ["Outro", 4], ["Trim", 1])), null);
    assert.equal(S.mixableOutro(map(["Drop", 16], ["Breakdown", 8], ["Outro", 12], ["Trim", 1])).start, 20);
    assert.equal(S.complete(festival), true);
    assert.equal(S.complete(map(["Trim", 1])), false);
});

test("structureSummary is name-free and describes the shape", () => {
    const sum = S.structureSummary(festival);
    assert.equal(sum.shape, "I16 G8 V16 B8 D16 K16 B8 D16 O16");
    assert.equal(sum.bars, 120);
    assert.equal(sum.complete, true);
    assert.equal(sum.drops, 2);
    assert.equal(sum.firstDrop, 48);
    assert.equal(sum.firstBreakdown, 64);
    assert.equal(sum.vocalBars, 16);
    assert.equal(sum.introBars, 24);
    assert.equal(sum.outroBars, 16);
    assert.ok(sum.energy > 0 && sum.energy < 1);
    assert.deepEqual(S.structureSummary([]), { sections: 0, bars: 0, complete: false, drops: 0, firstDrop: null,
        breakdowns: 0, firstBreakdown: null, vocalBars: 0, introBars: 0, outroBars: 0, energy: null, shape: "" });
});

test("the Swift SectionRole table mirrors the JS roles and energies", () => {
    const fs = require("node:fs");
    const path = require("node:path");
    const swift = fs.readFileSync(path.join(__dirname, "../Mac/Aspects/Structure.swift"), "utf8");
    const order = [...swift.matchAll(/^\s*\(\.(\w+), #"/gm)].map(m => m[1]);
    assert.deepEqual(order, S.roles.map(([key]) => key));
    for (const [key, energy] of S.roles) {
        const found = swift.match(new RegExp(`case \\.\`?${key}\`?: return ([0-9.]+)`));
        assert.ok(found, key);
        assert.equal(Number(found[1]), energy, key);
    }
});

test("only a final valid Trim confirms a complete map", () => {
    assert.equal(S.complete(map(["Outro", 8], ["Trim", -1])), false);
    assert.equal(S.complete(map(["Outro", 8], ["Trim", 1], ["Drop", 16])), false);
    assert.equal(S.complete(map(["Outro", 8], ["Trim", 0])), true);
});

test("rounded windows only name sections that actually play", () => {
    const intro = map(["Intro", 8], ["Build", 4]);
    assert.deepEqual(S.mixableIntro(intro), { start: 0, end: 8, bars: 8, sections: [0], endsInBuild: false });
    assert.deepEqual(S.mixableOutro(map(["Groove", 4], ["Outro", 8], ["Trim", 0])).sections, [1]);
    assert.equal(S.mixableIntro([], { minBars: 0 }), null);
    assert.equal(S.structureSummary(map(["Drop", 8], ["Build", 8], ["Drop", 16])).firstDrop, 0);
});
