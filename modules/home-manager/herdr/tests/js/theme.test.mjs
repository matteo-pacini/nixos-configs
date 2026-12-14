import { test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";

const mods = new URL("../../mods/", import.meta.url).pathname;
const lib = new URL("../../lib/", import.meta.url).pathname;

// Every .js file under `dir`, without following the mods' lib/ links.
function files(dir) {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (name === "lib") return [];
    return statSync(path).isDirectory() ? files(path) : path.endsWith(".js") ? [path] : [];
  });
}

test("mods colour with theme tokens: the only hexes are MARK and the avatar letter", () => {
  const found = [];
  for (const path of [...files(mods), ...files(lib)]) {
    readFileSync(path, "utf8")
      .split("\n")
      .forEach((line, i) => {
        if (/^\s*\/\//.test(line) || /^export const MARK = /.test(line)) return;
        for (const [hex] of line.matchAll(/["'`]#[0-9a-fA-F]{3,8}["'`]/g))
          if (hex.slice(1, -1).toLowerCase() !== "#ffffff") found.push(`${path}:${i + 1}: ${hex}`);
      });
  }
  assert.deepEqual(found, [], "use t.<token> (theme) instead of a fixed colour");
});
