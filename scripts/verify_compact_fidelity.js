#!/usr/bin/env node
'use strict';

// Guard the approved design source against drift. This checks the complete
// static shell/SVG markup and base CSS; browser comparisons still verify the
// rendered result and dynamic controls with real SketchUp settings.
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const root = path.join(__dirname, '..');
const read = name => fs.readFileSync(path.join(root, name), 'utf8');
const sha = value => crypto.createHash('sha256').update(value).digest('hex');
const mockup = read('mockups/tile-crafter-compact.html').replace(/\r\n/g, '\n');
const adapter = read('tile_crafter/redesign.js');
const css = read('tile_crafter/redesign.css').replace(/\r\n/g, '\n');
let checks = 0;

function check(label, verify) {
  try { verify(); checks++; }
  catch (error) { throw new Error(label + ': ' + error.message); }
}
function capture(source, expression, label) {
  const match = source.match(expression);
  assert.ok(match, 'Cannot locate ' + label);
  return match[1];
}
function between(source, start, end, label) {
  const from = source.indexOf(start);
  const to = source.indexOf(end, from + start.length);
  assert.ok(from >= 0 && to > from, 'Cannot locate ' + label);
  return source.slice(from, to);
}

const referenceShell = capture(mockup, /(<section class="app"[^>]*>[\s\S]*?<\/section>)/, 'mockup shell');
const referenceCss = capture(mockup, /<style>([\s\S]*?)<\/style>/, 'mockup style').trim();
const actualShell = JSON.parse(capture(adapter, /\bvar SHELL=("(?:[^"\\]|\\.)*");/, 'adapter SHELL'));
const hostMarker = '/* Host the 352 px concept edge-to-edge in SketchUp\'s HtmlDialog content area. */';
assert.ok(css.includes(hostMarker), 'Keep SketchUp host overrides separate from the approved base CSS.');
const actualBaseCss = css.slice(0, css.indexOf(hostMarker)).trim();

// These hashes seal the approved reference. A future deliberate redesign needs
// an explicit new design baseline; editing the mockup to hide drift must fail.
check('approved mockup shell is unchanged', () => {
  // User-approved official Placed tile SVG; only the brand asset URL changed.
  assert.equal(sha(referenceShell), 'cf8389ad8db0d436aa702bb653ce8d992117817b5248e6643cab515753036b12');
});
check('approved mockup CSS is unchanged', () => {
  assert.equal(sha(referenceCss), 'fea60c132e379e1015bcac82036896e3594388984743ac7ead6c5ec3dc520b9d');
});
check('production shell matches the mockup including icons and layout', () => {
  const withoutReleaseStamp = source => source.replace(/\?v=[^"\s]+/g, '?v=release');
  assert.equal(sha(withoutReleaseStamp(actualShell)), sha(withoutReleaseStamp(referenceShell)));
});
check('production base CSS matches every mockup design rule', () => {
  assert.equal(sha(actualBaseCss), sha(referenceCss));
});

// Surface icons are injected at runtime, so they are not included in SHELL.
// Evaluate only their pure construction helpers; no application code executes.
const referenceIconSource = between(mockup, 'const icon=', 'const modeNames=', 'mockup surface icons');
const actualIconSource = between(adapter, 'function tcIcon(', 'function tc$(', 'production surface icons');
const referenceIcons = JSON.parse(vm.runInNewContext(referenceIconSource + '\nJSON.stringify(icons);', {}, { timeout: 1000 }));
const actualIcons = JSON.parse(vm.runInNewContext(actualIconSource + '\nJSON.stringify(tcModeIcons);', {}, { timeout: 1000 }));
check('all six runtime surface icons match the mockup SVGs', () => {
  assert.deepEqual(Object.keys(actualIcons).sort(), ['panel', 'road', 'roof', 'stone', 'terrain', 'tile']);
  assert.deepEqual(actualIcons, referenceIcons);
});
check('original UI backup is preserved byte for byte', () => {
  const backup = fs.readFileSync(path.join(root, 'mockups/original-ui/dialog.html'));
  assert.equal(sha(backup), 'e71cfeedcde0df8166650353fb1fd142a4a42226187234bae385a50e10e6bcd2');
});

console.log('Compact design fidelity verification passed (' + checks + ' checks; shell, base CSS, six surface icons, original backup).');
