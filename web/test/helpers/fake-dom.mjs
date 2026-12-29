// Just enough of a DOM to run main.js: elements with children, text, attributes and listeners.
class Node {
  constructor(tag) { Object.assign(this, { tag, kids: [], attrs: {}, dataset: {}, on: {}, own: '', value: '', disabled: false }); }
  append(...kids) { this.kids.push(...kids); }
  removeChild(kid) { this.kids.splice(this.kids.indexOf(kid), 1); }
  get firstChild() { return this.kids[0] ?? null; }
  setAttribute(k, v) { this.attrs[k] = v; }
  addEventListener(type, fn) { (this.on[type] ??= []).push(fn); }
  get textContent() { return this.own + this.kids.map((k) => k.textContent ?? String(k)).join(' '); }
  set textContent(s) { this.own = s; this.kids = []; }
  /** Run the click listeners and wait for them; a disabled element ignores clicks, as in a browser. */
  async click() { if (!this.disabled) await Promise.all((this.on.click ?? []).map((fn) => fn({ target: this, preventDefault() {} }))); }
  all(tag) { return [...(this.tag === tag ? [this] : []), ...this.kids.flatMap((k) => (k.all ? k.all(tag) : []))]; }
}

export function fakeDom() {
  const byId = new Map();
  return {
    createElement: (tag) => new Node(tag),
    querySelector: (s) => byId.get(s) ?? byId.set(s, new Node(s)).get(s),
  };
}
