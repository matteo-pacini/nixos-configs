import { test } from "node:test";
import assert from "node:assert/strict";
import { mock, calls } from "herdr";
import BackToMaster from "../../mods/back-to-master/main.js";

// The dialog runs git in the folder the space menu passes it, not in its
// space's first pane.

test("every git call runs in the folder from props, not the first pane's cwd", async () => {
  const space = { id: "s1", machine: null, folder: "/home/u/made", tabs: [{ id: "tab-1" }] };
  mock({
    spaces: () => [space],
    panes: () => [{ pane: "p1", terminal: "t1", tab: "tab-1", cwd: "/home/u/start" }],
    props: () => ({ space: "s1", folder: "/home/u/pinned", overlay: "o1" }),
    exec: async () => ({ code: 0, stdout: "", stderr: "" }),
  });
  const tasks = [];
  const cx = { focus_handle: () => ({ focus() {} }), spawn: (fn) => tasks.push(fn(cx)), notify() {} };
  const view = new BackToMaster();
  view.init({}, cx);
  await Promise.all(tasks);
  const execs = calls.filter(([n]) => n === "exec");
  assert.ok(execs.length > 0);
  assert.ok(execs.every(([, , , o]) => o.cwd === "/home/u/pinned"));
  assert.deepEqual(view.lines, [{ text: "This folder is not in a git repository.", tone: "blocked" }]);
});
