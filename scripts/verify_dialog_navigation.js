#!/usr/bin/env node
'use strict';

// Exercise the shipped handlers with rendered/hidden radio choices and a small
// SketchUp transport. No browser dependencies or geometry generation required.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '../tile_crafter/dialog.html'), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
let checks = 0;

function harness() {
  const groups = [], elements = {}, timers = new Map(), persisted = [], previews = [];
  let nextTimer = 0;
  const document = {
    activeElement: null,
    addEventListener() {},
    getElementById(id) { return elements[id]; },
    querySelectorAll(selector) {
      if (selector === '[role="radiogroup"]') return groups;
      const all = groups.flatMap(group => group.children);
      if (selector === '.seg-btn') return all.filter(choice => choice.kind === 'seg-btn');
      if (selector === '.pattern-grid .pat-btn') return all.filter(choice => choice.kind === 'pat-btn');
      if (selector === '.mode-card[data-mode-choice]') return [];
      if (selector === '.swatch') return [];
      throw new Error(`Unexpected selector: ${selector}`);
    }
  };
  const context = vm.createContext({
    document,
    window: { addEventListener() {}, getComputedStyle(choice) { return { visibility: choice.visibility }; } },
    setTimeout(callback) { const id = ++nextTimer; timers.set(id, callback); return id; },
    clearTimeout(id) { timers.delete(id); },
    sketchup: {
      persist(payload) { persisted.push(JSON.parse(payload)); },
      preview(payload) { previews.push(JSON.parse(payload)); }
    }
  });
  vm.runInContext(script, context, { filename: 'dialog.html' });

  function group(kind, options) {
    const group = {
      children: [],
      getAttribute(name) { return name === 'role' ? 'radiogroup' : null; },
      querySelectorAll(selector) {
        assert.equal(selector, '.pat-btn,.seg-btn');
        return this.children;
      }
    };
    groups.push(group);
    group.children = options.map((option, index) => {
      const classes = new Set([kind]);
      if (option.selected) classes.add(kind === 'pat-btn' ? 'sel' : 'seg-sel');
      const attributes = {};
      if (option.ariaDisabled) attributes['aria-disabled'] = 'true';
      return {
        name: option.name || String(index), kind, parentNode: group, tabIndex: 0,
        disabled: !!option.disabled, rendered: option.rendered !== false,
        visibility: option.visibility || 'visible', clicks: 0,
        classList: { contains(name) { return classes.has(name); } },
        getAttribute(name) { return attributes[name] || null; },
        setAttribute(name, value) { attributes[name] = value; },
        removeAttribute(name) { delete attributes[name]; },
        getClientRects() { return this.rendered ? [{}] : []; },
        focus() { document.activeElement = this; },
        click() { this.clicks += 1; }
      };
    });
    return group.children;
  }

  function press(choice, key) {
    let prevented = false;
    context.navigateRadioChoice({ target: choice, key, preventDefault() { prevented = true; } });
    return prevented;
  }
  function flushTimers() {
    const pending = Array.from(timers.values());
    timers.clear();
    pending.forEach(callback => callback());
  }
  return { context, document, elements, persisted, previews, group, press, flushTimers };
}

// A grid with a custom bond has no selected profile, but must retain a Tab entry.
{
  const h = harness(), choices = h.group('pat-btn', [{}, {}, {}]);
  h.context.syncPressedStates();
  assert.deepEqual(choices.map(choice => choice.tabIndex), [0, -1, -1]);
  assert.ok(choices.every(choice => choice.getAttribute('aria-checked') === 'false'));
  choices[2].focus();
  h.context.syncPressedStates();
  assert.deepEqual(choices.map(choice => choice.tabIndex), [-1, -1, 0]);
  checks += 1;
}

// Selected values retain priority; inactive, hidden and disabled values cannot
// strand keyboard focus, including an inactive selected color scheme.
for (const kind of ['pat-btn', 'seg-btn']) {
  const h = harness();
  const selected = h.group(kind, [{}, { selected: true }, {}]);
  const unavailable = h.group(kind, [
    { selected: true, rendered: false }, { disabled: true }, { ariaDisabled: true },
    { visibility: 'hidden' }, {}, {}
  ]);
  const hidden = h.group(kind, [{ rendered: false }, { rendered: false }]);
  h.context.syncPressedStates();
  assert.deepEqual(selected.map(choice => choice.tabIndex), [-1, 0, -1]);
  assert.deepEqual(unavailable.map(choice => choice.tabIndex), [-1, -1, -1, -1, 0, -1]);
  assert.deepEqual(hidden.map(choice => choice.tabIndex), [-1, -1]);
  checks += 1;
}

// Profile and color-scheme navigation share Home/End and wrapping arrow behavior.
for (const kind of ['pat-btn', 'seg-btn']) {
  const h = harness(), choices = h.group(kind, [
    {}, { rendered: false }, { disabled: true }, { ariaDisabled: true },
    { visibility: 'hidden' }, {}, {}
  ]);
  const first = choices[0], middle = choices[5], last = choices[6];
  for (const [from, key, expected] of [
    [middle, 'Home', first], [first, 'End', last],
    [last, 'ArrowRight', first], [first, 'ArrowLeft', last],
    [first, 'ArrowDown', middle], [middle, 'ArrowUp', first]
  ]) {
    const oldClicks = expected.clicks;
    assert.equal(h.press(from, key), true);
    assert.equal(h.document.activeElement, expected);
    assert.equal(expected.clicks, oldClicks + 1);
    checks += 1;
  }
  assert.equal(h.press(first, 'PageDown'), false);
  assert.equal(h.press(choices[2], 'Home'), false);
  assert.ok(choices.slice(1, 5).every(choice => choice.clicks === 0));
  checks += 1;
}

// Reshuffle persists without a target, and updates a live preview without
// replacing existing geometry. Keep the real afterChange and debounce handlers.
for (const selected of [false, true]) {
  const h = harness();
  let generated = 0;
  h.elements.shape_seed = { value: 42 };
  const uiOnly = [
    'clearError', 'updateOrientButtons', 'updateOrientVisibility', 'highlightPreset',
    'updateOffsetRanges', 'updateGroutFillState', 'updateSelStatus', 'updateGenerateButton',
    'updateJointUI', 'updateEdgeProfileUI', 'updateAppearanceUI', 'updateTerrainFootprintUI',
    'updateAdvancedVisibility', 'updateQualitativeLabels', 'updateProfileRecommendation',
    'syncPressedStates'
  ];
  uiOnly.forEach(name => { h.context[name] = function() {}; });
  h.context.generate = function() { generated += 1; };
  h.context.validationErrors = function() { return []; };
  h.context.buildPayload = function() { return { stone_seed: h.context.S.stoneSeed }; };
  Object.assign(h.context.S, {
    stoneSeed: 42, faceCount: selected ? 1 : 0, generated: selected,
    preview: selected, initializing: false, busy: false, dirty: false, editRevision: 0
  });
  vm.runInContext('Math.random = function(){ return 0.25; };', h.context);
  h.context.reshuffleStone();
  h.flushTimers();
  assert.equal(h.context.S.stoneSeed, 500000000);
  assert.equal(h.elements.shape_seed.value, 500000000);
  assert.equal(h.context.S.editRevision, 1);
  assert.equal(h.context.S.dirty, selected);
  assert.deepEqual(h.persisted, [{ stone_seed: 500000000 }]);
  assert.deepEqual(h.previews, selected ? [{ stone_seed: 500000000 }] : []);
  assert.equal(generated, 0);
  checks += 1;
}

console.log(`Dialog navigation verification passed (${checks} checks).`);
