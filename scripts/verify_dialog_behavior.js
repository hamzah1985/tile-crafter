#!/usr/bin/env node
'use strict';

// Run the shipped dialog code with a minimal DOM/SketchUp transport. These checks
// exercise Generate validation without starting the UI or constructing geometry.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '../tile_crafter/dialog.html'), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
let checks = 0;
const failures = [];

for (const [unit, factor] of [['mm', 1], ['cm', 0.1], ['m', 0.001], ['in', 1 / 25.4], ['ft', 1 / 304.8]]) {
  for (const depthMm of [0.5, 1, 10]) {
    const elements = {
      grout: { value: 2 * factor }, depth: { value: depthMm * factor }, corner_r: { value: 0 }
    };
    const sent = [];
    const errors = [];
    const context = vm.createContext({
      document: { addEventListener() {}, querySelector() { return { disabled: false }; },
        getElementById(id) { return elements[id]; } },
      window: { addEventListener() {} },
      setTimeout(callback) { callback(); return 1; }, clearTimeout() {},
      sketchup: { generate(payload) { sent.push(JSON.parse(payload)); } }
    });
    vm.runInContext(script, context, { filename: 'dialog.html' });
    Object.assign(context, {
      clearError() {}, invalidVisibleNumbers() { return []; }, stoneSizeMm() { return 250; },
      showError(message) { errors.push(message); }, stopPreview() {}, flushPersist() {},
      showValidationErrors(items) { errors.push(...items.map(item => item.message)); },
      setLoading() {}, updateGenerateButton() {}, setBuildPhase() {},
      buildPayload() { return { depth: depthMm * factor }; }
    });
    Object.assign(context.S, { mode: 'stone', layout: 'grid', mmFactor: factor, busy: false });
    context.generate();
    checks += 1;
    try {
      assert.equal(sent.length, depthMm >= 1 ? 1 : 0);
      assert.equal(errors.length, depthMm >= 1 ? 0 : 1);
    } catch (error) {
      failures.push(`${depthMm} mm stone depth in ${unit}: ${error.message}`);
    }
  }
}

if (failures.length) {
  failures.forEach(failure => console.error(`FAIL: ${failure}`));
  process.exitCode = 1;
} else {
  console.log(`Dialog behavior verification passed (${checks} checks).`);
}
