// The brightness OSD's library (quickshell/osd/backlight.js) against sysfs
// texts as the backlight class writes them ("<integer>\n").
// Run: node test-backlight.js <directory holding backlight.js>
const assert = require("node:assert/strict");
const path = require("node:path");
const B = require(path.join(path.resolve(process.argv[2]), "backlight.js"));
let n = 0;
const t = (name, f) => {
    try {
        f();
    } catch (e) {
        console.error(`not ok: ${name}`);
        throw e;
    }
    n++;
};

const MAX = "500\n";
// Feeds [text, ms] reads from the initial state; returns each read's `show`
// and the last state.
const run = (reads, max = MAX) => {
    let st = B.initial();
    const shown = [];
    for (const [text, now] of reads) {
        const r = B.read(st, text, max, now);
        st = r.st;
        shown.push(r.show);
    }
    return { shown, st };
};
const AFTER = 10000;

t("parse: sysfs integers only", () => {
    assert.equal(B.parse("140\n"), 140);
    assert.equal(B.parse("0\n"), 0);
    assert.equal(B.parse(" 500 "), 500);
    for (const bad of ["", "\n", "-1\n", "1.5\n", "abc", "14 0", null, undefined])
        assert.equal(B.parse(bad), null, JSON.stringify(bad));
});

t("level: a fraction of max, capped at 1, none without a usable max", () => {
    assert.equal(B.level(250, 500), 0.5);
    assert.equal(B.level(0, 500), 0);
    assert.equal(B.level(500, 500), 1);
    assert.equal(B.level(600, 500), 1);
    assert.equal(B.level(140, 0), null);
    assert.equal(B.level(140, null), null);
    assert.equal(B.level(null, 500), null);
});

t("the first read is not shown, whatever its value", () => {
    for (const text of ["0\n", "140\n", "500\n"]) {
        const { shown, st } = run([[text, AFTER]]);
        assert.deepEqual(shown, [null]);
        assert.equal(st.raw, B.parse(text));
    }
});

t("a later change shows its level; the same value again does not", () => {
    const { shown } = run([["140\n", 0], ["165\n", AFTER], ["165\n", AFTER + 50], ["140\n", AFTER + 100]]);
    assert.deepEqual(shown, [null, 165 / 500, null, 140 / 500]);
});

t("changes inside the settle period after the first read are taken in silently", () => {
    // A boot service still setting the level as the shell starts, then a key.
    const { shown, st } = run([["140\n", 5000], ["143\n", 5000 + B.SETTLE_MS - 1], ["160\n", 5000 + B.SETTLE_MS - 1]]);
    assert.deepEqual(shown, [null, null, null]);
    assert.equal(st.raw, 160);
    // The first read after the period compares with the last one taken in.
    assert.deepEqual(run([["140\n", 0], ["160\n", 10], ["160\n", B.SETTLE_MS], ["185\n", B.SETTLE_MS + 1]]).shown,
        [null, null, null, 185 / 500]);
});

t("the settle period counts from the first readable read", () => {
    const { shown } = run([["\n", 0], ["140\n", 5000], ["165\n", 5000 + B.SETTLE_MS - 1], ["190\n", 5000 + B.SETTLE_MS]]);
    assert.deepEqual(shown, [null, null, null, 190 / 500]);
});

t("an unreadable read changes nothing", () => {
    const { shown, st } = run([["140\n", 0], ["", AFTER], ["garbage", AFTER + 1], ["140\n", AFTER + 2]]);
    assert.deepEqual(shown, [null, null, null, null]);
    assert.deepEqual(st, { raw: 140, since: 0 });
});

t("no usable max_brightness: nothing is ever shown or taken in", () => {
    for (const max of ["", "0\n", "x"]) {
        const { shown, st } = run([["140\n", 0], ["165\n", AFTER]], max);
        assert.deepEqual(shown, [null, null], JSON.stringify(max));
        assert.deepEqual(st, B.initial());
    }
});

t("down to 0 and up to max are shown", () => {
    assert.deepEqual(run([["25\n", 0], ["0\n", AFTER], ["500\n", AFTER + 1]]).shown, [null, 0, 1]);
});

t("glyph: by thirds, as the volume glyphs", () => {
    assert.equal(B.glyph(0), "\u{f00de}");
    assert.equal(B.glyph(0.33), "\u{f00de}");
    assert.equal(B.glyph(1 / 3), "\u{f00df}");
    assert.equal(B.glyph(0.66), "\u{f00df}");
    assert.equal(B.glyph(2 / 3), "\u{f00e0}");
    assert.equal(B.glyph(1), "\u{f00e0}");
});

t("read leaves the state it is given untouched", () => {
    const st = { raw: 140, since: 0 };
    B.read(st, "165\n", MAX, AFTER);
    assert.deepEqual(st, { raw: 140, since: 0 });
});

console.log(`ok: ${n} tests`);
