#!/usr/bin/env node
'use strict';
const fs = require('fs');
const vm = require('vm');
const assert = require('assert');
const html = fs.readFileSync(require('path').join(__dirname, '../tile_crafter/dialog.html'), 'utf8');
const elements = {};
const context = vm.createContext({
  document: { addEventListener() {}, getElementById(id) { return elements[id] || (elements[id] = {}); } },
  window: { addEventListener() {} }, setTimeout() {}, clearTimeout() {}
});
vm.runInContext(html.match(/<script>([\s\S]*?)<\/script>/)[1], context);
context.setDisplayMm = (id, value) => { elements[id] = { value }; };
const applyColors = context.applyProfileColors;
context.applyProfileColors = () => {};
for (const [name, profile] of Object.entries(context.STONE_PROFILE_DEFAULTS)) {
  context.S.stoneType = name;
  context.applyStoneProfile();
  assert.strictEqual(elements.corner_r.value, profile.bevel, name + ' bevel must reach the UI');
  assert.strictEqual(elements.grout_fill.value, Math.round(profile.fill * 100));
  assert(profile.bevel > 0 && profile.bevel < 10);
}
for (const [name, profile] of Object.entries(context.TILE_PROFILE_DEFAULTS)) {
  if(name === 'grid:0.000') assert.strictEqual(profile.bevel, 0, 'Square Grid has crisp edges');
  else assert(profile.bevel > 0 && profile.bevel < profile.depth * 0.25, name + ' edge scale');
  assert(profile.fill >= 0 && profile.fill < 1);
  if (name !== 'tile_wood_plank') assert(profile.fill >= 0.8, name + ' recessed filled joint');
}
console.log('Surface defaults verification passed (' + Object.keys(context.STONE_PROFILE_DEFAULTS).length + ' stone and ' + Object.keys(context.TILE_PROFILE_DEFAULTS).length + ' tile presets).');

context.applyProfileColors = applyColors;
for (const name of ['refreshColor','setStoneJitterLabel','setReliefLabel','setStoneRoundLabel',
  'setGroutFillLabel','setTerrainLabels','setCornerLabel','setBondSliders',
  'updateLayoutUI','updateProfileRecommendation','updateWorkflowOrder','afterChange',
  'updateSchemeUI','tcCloseOverlay','tcRefresh','highlightRoof','hlSwatch']) context[name] = () => {};
context.S.mode = 'tile';
const defaultsBefore = JSON.stringify(context.TILE_PROFILE_DEFAULTS);
function choose(layout, ratio) { context.selectPat({ dataset: { layout, ratio: ratio || '0' } }); }
function assertProfile(key) {
  const p = context.TILE_PROFILE_DEFAULTS[key];
  for (const [field, prop] of [['tile_w','w'],['tile_h','h'],['depth','depth'],['grout','grout'],['corner_r','bevel']]) {
    assert.strictEqual(elements[field].value, p[prop] || 0, key + ': ' + field);
  }
  assert.deepStrictEqual(Array.from(context.S.tile_rgb), Array.from(p.rgb));
  assert.strictEqual(elements.offset_x.value, 0);
  assert.strictEqual(elements.tex_span.checked, false);
}
choose('grid');
choose('tile_hexagon');
assertProfile('tile_hexagon');
elements.depth.value = 999; elements.offset_x.value = 99;
context.S.tile_rgb = [1,2,3]; elements.tex_span.checked = true;
choose('grid');
assertProfile('grid:0.000');
elements.tile_w.value = 999;
choose('grid');
assertProfile('grid:0.000');
for (const key of Object.keys(context.TILE_PROFILE_DEFAULTS)) {
  const parts = key.split(':');
  choose(parts[0], parts[1]);
  assertProfile(key);
  elements.depth.value = 999;
  choose(parts[0], parts[1]);
  assertProfile(key);
}
assert.strictEqual(JSON.stringify(context.TILE_PROFILE_DEFAULTS), defaultsBefore, 'Built-in defaults stay immutable');
context.S.initializing = true;
elements.depth.value = 77;
context.applyProfileDefaultsIfNeeded();
assert.strictEqual(elements.depth.value, 77, 'Loading saved settings does not reset them');
context.S.initializing = false;

// Exercise the compact picker itself: it must not reapply the previous finish.
const compact = fs.readFileSync(require('path').join(__dirname, '../tile_crafter/redesign.js'), 'utf8');
const start = compact.indexOf('function tcChooseProfile(');
vm.runInContext(compact.slice(start, compact.indexOf('/* Keyboard shortcuts', start)), context);
const buttons = ['grid','tile_hexagon'].map(layout => ({ dataset: { layout, ratio: '0' },
  getAttribute(key) { return key === 'data-layout' ? layout : key === 'data-ratio' ? '0' : null; } }));
context.document.querySelectorAll = () => buttons;
context.S.mode = 'tile';
context.tcChooseProfile('tile_hexagon');
context.S.tile_rgb = [1,2,3]; elements.tex_span.checked = true;
context.tcChooseProfile('grid', '0');
assertProfile('grid:0.000');
context.S.mode = 'roof';
context.selectRoof({ dataset: { roof: 'tile_shake' } });
elements.depth.value = 999;
context.selectRoof({ dataset: { roof: 'tile_slate' } });
context.selectRoof({ dataset: { roof: 'tile_shake' } });
assert.strictEqual(elements.depth.value, context.ROOF_DEFAULTS.tile_shake.depth);
console.log('Profile selection regression passed (revisits, repeated clicks, all tile defaults, compact finish, roof switching and loading guard).');
