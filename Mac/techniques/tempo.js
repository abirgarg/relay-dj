"use strict";
// Tempo, BPM and sync: the tempo lane, ramps and the sync policy.
// Pure functions only: nothing here touches djay.
// Steps follow docs/aspects/CONTRACT.md: {beat, do: "tempo.<action>", deck, arg, label?, lead?}.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const api = {};
    T.tempo = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
