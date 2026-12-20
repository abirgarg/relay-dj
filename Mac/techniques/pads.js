"use strict";
// Trigger pads: temporary hot cues, cue drops, stabs and juggles.
// Pure functions only: nothing here touches djay.
// Steps follow docs/aspects/CONTRACT.md: {beat, do: "pad.<action>", deck, arg, label?, lead?}.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const api = {};
    T.pads = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
