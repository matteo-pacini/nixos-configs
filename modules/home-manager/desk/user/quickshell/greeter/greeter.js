// The login screen's decisions (greeter.qml): which monitor has the field,
// what each greetd event does to the state and what greeter.qml must do
// about it, and the notes under the field. Plain JavaScript so node can run
// it too.
//
// The state is { phase, prompt, responded, pending, failures, message, held }:
//   phase      idle (no answer sent), checking (an answer sent or waiting for
//              the prompt), wrong (the last answer failed), heldoff (the
//              session ended for a reason other than a wrong password; any
//              key starts a new one), launching (the session is set)
//   prompt     greetd waits for a hidden answer (a password)
//   responded  an answer was sent in the current greetd session
//   pending    Enter was pressed before the prompt came
//   failures   wrong passwords since the screen started
//   message    the last text greetd sent that was not a prompt
//   held       why the screen is held off
// Every function returns { st, action }: a new state, and null or one of
//   "create"  start a greetd session (Greetd.createSession)
//   "respond" send the typed text to greetd and empty it (Greetd.respond)
//   "cancel"  end the greetd session, then hold off
//   "restart" end the greetd session (if any) and start a new one, after
//             greetd has answered the cancel (see greeter.qml)
//   "launch"  start the desk session (Greetd.launch)

function initial() {
    return { phase: "idle", prompt: false, responded: false, pending: false, failures: 0, message: "", held: "" };
}

function with_(st, changes) {
    return Object.assign({}, st, changes);
}

// The monitor with the field: the one at the layout's origin, else the first
// listed, as the lock screen picks it (lock.qml, pickMain). `screens` are
// { name, x, y }; "" for none. Unlike the lock, the login screen follows the
// monitors as they change: at its start Hyprland is still turning them on
// and off (internal.lua, kvm.lua).
function fieldScreen(screens) {
    const list = Array.from(screens || []);
    const origin = list.find(s => s.x === 0 && s.y === 0);
    return (origin || list[0] || { name: "" }).name || "";
}

// A new greetd session for the remembered user.
function begin(st) {
    return { st: with_(st, { prompt: false, responded: false, pending: false }), action: "create" };
}

// Greetd's authMessage(message, error, responseRequired, echoResponse).
// A hidden prompt is the password's: answered at once if Enter was pressed
// while it was on its way. A visible prompt (a user name, a code) is nothing
// this screen asks for: the session is cancelled and the screen held off.
function authMessage(st, m, typed) {
    if (m.responseRequired && !m.echoResponse) {
        if (st.pending && typed > 0)
            return { st: with_(st, { prompt: false, pending: false, responded: true, phase: "checking" }), action: "respond" };
        return { st: with_(st, { prompt: true, pending: false, phase: st.phase === "checking" ? "idle" : st.phase }), action: null };
    }
    if (m.responseRequired)
        return {
            st: with_(st, { prompt: false, pending: false, phase: "heldoff", message: m.message, held: "the login asked for more than a password" }),
            action: "cancel"
        };
    return { st: with_(st, { message: m.message }), action: null };
}

// Enter, with `typed` characters in the field.
function submit(st, typed) {
    if (typed === 0 || st.phase === "checking" || st.phase === "launching")
        return { st, action: null };
    if (st.prompt)
        return { st: with_(st, { prompt: false, responded: true, phase: "checking", message: "" }), action: "respond" };
    return { st: with_(st, { pending: true, phase: "checking", message: "" }), action: null };
}

// Any key that changes the field. From heldoff it starts again.
function typed(st) {
    if (st.phase === "heldoff")
        return { st: with_(st, { phase: "idle", held: "" }), action: "restart" };
    if (st.phase === "wrong")
        return { st: with_(st, { phase: "idle" }), action: null };
    return { st, action: null };
}

// Greetd's authFailure: the password was wrong. Greetd has ended the
// session; the next attempt needs a new one.
function authFailure(st) {
    return {
        st: with_(st, { phase: "wrong", prompt: false, responded: false, pending: false, failures: st.failures + 1 }),
        action: "restart"
    };
}

// Greetd's readyToLaunch. Only after an answer sent in this session: a
// success greetd sent for an earlier cancel can arrive while a new session
// is being created, and Quickshell reads it as this one being ready.
function readyToLaunch(st) {
    if (!st.responded)
        return { st: with_(st, { prompt: false, pending: false }), action: "restart" };
    return { st: with_(st, { phase: "launching", prompt: false }), action: "launch" };
}

// Greetd's error(message): the session has ended, for a reason other than
// a wrong password (a session that cannot start, greetd refusing a request).
function greetdError(st, message) {
    return {
        st: with_(st, { phase: "heldoff", prompt: false, responded: false, pending: false, message, held: "the login service failed" }),
        action: null
    };
}

// The state LockFace draws (its `fieldState`): waiting or typing while idle,
// else the phase, with launching drawn as checking.
function fieldState(st, typedCount) {
    if (st.phase === "idle")
        return typedCount === 0 ? "waiting" : "typing";
    if (st.phase === "launching")
        return "checking";
    return st.phase;
}

// The note under the field and its colour, as the lock's (lock.qml, note).
function note(st, capsLock) {
    if (st.phase === "heldoff")
        return { text: st.held, tone: "orange" };
    if (capsLock && st.phase !== "launching")
        return { text: "Caps Lock is on", tone: "orange" };
    if (st.failures > 0 && st.phase !== "launching")
        return { text: st.failures === 1 ? "1 failed attempt" : st.failures + " failed attempts", tone: "red" };
    return { text: "", tone: "red" };
}

if (typeof module !== "undefined")
    module.exports = { initial, fieldScreen, begin, authMessage, submit, typed, authFailure, readyToLaunch, greetdError, fieldState, note };
