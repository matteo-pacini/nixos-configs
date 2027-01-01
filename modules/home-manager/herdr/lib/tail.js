// The last lines of a terminal worth showing on a card, from `hc read`.

const RULE = /^\s*[─━]{10,}\s*$/;

/** The last `n` lines in `text` that say something. Claude Code ends its
 *  screen with its prompt, between two rules, and its status line: with
 *  `claude`, those and what follows are left out. */
export function tail(text, n, claude) {
  let lines = text.split("\n");
  if (claude) {
    const rules = lines.flatMap((l, i) => (RULE.test(l) ? [i] : []));
    if (rules.length > 1) lines = lines.slice(0, rules.at(-2));
  }
  return lines.map((l) => l.trimEnd()).filter((l) => l.trim() && !RULE.test(l)).slice(-n);
}
