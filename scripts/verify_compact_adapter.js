#!/usr/bin/env node
'use strict';

// Exercise the shipped compact bindings against the actual legacy payload
// builder without a browser or SketchUp installation.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const dir = path.join(__dirname, '../tile_crafter');
const html = fs.readFileSync(path.join(dir, 'dialog.html'), 'utf8');
const legacy = html.match(/<script>([\s\S]*?)<\/script>/)[1];
const compact = fs.readFileSync(path.join(dir, 'redesign.js'), 'utf8');
let checks = 0;

function compactFunction(name) {
  const start = compact.indexOf('function ' + name + '(');
  assert.notEqual(start, -1, 'Missing compact function: ' + name);
  const end = compact.indexOf('\nfunction ', start + 1);
  assert.notEqual(end, -1, 'Cannot locate end of compact function: ' + name);
  return compact.slice(start, end);
}

function harness() {
  const elements = {};
  for (const tag of html.match(/<input\b[^>]*>/g) || []) {
    const attr = name => (tag.match(new RegExp('\\b' + name + '="([^"]*)"')) || [])[1];
    const id = attr('id');
    if (id) elements[id] = {
      id, value: attr('value') || '', type: attr('type') || 'text', min: attr('min') || '',
      max: attr('max') || '', checked: /\bchecked\b/.test(tag), dispatchEvent() {}
    };
  }
  const document = { addEventListener() {}, querySelectorAll() { return []; },
    getElementById(id) { return elements[id]; } };
  const context = vm.createContext({ document, setTimeout() {}, clearTimeout() {},
    Event: function(type) { this.type = type; } });
  context.window = context;
  context.addEventListener = () => {};
  vm.runInContext(legacy, context, { filename: 'dialog.html' });
  for (const name of ['tc$', 'tcEsc', 'tcLegacy', 'tcNum', 'tcBool', 'tcBindValue', 'tcNumBox', 'tcDispatch', 'tcSetBinding', 'tcSetRange', 'tcCompactFieldRelevant']) {
    vm.runInContext(compactFunction(name), context, { filename: 'redesign.js:' + name });
  }
  Object.assign(context, { afterChange() {}, onPanelBevel() {}, onStoneSize() {},
    onSeedEdit() { context.S.stoneSeed = Number(elements.shape_seed.value); },
    setBondSliders() {}, tcRenderSettings() {}, tcDraw() {} });
  function field(id, value) { return elements[id] = { id, value: String(value) }; }
  return { context, elements, field };
}

// Selecting a tagged surface group reports no raw faces, but must still expose
// Remove. It must remain usable without Load or valid generation dimensions.
{
  const { context: c } = harness();
  const button = () => ({ hidden: true, disabled: false, textContent: '',
    setAttribute() {}, classList: { toggle() {} },
    querySelector() { return { textContent: '' }; } });
  const controls = { generate: button(), 'remove-surface': button() };
  c.tc$ = id => controls[id] || null;
  c.root = { querySelector() { return null; } };
  c.tcApp = { classList: { toggle() {} } };
  c.tcCompactInputErrors = () => [];
  c.tcIsCurb = c.tcIsJointed = () => false;
  c.updateSelStatus = c.updateTerrainFootprintUI = c.updateGenerateButton = () => {};
  vm.runInContext(compactFunction('tcSyncButtons'), c);
  c.S.mode = 'tile';
  c.setFaceCount(0, 0, 0, true);
  c.tcSyncButtons();
  assert.equal(controls['remove-surface'].hidden, false);
  assert.equal(controls['remove-surface'].disabled, false);
  assert.equal(controls.generate.disabled, true);
  c.S.busy = true;
  c.tcSyncButtons();
  assert.equal(controls['remove-surface'].disabled, true);
  c.S.busy = false;
  c.setFaceCount(0, 0, 0, false);
  c.tcSyncButtons();
  assert.equal(controls['remove-surface'].hidden, true);
  checks++;
}

// Compact numeric fields must gate actions while the user is midway through
// clearing or replacing a value. Otherwise the hidden legacy input retains an
// older number and Generate can silently use stale dimensions.
{
  const { context: c } = harness();
  const field = {
    id: 'tc-f-tile_w', value: '',
    getAttribute(name) { return name === 'data-bind' ? 'tile_w' : name === 'aria-label' ? 'Width' : null; },
    validity: { valid: true }
  };
  c.root = { querySelectorAll(selector) {
    assert.equal(selector, 'input[data-bind]');
    return [field];
  } };
  vm.runInContext(compactFunction('tcCompactInputErrors'), c, { filename: 'redesign.js:tcCompactInputErrors' });
  const errors = c.tcCompactInputErrors();
  assert.equal(errors.length, 1);
  assert.equal(errors[0].id, 'tile_w');
  checks++;
}

// A tab switch removes the invalid field from the compact DOM; the remembered
// scope error must still gate Generate and live Preview until it is corrected.
{
  const { context: c } = harness();
  vm.runInContext(compactFunction('tcCompactInputErrors'), c, { filename: 'redesign.js:tcCompactInputErrors' });
  c.root = { querySelectorAll() { return []; } };
  c.tcInvalidCompactFields = {
    'tile|grid|tile_w': { bind: 'tile_w', raw: '', label: 'Width' }
  };
  assert.equal(c.tcCompactInputErrors().length, 1);
  assert.equal(c.tcCompactInputErrors()[0].id, 'tile_w');
  checks++;
}

// A remembered error must stop blocking when its conditional field is no longer
// applicable on the same tab, while still blocking from another tab until it is
// corrected. This covers Wainscot height and standalone terrain size behavior.
{
  const { context: c } = harness();
  vm.runInContext(compactFunction('tcCompactInputErrors'), c, { filename: 'redesign.js:tcCompactInputErrors' });
  c.root = { querySelectorAll() { return []; } };
  c.tcInvalidCompactFields = {
    'tile|grid|tile_w': { bind: 'tile_w', raw: '', label: 'Width', tab: 'layout' }
  };
  c.tcTab = 'layout';
  assert.equal(c.tcCompactInputErrors().length, 0);
  c.tcTab = 'material';
  assert.equal(c.tcCompactInputErrors().length, 1);
  checks++;
}

// Selection-driven fields follow the same rule even when SketchUp changes the
// selection while another compact tab is open.
{
  const { context: c } = harness();
  vm.runInContext(compactFunction('tcCompactInputErrors'), c, { filename: 'redesign.js:tcCompactInputErrors' });
  c.root = { querySelectorAll() { return []; } };
  c.S.mode = 'terrain';
  c.S.faceCount = 1;
  c.tcInvalidCompactFields = {
    'terrain|terrain_rolling|terrain_size': { bind: 'terrain_size', raw: '', label: 'Patch size', tab: 'layout' }
  };
  c.tcTab = 'material';
  assert.equal(c.tcCompactInputErrors().length, 0);
  checks++;
}

// Panel details must write the field the real Ruby payload reads.
{
  const { context: c, elements } = harness();
  c.S.mode = 'panel';
  c.tcSetBinding('panel_bevel', 7.5, 'number-commit');
  assert.equal(c.buildPayload().corner_r, 7.5);
  c.tcSetBinding('panel_edge', 'bullnose', 'segment');
  assert.equal(c.buildPayload().round_edge, true);
  c.tcSetBinding('panel_edge', 'crisp', 'segment');
  assert.equal(c.buildPayload().corner_r, 0);
  assert.equal(elements.panel_round.checked, false);
  checks++;
}

// A numeric edit moves the slider immediately but does not destroy a partial
// number. Committing it displays the effective, clamped legacy value.
{
  const { context: c, field, elements } = harness();
  const box = field('tc-f-shade_count', 99), slider = field('tc-r-shade_count', 1);
  c.tcSetBinding('shade_count', 99, 'number');
  assert.equal(Number(elements.shade_count.value), 12);
  assert.equal(Number(slider.value), 12);
  assert.equal(Number(box.value), 99);
  c.tcSetBinding('shade_count', 99, 'number-commit');
  assert.equal(Number(box.value), 12);
  checks++;
}

// Slider and numeric bond controls share percentages; the payload keeps ratios.
{
  const { context: c, field } = harness();
  const box = field('tc-f-offset_ratio', 0), slider = field('tc-r-offset_ratio', 37);
  slider.getAttribute = name => name === 'data-range-bind' ? 'offset_ratio' : null;
  c.tcSetRange(slider);
  assert.equal(c.S.offset_ratio, 0.37);
  assert.equal(Number(box.value), 37);
  c.tcSetBinding('offset_ratio', 150, 'number-commit');
  assert.equal(c.S.offset_ratio, 1);
  assert.equal(Number(box.value), 100);
  assert.equal(Number(slider.value), 100);
  checks++;
}

// A zero joint width is a number, never a grout color assignment.
{
  const { context: c, elements } = harness();
  const color = JSON.stringify(c.S.grout_rgb);
  c.tcSetBinding('grout', 0, 'number-commit');
  assert.equal(Number(elements.grout.value), 0);
  assert.equal(c.buildPayload().grout, 0);
  assert.equal(JSON.stringify(c.S.grout_rgb), color);
  checks++;
}

// Physical stone size survives project unit conversion, including sizes whose
// relative slider percentage is fractional (300 mm is 45.4545…%).
for (const [unit, factor, decimals] of [['mm', 1, 1], ['cm', 0.1, 2], ['m', 0.001, 4], ['in', 1 / 25.4, 4], ['ft', 1 / 304.8, 5]]) {
  const { context: c } = harness();
  Object.assign(c.S, { mode: 'stone', unit, mmFactor: factor, decimals });
  c.tcSetBinding('stone_scale_mm', 300 * factor, 'number-commit');
  assert.ok(Math.abs(c.stoneSizeMm() - 300) < 1e-8, unit + ': stone dimension was rounded by the relative slider');
  assert.ok(Math.abs(c.buildPayload().stone_scale - 300 * factor) < 1e-8, unit + ': wrong stone payload');
  const min = Number(c.tcNumBox('tile_w', unit, 1, null, 'any', 'Width').match(/ min="([^"]+)"/)[1]);
  assert.equal(min, factor, unit + ': minimum must represent 1 mm');
  const panelMin = Number(c.tcNumBox('panel_member_w', unit, 1, null, 'any', 'Board width').match(/ min="([^"]+)"/)[1]);
  assert.equal(panelMin, 5 * factor, unit + ': panel minimum must represent 5 mm');
  checks++;
}

// The panel-level fallback handles arrows even when the preview was never
// clicked, while text fields and normal button activation remain untouched.
{
  const { context: c, elements } = harness();
  vm.runInContext(compactFunction('tcHandlePreviewShortcut'), c, { filename: 'redesign.js:tcHandlePreviewShortcut' });
  vm.runInContext(compactFunction('tcGlobalShortcutKeydown'), c, { filename: 'redesign.js:tcGlobalShortcutKeydown' });
  elements.overlay = { hidden: true };
  c.root = { contains() { return true; }, closest() { return null; } };
  c.tc$ = id => id === 'overlay' ? elements.overlay : undefined;
  let layoutDirection = null;
  c.tcCycleLayout = direction => { layoutDirection = direction; };
  c.tcCycleMode = () => {};
  c.tcNudgeAlignment = () => {};
  c.tcDraw = () => {};
  c.tcSyncToast = () => {};
  c.tcPatternPicker = () => {};
  c.tcRotation = 0;
  const panelEvent = {
    key: 'ArrowRight', target: c.root, defaultPrevented: false,
    preventDefault() { this.defaultPrevented = true; }, stopPropagation() {}
  };
  c.tcGlobalShortcutKeydown(panelEvent);
  assert.equal(layoutDirection, 1);
  assert.equal(panelEvent.defaultPrevented, true);

  const inputEvent = {
    key: 'ArrowRight', target: { tagName: 'INPUT' }, defaultPrevented: false,
    preventDefault() { this.defaultPrevented = true; }, stopPropagation() {}
  };
  c.tcGlobalShortcutKeydown(inputEvent);
  assert.equal(inputEvent.defaultPrevented, false);

  const buttonEvent = {
    key: 'Enter', target: { tagName: 'BUTTON', closest(selector) { return /button,a,summary/.test(selector) ? {} : null; } }, defaultPrevented: false,
    preventDefault() { this.defaultPrevented = true; }, stopPropagation() {}
  };
  c.tcGlobalShortcutKeydown(buttonEvent);
  assert.equal(buttonEvent.defaultPrevented, false);
  checks++;
}

// Preview keyboard shortcuts work from the canvas and from the non-editing
// parts of the compact panel, while the settings entry point stays discoverable.
assert.match(compact, /function tcCycleMode\(direction\)/);
assert.match(compact, /function tcCycleLayout\(direction\)/);
assert.match(compact, /function tcNudgeAlignment\(dx,dy\)/);
assert.match(compact, /function tcHandlePreviewShortcut\(event\)/);
assert.match(compact, /function tcPreviewKeydown\(event\)/);
assert.match(compact, /function tcGlobalShortcutKeydown\(event\)/);
assert.match(compact, /tc\$\('surface'\)\.addEventListener\('keydown',tcPreviewKeydown\)/);
assert.match(compact, /document\.addEventListener\('keydown',tcGlobalShortcutKeydown\)/);
assert.match(compact, /function tcEnsureSettingsButton\(\)/);
assert.match(compact, /id='settings-open'/);
assert.match(compact, /function tcSettingsPicker\(\)/);
assert.match(compact, /function tcShortcutBlock\(\)/);
assert.match(compact, /function tcThemeBlock\(/);
assert.match(compact, /function tcApplyTheme\(theme,persist\)/);
assert.match(compact, /tile-crafter-theme/);
assert.match(compact, /data-theme/);
assert.match(compact, /Cycle layouts and patterns/);
assert.match(compact, /Cycle surface styles/);
assert.match(compact, /Adjust grid alignment · 5%/);
assert.match(compact, /Open pattern library/);
assert.match(compact, /Surface style:/);
assert.match(compact, /Layout:/);
assert.match(compact, /input\.preset-name/);
assert.match(compact, /function tcCompactInputErrors\(\)/);
assert.match(compact, /window\.tcCompactInputErrors=tcCompactInputErrors/);
assert.match(html, /typeof window\.tcCompactInputErrors==='function'/);
assert.match(html, /Preview paused · correct invalid settings/);
checks++;

console.log('Compact adapter verification passed (' + checks + ' checks).');
