// Stand-in for herdr-app's "gpui-kit" and "gpui-base": builds a plain tree a
// test can search and click, and paints nothing. Every call returns the
// element and records:
//   id(x)            -> el.key
//   child / children -> el.kids
//   tooltip(text)    -> el.tip
//   when(cond, fn)   -> fn(el) when cond is truthy
//   on_*(…, fn)      -> el.on[name] = fn (its last argument), e.g. el.on.on_click;
//                       one given a button first is also el.on[`${name}_${button}`],
//                       e.g. el.on.on_mouse_down_right (a mod calling that name
//                       fails, as in the app)
//   transition(p, x) -> el.style.transition[p] = x
//   any other style  -> el.style[name] = its argument (an array of them when
//                       more than one), the last call's, e.g. el.style.h

const RECORDED = {
  id(el, id) {
    el.key = id;
  },
  child(el, c) {
    el.kids.push(c);
  },
  children(el, cs) {
    el.kids.push(...cs);
  },
  tooltip(el, text) {
    el.tip = text;
  },
  transition(el, property, policy) {
    (el.style.transition ??= {})[property] = policy;
  },
};

function element(kind, arg) {
  const el = { kind, arg, key: null, kids: [], on: {}, style: {} };
  const proxy = new Proxy(el, {
    get(target, name) {
      if (name in target) return target[name];
      if (typeof name !== "string") return undefined;
      if (name === "when") return (cond, fn) => (cond ? fn(proxy) : proxy);
      return (...args) => {
        if (RECORDED[name]) RECORDED[name](target, ...args);
        else if (/^on_mouse_(down|up)_(left|middle|right)$/.test(name)) throw new Error(`unknown element method \`${name}\``);
        else if (name.startsWith("on_")) {
          target.on[name] = args.at(-1);
          if (typeof args[0] === "string") target.on[`${name}_${args[0]}`] = args.at(-1);
        } else target.style[name] = args.length > 1 ? args : args[0];
        return proxy;
      };
    },
  });
  return proxy;
}

export class View {}
export const div = () => element("div");
export const v_flex = () => element("v_flex");
export const h_flex = () => element("h_flex");
export const svg = (path) => element("svg", path);
export const image = (path) => element("image", path);
// A text field's state: keeps its text and its handlers. `type(text, cx)`
// and `submit(cx)` are for tests: they act as a person typing and pressing
// Enter would.
export const InputState = {
  new: ({ value = "" } = {}) => {
    const handlers = {};
    let text = value;
    return {
      value: () => text,
      set_value: (next) => { text = next; },
      set_selected_range() {},
      focus() {},
      blur() {},
      on: (event, fn) => { handlers[event] = fn; return true; },
      type(next, cx) { text = next; handlers.change?.({}, cx); },
      submit(cx) { handlers.submit?.({}, cx); },
    };
  },
};
export const Input = { new: () => element("input") };
export const ScrollHandle = { new: () => ({ scroll_to_item() {}, offset: () => ({ x: 0, y: 0 }), content_size: () => ({ width: 0, height: 0 }), viewport_size: () => ({ width: 0, height: 0 }) }) };

/** The element with `id` under `root` (depth first), or null. */
export function find(root, id) {
  if (!root || typeof root !== "object") return null;
  if (root.key === id) return root;
  for (const c of root.kids ?? []) {
    const found = find(c, id);
    if (found) return found;
  }
  return null;
}
