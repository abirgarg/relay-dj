"use strict";
// Node loader for the technique modules (the app's JavaScriptCore loads every
// file in techniques/ in name order before Planner.js; see Engine.loadPlanner).
const fs = require("node:fs"), path = require("node:path");
for (const f of fs.readdirSync(__dirname).filter(f => f.endsWith(".js") && f !== "index.js").sort()) require(path.join(__dirname, f));
module.exports = globalThis.RelayTechniques;
