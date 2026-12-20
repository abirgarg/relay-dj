"use strict";
// Knobs and FX: filter sweeps, echo throws, flanger/gate builds, brake.
// Pure functions only: nothing here touches djay.
// Steps follow docs/aspects/CONTRACT.md: {beat, do: "knob.<action>", deck, arg, label?, lead?}.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const api = {};
    T.knobs = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
