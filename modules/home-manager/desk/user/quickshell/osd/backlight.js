// The brightness OSD's decisions (Osd.qml): the level read from the
// backlight's sysfs files, which reads are changes to show, and the glyph.
// Plain JavaScript so node can run it too.

// Reads within this many milliseconds of the first are taken in silently:
// the level at startup, and whatever the boot's services still set then,
// are not changes.
const SETTLE_MS = 1000;

// A sysfs integer attribute ("140\n"), or null for anything else.
function parse(text) {
    const s = String(text ?? "").trim();
    return /^[0-9]+$/.test(s) ? Number(s) : null;
}

// The level as a fraction of the maximum, 0 to 1; null when either is
// unusable.
function level(raw, max) {
    if (raw === null || max === null || max <= 0)
        return null;
    return Math.min(raw / max, 1);
}

// The state before the first read.
function initial() {
    return { raw: null, since: 0 };
}

// One read of `brightness` (text) against `max_brightness` (text), at `now`
// in milliseconds. Returns { st, show }: the next state, and the level to
// show (0 to 1) or null to show nothing. A level shows only when it differs
// from the last one read, once the settle period after the first read is
// over; an unreadable read changes nothing.
function read(st, text, maxText, now) {
    const raw = parse(text);
    const lvl = level(raw, parse(maxText));
    if (lvl === null)
        return { st, show: null };
    if (st.raw === null)
        return { st: { raw, since: now }, show: null };
    if (now - st.since < SETTLE_MS)
        return { st: { raw, since: st.since }, show: null };
    if (raw === st.raw)
        return { st, show: null };
    return { st: { raw, since: st.since }, show: lvl };
}

// Nerd Font Material Design brightness 5, 6 and 7: the sun from outline to
// full, by thirds as the volume glyphs go.
function glyph(lvl) {
    return lvl < 1 / 3 ? "\u{f00de}" : lvl < 2 / 3 ? "\u{f00df}" : "\u{f00e0}";
}

if (typeof module !== "undefined")
    module.exports = { SETTLE_MS, parse, level, initial, read, glyph };
