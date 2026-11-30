// No call in the shell's QML or JavaScript may use a built-in method that
// node has and this Qt's JavaScript engine (V4) does not, such as
// Array.prototype.flat: node runs the panels' tests, so they pass, while the
// shell gets a TypeError at runtime. Which methods V4 lacks is not listed
// here but measured: v4/tst_builtins.qml prints what V4 has.
// A prototype method is matched as `.name(`, so a name the files define
// themselves as a function (`function at(`) is skipped: its calls are taken
// to be to that function. A static one is matched as `Object.name(`.
// Comment lines are skipped.
// Usage: node builtins.js <V4BUILTINS json file> <file>...
"use strict";
const fs = require("fs");

const [v4File, ...files] = process.argv.slice(2);
const v4 = JSON.parse(fs.readFileSync(v4File, "utf8"));
const globals = { Array, String, Number, Object, Promise, Math, JSON };

const texts = files.map((f) => fs.readFileSync(f, "utf8"));
const defined = new Set(texts.flatMap((t) => [...t.matchAll(/\bfunction\s+([A-Za-z_$][\w$]*)/g)].map((m) => m[1])));

const patterns = [];
for (const [name, o] of Object.entries(globals)) {
  for (const [key, target, prefix] of [
    [name, o, `\\b${name}\\.`],
    [`${name}.prototype`, o.prototype, "\\."],
  ]) {
    if (!target) continue;
    const has = new Set(v4[key] || []);
    for (const m of Object.getOwnPropertyNames(target)) {
      if (has.has(m) || typeof target[m] !== "function") continue;
      if (key.endsWith(".prototype") && defined.has(m)) continue;
      patterns.push({ re: new RegExp(`${prefix}${m}\\s*\\(`), what: `${key}.${m}` });
    }
  }
}

const errors = [];
files.forEach((f, i) => {
  texts[i].split("\n").forEach((line, n) => {
    if (/^\s*(\/\/|\*|\/\*)/.test(line)) return;
    for (const p of patterns)
      if (p.re.test(line)) errors.push(`${f}:${n + 1}: ${p.what} is not in this Qt's JavaScript engine: ${line.trim()}`);
  });
});
for (const e of errors) console.log(e);
process.exit(errors.length ? 1 : 0);
