// Runs the real editor and extension with a small simulated DOM and clock.
// There is no live WebKit window, IPC port, camera, clipboard or conversation.
'use strict';
const fs = require('node:fs');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const path = require('node:path');
const read = name => fs.readFileSync(path.join(__dirname, '..', name), 'utf8');
const editor = read('plugin/redbox_editor.js');
const overlay = read('Resources/redbox_gaze.js');

let now = 1000, serial = 0, overControl = false;
const timers = new Map(), listeners = new Map(), messages = [];
const fire = (name, e) => (listeners.get(name) || []).slice().forEach(fn => fn(e));
function advance(ms) {
  now += ms;
  for (const [k, t] of timers) {
    if (t.deadline <= now) { timers.delete(k); t.fn(); }
  }
}
class Node {
  constructor() {
    this.children = [];
    this.style = {};
    this.hidden = true;
    this.classList = new Set();
    this.classList.contains = key => this.classList.has(key);
  }
  append(...elements) {
    elements.forEach(el => { el.parent = this; this.children.push(el); });
  }
  remove() { this.parent.children = this.parent.children.filter(node => node !== this); }
  getContext() { return {}; }
  closest() { return null; }
}
const elements = new Map();
const document = {
  body: new Node(), hidden: false,
  addEventListener() {},
  createElement() { return new Node(); },
  querySelector(selector) {
    if (!elements.has(selector)) elements.set(selector, new Node());
    return elements.get(selector);
  },
  elementFromPoint() { return this.querySelector(overControl ? '#tools' : '#stage'); },
};
const window = {
  webkit: { messageHandlers: { annotation: { postMessage: m => messages.push(m.type) } } },
  addEventListener(name, fn) {
    const list = listeners.get(name) || []; list.push(fn); listeners.set(name, list);
  },
  removeEventListener(name, fn) {
    listeners.set(name, listeners.get(name).filter(v => v !== fn));
  },
};
const context = vm.createContext({
  document, window, Image: class {}, innerWidth: 1200, innerHeight: 700,
  performance: { now: () => now },
  setTimeout(fn, delay) { timers.set(++serial, { fn, deadline: now + delay }); return serial; },
  clearTimeout(id) { timers.delete(id); },
});
const run = src => vm.runInContext(src, context);
const press = (key, modifiers = {}) => {
  let captured = false;
  fire('keydown', { key, code: key === 'g' ? 'KeyG' : key, ...modifiers,
    preventDefault() { captured = true; }, stopImmediatePropagation() {} });
  return captured;
};
run(editor);
const original = new Map([...listeners].map(([event, fns]) => [event, fns.slice()]));
assert.equal(run(overlay), false, 'uninitialized editor');
run(`
  W = 1800; H = 1200; S = 2; F = { x:100, y:50, r:2 };
  sync = () => {}; queue = () => {};
  const renderRedbox = () => {};
  vision = [{x:700,y:470,w:200,h:60,kind:'text'}];
  edges = () => [[690,430,220,160]];
`);
assert.equal(run(overlay), true);
const focus = () => document.body.children[0].children[0];
const look = (steady = true) => window.redboxGaze.update(500/1200,300/700,60,steady);
const count = () => run('items.length');
look(false);
assert(focus().hidden && !press('g'), 'saccade');
look();
assert(!focus().hidden && count() === 0, 'looking does not draw');
assert.equal(focus().style.left, '445px', 'scaled and translated');
assert.equal(focus().style.top, '265px');
assert.equal(run('snapshot().includes("redbox-eye-layer")'), false);
for (const flag of ['metaKey','ctrlKey','altKey','isComposing']) {
  assert.equal(press('g', { [flag]: true }), false);
}
assert(!press('Enter') && !press('Escape'), 'leave the original flow available');
press('g', { repeat: true });
assert.equal(count(), 0);
assert(press('Tab'));
assert.equal(focus().style.left, '450px');
assert(press('Tab', { shiftKey: true }));
assert.equal(focus().style.left, '445px');
assert(press('g'));
assert(!press('g') && count() === 1);
assert.equal(run('items[0].color'), '#ff302a');
assert.equal(run('items[0].fill'), false);
assert.equal(run('items[0].x'), 690);
assert.equal(run('items[0].w'), 220);
advance(750); look(); press('g');
assert.equal(count(), 1, 'duplicate avoided');
run('undo()'); assert.equal(count(), 0);
run('undo(true)'); assert.equal(count(), 1);
run('undo()'); assert.equal(count(), 0);
advance(750);
for (const state of ['locked','ocrBusy','entry','drag','document.hidden','!styles.hidden']) {
  const inverted = state.startsWith('!'), key = state.replace('!', '');
  run(key + ' = ' + !inverted);
  look(); assert(!press('g') && focus().hidden, state);
  run(key + ' = ' + inverted);
}
overControl = true; look(); assert(!press('g')); overControl = false;
for (const coords of [[0,0], [1.1,0.5], [0.4,NaN], [Infinity,0.45]]) {
  window.redboxGaze.update(...coords, 60, true); assert(!press('g'));
}
look(); fire('pointermove', {}); look(); assert(!press('g'));
advance(500); look(); advance(281); assert(!press('g'), 'stale');
advance(10); assert(focus().hidden);
look(); window.redboxGaze.waiting(); assert(!press('g'));
run('auto = false');
window.redboxGaze.update(101/1200,51/700,110,true);
assert.equal(focus().style.left, '100px');
assert(press('g')); assert.equal(run('items[0].x + items[0].y'), 0);
assert(run('items[0].w <= W && items[0].h <= H'));
assert.equal(run(overlay), true);
assert.equal(document.body.children.length, 1, 'idempotent install');
assert.equal(listeners.get('keydown').length, 1);
advance(3600);
assert.equal(window.redboxGaze, undefined);
assert.equal(document.body.children.length, 0);
assert.deepEqual(new Map([...listeners].filter(([_, handlers]) => handlers.length)), original, 'original listeners preserved');
assert.equal(timers.size, 0);
assert(messages.every(m => ['active', 'ready'].includes(m)), 'no export, send or clipboard');
console.log('PASS editor, Retina coordinates, fixation, keyboard, undo, blocked states, timeouts and teardown');
