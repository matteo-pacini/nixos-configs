// The bar's panel items under the mouse: left click toggles the item's panel
// as its chord does, right click runs its one quick action where it has one,
// middle click does nothing. Also each item's tooltip text and the cheat
// sheet's Bar group. Plain JavaScript so node can run it too.

// Qt.MouseButton's values, as MouseArea reports them in `mouse.button`.
const LEFT = 1;
const RIGHT = 2;
const MIDDLE = 4;

// By the item's id in Bar.qml: its name, its chord (bindings.lua binds it to
// `qs ipc call <ipc> toggle`), what the tooltip says left click opens, and
// its quick action and wheel, each as the tooltip says it, or null.
const ITEMS = {
    calendar: { name: "Calendar", chord: ["Super", "C"], ipc: "calendar", left: "calendar", right: null, wheel: null },
    recording: { name: "Recording", chord: ["Super", "R"], ipc: "recording", left: "panel", right: "buffer on/off", wheel: null },
    weather: { name: "Weather", chord: ["Super", "H"], ipc: "weather", left: "panel", right: null, wheel: null },
    tokens: { name: "Tokens", chord: ["Super", "U"], ipc: "tokens", left: "panel", right: null, wheel: null },
    fleet: { name: "Fleet", chord: ["Super", "G"], ipc: "fleet", left: "panel", right: null, wheel: null },
    office: { name: "Office", chord: ["Super", "O"], ipc: "office", left: "panel", right: "light on/off", wheel: null },
    system: { name: "System", chord: ["Super", "Y"], ipc: "system", left: "panel", right: null, wheel: null },
    power: { name: "Power", chord: ["Super", "P"], ipc: "power", left: "panel", right: null, wheel: null },
    bluetooth: { name: "Bluetooth", chord: ["Super", "B"], ipc: "bluetooth", left: "panel", right: "Bluetooth on/off", wheel: null },
    tailscale: { name: "Tailscale", chord: ["Super", "V"], ipc: "tailscale", left: "panel", right: null, wheel: null },
    network: { name: "Network", chord: ["Super", "N"], ipc: "network", left: "panel", right: null, wheel: null },
    audio: { name: "Audio", chord: ["Super", "A"], ipc: "audio", left: "panel", right: "mute", wheel: "volume" }
};

// The cheat sheet's group for the bar, after the binds' groups. The same on
// every host: which item has which quick action is in its tooltip.
const CHEATSHEET = {
    name: "Bar",
    rows: [
        { text: "Open the item's panel", keys: ["Left click"] },
        { text: "The item's quick action", keys: ["Right click"] },
        { text: "Volume, workspace", keys: ["Wheel"] }
    ]
};

// What `button` does on item `id`: "panel", "quick" or "none".
function action(id, button) {
    const item = ITEMS[id];
    if (item === undefined)
        return "none";
    if (button === LEFT)
        return "panel";
    if (button === RIGHT && item.right !== null)
        return "quick";
    return "none";
}

// The buttons item `id` acts on, as a MouseArea's acceptedButtons.
function buttons(id) {
    return [LEFT, RIGHT, MIDDLE].filter(b => action(id, b) !== "none").reduce((mask, b) => mask | b, 0);
}

// The tooltip's lines for item `id`, as KeyHints' [key, action] pairs.
function hints(id) {
    const item = ITEMS[id];
    if (item === undefined)
        return [];
    const lines = [["Left click", item.left]];
    if (item.right !== null)
        lines.push(["Right click", item.right]);
    if (item.wheel !== null)
        lines.push(["Wheel", item.wheel]);
    return lines;
}

// Item `id`'s chord as one string ("Super+Y"), or "" for no such item.
function chordText(id) {
    return ITEMS[id] ? ITEMS[id].chord.join("+") : "";
}

if (typeof module !== "undefined")
    module.exports = { LEFT, RIGHT, MIDDLE, ITEMS, CHEATSHEET, action, buttons, hints, chordText };
