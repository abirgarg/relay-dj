"use strict";
// Loops: intro/outro extension, release on the phrase, short fills.
// Pure functions only: nothing here touches djay.
// Steps follow docs/aspects/CONTRACT.md: {beat, do: "loop.<action>", deck, arg, label?, lead?}.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const api = {};
    T.loops = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
