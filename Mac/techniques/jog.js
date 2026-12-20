"use strict";
// Jog and nudges: phase correction and pitch bend.
// Pure functions only: nothing here touches djay.
// Steps follow docs/aspects/CONTRACT.md: {beat, do: "jog.<action>", deck, arg, label?, lead?}.
(function (root) {
    const T = root.RelayTechniques || (root.RelayTechniques = {});
    const api = {};
    T.jog = api;
    if (typeof module !== "undefined") module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
