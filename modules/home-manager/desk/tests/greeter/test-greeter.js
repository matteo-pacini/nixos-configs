// The login screen's library (quickshell/greeter/greeter.js): the field's
// monitor, and greetd's events in the orders Quickshell's Greetd service
// delivers them (src/services/greetd/connection.cpp in Quickshell 0.3.2).
// Run: node test-greeter.js <directory holding greeter.js>
const assert = require("node:assert/strict");
const path = require("node:path");
const G = require(path.join(path.resolve(process.argv[2]), "greeter.js"));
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
const secret = { message: "Password:", error: false, responseRequired: true, echoResponse: false };
const visible = { message: "Verification code:", error: false, responseRequired: true, echoResponse: true };
const info = { message: "Last login: yesterday", error: false, responseRequired: false, echoResponse: true };

// Runs steps [fn, ...args] from a state; returns the states and actions.
function run(st, steps) {
    const actions = [];
    for (const [fn, ...args] of steps) {
        const r = G[fn](st, ...args);
        st = r.st;
        actions.push(r.action);
    }
    return { st, actions };
}

t("field: the monitor at the origin, whatever its place in the list", () => {
    assert.equal(G.fieldScreen([{ name: "DP-2", x: 2560, y: 0 }, { name: "DP-1", x: 0, y: 0 }]), "DP-1");
});
t("field: with no monitor at the origin, the first listed", () => {
    assert.equal(G.fieldScreen([{ name: "DP-2", x: 2560, y: 0 }, { name: "HDMI-A-1", x: 5120, y: 0 }]), "DP-2");
});
t("field: the built-in panel alone", () => {
    assert.equal(G.fieldScreen([{ name: "eDP-1", x: 0, y: 0 }]), "eDP-1");
});
t("field: no monitor", () => {
    assert.equal(G.fieldScreen([]), "");
    assert.equal(G.fieldScreen(undefined), "");
});

t("start: a session is created, nothing drawn as checking", () => {
    const r = G.begin(G.initial());
    assert.equal(r.action, "create");
    assert.equal(G.fieldState(r.st, 0), "waiting");
});
t("right password: prompt, Enter, ready, launch", () => {
    const { st, actions } = run(G.initial(), [["begin"], ["authMessage", secret, 0], ["submit", 8], ["readyToLaunch"]]);
    assert.deepEqual(actions, ["create", null, "respond", "launch"]);
    assert.equal(st.phase, "launching");
    assert.equal(G.fieldState(st, 0), "checking");
});
t("Enter before the prompt: answered when the prompt comes", () => {
    const { st, actions } = run(G.initial(), [["begin"], ["submit", 8], ["authMessage", secret, 8], ["readyToLaunch"]]);
    assert.deepEqual(actions, ["create", null, "respond", "launch"]);
    assert.equal(st.phase, "launching");
});
t("Enter before the prompt: checking until it comes, keys ignored by the root", () => {
    const { st } = run(G.initial(), [["begin"], ["submit", 3]]);
    assert.equal(G.fieldState(st, 3), "checking");
});
t("Enter with nothing typed does nothing", () => {
    const { st, actions } = run(G.initial(), [["begin"], ["authMessage", secret, 0], ["submit", 0]]);
    assert.deepEqual(actions, ["create", null, null]);
    assert.equal(st.phase, "idle");
});
t("wrong password: counted, red, a new session after", () => {
    const { st, actions } = run(G.initial(), [["begin"], ["authMessage", secret, 0], ["submit", 5], ["authFailure"]]);
    assert.deepEqual(actions, ["create", null, "respond", "restart"]);
    assert.equal(st.phase, "wrong");
    assert.equal(G.fieldState(st, 0), "wrong");
    assert.deepEqual(G.note(st, false), { text: "1 failed attempt", tone: "red" });
});
t("wrong password: the new session's prompt keeps it red until a key", () => {
    let { st } = run(G.initial(), [["begin"], ["authMessage", secret, 0], ["submit", 5], ["authFailure"], ["begin"], ["authMessage", secret, 0]]);
    assert.equal(st.phase, "wrong");
    st = G.typed(st).st;
    assert.equal(G.fieldState(st, 1), "typing");
});
t("two wrong, then right", () => {
    const { st, actions } = run(G.initial(), [
        ["begin"], ["authMessage", secret, 0], ["submit", 5], ["authFailure"],
        ["begin"], ["authMessage", secret, 0], ["typed"], ["submit", 5], ["authFailure"],
        ["begin"], ["authMessage", secret, 0], ["typed"], ["submit", 8], ["readyToLaunch"]
    ]);
    assert.equal(actions.at(-1), "launch");
    assert.equal(st.failures, 2);
    assert.deepEqual(G.note(st, false), { text: "", tone: "red" });
});
t("failures read in the plural", () => {
    const st = Object.assign(G.initial(), { failures: 3, phase: "wrong" });
    assert.equal(G.note(st, false).text, "3 failed attempts");
});
t("a success for an earlier cancel is not this session's: no launch", () => {
    // The new session's create is out before the cancel's success comes in.
    const { st, actions } = run(G.initial(), [["begin"], ["readyToLaunch"]]);
    assert.deepEqual(actions, ["create", "restart"]);
    assert.notEqual(st.phase, "launching");
});
t("a visible prompt is cancelled and held off; a key starts again", () => {
    let { st, actions } = run(G.initial(), [["begin"], ["authMessage", visible, 0]]);
    assert.deepEqual(actions, ["create", "cancel"]);
    assert.equal(st.phase, "heldoff");
    assert.equal(st.message, "Verification code:");
    assert.equal(G.note(st, false).tone, "orange");
    const r = G.typed(st);
    assert.equal(r.action, "restart");
    assert.equal(r.st.phase, "idle");
});
t("an info message is kept, no answer from the screen", () => {
    const { st, actions } = run(G.initial(), [["begin"], ["authMessage", info, 0]]);
    assert.deepEqual(actions, ["create", null]);
    assert.equal(st.message, "Last login: yesterday");
    assert.equal(st.phase, "idle");
});
t("greetd error: held off with its message", () => {
    const st = G.greetdError(G.initial(), "session start failed").st;
    assert.equal(st.phase, "heldoff");
    assert.equal(st.message, "session start failed");
    assert.equal(G.fieldState(st, 0), "heldoff");
});
t("Caps Lock: noted in orange, before the failures, not while launching", () => {
    const st = Object.assign(G.initial(), { failures: 1, phase: "wrong" });
    assert.deepEqual(G.note(st, true), { text: "Caps Lock is on", tone: "orange" });
    assert.equal(G.note(Object.assign({}, st, { phase: "launching" }), true).text, "");
});
t("no submit while checking or launching", () => {
    for (const phase of ["checking", "launching"]) {
        const st = Object.assign(G.initial(), { phase, prompt: true });
        assert.equal(G.submit(st, 4).action, null);
    }
});
t("functions leave the state they are given unchanged", () => {
    const st = G.initial();
    const copy = JSON.stringify(st);
    G.authFailure(st);
    G.submit(Object.assign(st, {}), 3);
    assert.equal(JSON.stringify(st), copy);
});

console.log(`greeter: ${n} tests passed`);
