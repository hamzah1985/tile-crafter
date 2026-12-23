#!/usr/bin/env node
'use strict';

// Run the shipped validation and preview handlers against a small DOM. The
// assertions describe correction and preview behavior, including hidden modes.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '../tile_crafter/dialog.html'), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
let checks = 0;

function harness(factor = 1) {
  let document;
  function element(tagName, id, parent) {
    const attributes = {}, classes = new Set();
    const node = {
      id: id || '', tagName: tagName.toUpperCase(), parentNode: null, children: [],
      style: {}, computed: {}, disabled: false, textContent: '', open: false,
      classList: {
        add(name) { classes.add(name); }, remove(name) { classes.delete(name); },
        contains(name) { return classes.has(name); }
      },
      getAttribute(name) { return Object.prototype.hasOwnProperty.call(attributes, name) ? attributes[name] : null; },
      setAttribute(name, value) { attributes[name] = String(value); },
      removeAttribute(name) { delete attributes[name]; },
      appendChild(child) {
        if (child.parentNode) child.parentNode.removeChild(child);
        child.parentNode = this; this.children.push(child); return child;
      },
      removeChild(child) { this.children.splice(this.children.indexOf(child), 1); child.parentNode = null; },
      closest(selector) {
        const names = selector.split(',').map(name => name.replace(/^\./, ''));
        for (let current = this; current; current = current.parentNode) {
          if (names.some(name => current.classList.contains(name))) return current;
        }
        return null;
      },
      focus() { document.activeElement = this; },
      scrollIntoView() {},
      getBoundingClientRect() { return { top: this.top || 400, height: 30 }; }
    };
    if (parent) parent.appendChild(node);
    return node;
  }
  const body = element('body'), scroller = element('main', 'dialog_scroll', body);
  scroller.scrollTop = 0; scroller.clientHeight = 600; scroller.getBoundingClientRect = () => ({ top: 0 });
  const header = element('div', '', scroller);
  header.classList.add('sticky-top'); header.computed.position = 'sticky'; header.offsetHeight = 100;
  const errorBanner = element('div', 'err-banner', body), okBanner = element('div', 'ok-banner', body);
  element('div', 'gen_help', body);
  errorBanner.style.display = 'none'; okBanner.style.display = 'none';
  function allNodes() {
    const nodes = [];
    function visit(node) { nodes.push(node); node.children.forEach(visit); }
    visit(body); return nodes;
  }
  document = {
    body, activeElement: null, addEventListener() {},
    createElement(tagName) { return element(tagName); },
    getElementById(id) { return allNodes().find(node => node.id === id) || null; },
    querySelectorAll(selector) {
      if (selector === 'input[type="number"]') return allNodes().filter(node => node.type === 'number');
      if (selector === '[data-field-error]') return allNodes().filter(node => node.getAttribute('data-field-error'));
      throw new Error(`Unexpected selector: ${selector}`);
    },
    querySelector(selector) {
      if (selector === '.sticky-top') return header;
      const label = selector.match(/^label\[for="([^"]+)"\]$/);
      if (label) return allNodes().find(node => node.tagName === 'LABEL' && node.getAttribute('for') === label[1]) || null;
      throw new Error(`Unexpected selector: ${selector}`);
    }
  };
  const inputs = {};
  function field(id, value, type = 'number', parent = scroller) {
    const row = element('div', '', parent); row.classList.add('field');
    const label = element('label', '', row); label.setAttribute('for', id); label.textContent = id.replace(/_/g, ' ');
    const input = element('input', id, row); input.type = type; input.value = value;
    inputs[id] = input; return input;
  }
  const dimensions = {
    tile_w: 600, tile_h: 600, grout: 2, depth: 10, terrain_height: 3000,
    terrain_feature: 8000, terrain_size: 20000, panel_member_w: 40,
    panel_projection: 19, panel_pitch: 60, panel_reveal: 3.2, panel_gap: 20,
    panel_wainscot_h: 1016
  };
  Object.entries(dimensions).forEach(([id, mm]) => field(id, mm * factor));
  field('corner_r', 0, 'range'); field('stone_scale', 40, 'range'); field('terrain_res', 64, 'range');
  const sent = [], persisted = [];
  const context = vm.createContext({
    document,
    window: {
      addEventListener() {},
      getComputedStyle(node) {
        return Object.assign({ display: 'block', visibility: 'visible', position: 'static' }, node.style, node.computed);
      }
    },
    setTimeout() { return 1; }, clearTimeout() {},
    sketchup: {
      preview(payload) { sent.push(JSON.parse(payload)); }, preview_off() {},
      persist(payload) { persisted.push(JSON.parse(payload)); }
    }
  });
  vm.runInContext(script, context, { filename: 'dialog.html' });
  Object.assign(context.S, { mode: 'tile', layout: 'grid', mmFactor: factor, faceCount: 1, preview: false });
  return { context, document, inputs, sent, persisted, scroller, errorBanner, okBanner, element, field };
}

// Closed details still contain active settings. Inactive modes, CSS-hidden
// slider companions and disabled controls must not block another mode's form.
{
  const h = harness(), closed = h.element('details', 'closed', h.scroller);
  const collapsed = h.field('collapsed_value', '', 'number', closed);
  const hidden = h.field('inactive_value', ''); hidden.parentNode.style.display = 'none';
  const cssHidden = h.field('hidden_companion', ''); cssHidden.computed.display = 'none';
  const invisible = h.field('invisible_value', ''); invisible.computed.visibility = 'hidden';
  const disabled = h.field('disabled_value', ''); disabled.disabled = true;
  const errors = h.context.validationErrors();
  assert.deepEqual(Array.from(errors, error => error.id), ['collapsed_value']);
  assert.equal(h.context.visibleControl(collapsed), true);
  assert.equal(closed.open, false);
  checks += 1;
}

// Revealing an error focuses the field, opens all disclosures, and preserves its
// existing help relationship. Repeated submission and cleanup leave no stale IDs.
{
  const h = harness(), outer = h.element('details', 'outer', h.scroller);
  const inner = h.element('details', 'inner', outer);
  inner.appendChild(h.inputs.tile_w.parentNode);
  h.inputs.tile_w.value = '';
  h.inputs.tile_w.setAttribute('aria-describedby', 'dimension_help keyboard_help');
  const second = h.field('second_value', '', 'number', inner);
  h.okBanner.style.display = 'block';
  const errors = h.context.validationErrors();
  h.context.showValidationErrors(errors);
  assert.equal(outer.open, true); assert.equal(inner.open, true);
  assert.equal(h.document.activeElement, h.inputs.tile_w);
  assert.ok(h.scroller.scrollTop > 0);
  assert.equal(h.inputs.tile_w.getAttribute('aria-invalid'), 'true');
  assert.equal(h.okBanner.style.display, 'none');
  const errorId = h.inputs.tile_w.getAttribute('data-field-error');
  assert.equal(h.document.getElementById(errorId).textContent, errors[0].message);
  assert.deepEqual(h.inputs.tile_w.getAttribute('aria-describedby').split(/\s+/), ['dimension_help', 'keyboard_help', errorId]);
  h.context.showValidationErrors(errors);
  assert.equal(h.inputs.tile_w.parentNode.children.filter(node => node.id === errorId).length, 1);
  h.context.clearValidationErrors();
  assert.equal(h.inputs.tile_w.getAttribute('aria-describedby'), 'dimension_help keyboard_help');
  assert.equal(second.getAttribute('aria-describedby'), null);
  assert.equal(h.inputs.tile_w.getAttribute('aria-invalid'), null);
  assert.equal(h.inputs.tile_w.parentNode.classList.contains('has-error'), false);
  assert.equal(h.document.getElementById(errorId), null);
  checks += 1;
}

// Model-unit conversion preserves the same physical limits in every mode.
for (const [unit, factor] of [['mm', 1], ['cm', 0.1], ['m', 0.001], ['in', 1 / 25.4], ['ft', 1 / 304.8]]) {
  for (const [mode, layout, id, invalidMm, expectedId] of [
    ['tile', 'grid', 'tile_w', 0.5, 'tile_w'],
    ['stone', 'grid', 'grout', -1, 'grout'],
    ['terrain', 'grid', 'terrain_feature', 5, 'terrain_feature'],
    ['panel', 'grid', 'panel_projection', 0.5, 'panel_projection'],
    ['roof', 'grid', 'tile_h', 0.5, 'tile_h'],
    ['road', 'tile_curb', 'tile_w', 0.5, 'tile_w']
  ]) {
    const h = harness(factor);
    Object.assign(h.context.S, { mode, layout });
    assert.equal(h.context.validationErrors().length, 0, `${mode} defaults in ${unit}`);
    h.inputs[id].value = invalidMm * factor;
    assert.deepEqual(Array.from(h.context.validationErrors(), error => error.id), expectedId ? [expectedId] : [], `${mode} physical limit in ${unit}`);
    checks += 1;
  }
}

// A face supplies the terrain footprint, so its hidden standalone patch size
// should not prevent previewing the selected face.
{
  const h = harness(); h.context.S.mode = 'terrain';
  h.inputs.terrain_size.value = 500;
  assert.ok(h.context.validationErrors().some(error => error.id === 'terrain_size'));
  h.inputs.terrain_size.parentNode.style.display = 'none';
  assert.equal(h.context.validationErrors().length, 0);
  checks += 1;
}

// Starting preview with invalid settings reveals corrections rather than an
// endless preparing state. A live preview pauses invalid edits and resumes once
// they are corrected, without transmitting fallback dimensions.
{
  const h = harness();
  h.context.updateGenerateButton = function() {};
  h.context.updatePreviewButton = function() {};
  h.context.buildPayload = function() { return { tile_w: Number(h.inputs.tile_w.value) }; };
  h.inputs.tile_w.value = '';
  h.context.togglePreview();
  assert.equal(h.context.S.preview, false); assert.equal(h.sent.length, 0);
  assert.equal(h.document.activeElement, h.inputs.tile_w);
  assert.equal(h.inputs.tile_w.getAttribute('aria-invalid'), 'true');
  h.inputs.tile_w.value = 300;
  h.context.togglePreview();
  assert.equal(h.context.S.preview, true);
  assert.deepEqual(h.sent, [{ tile_w: 300 }]);
  assert.equal(h.inputs.tile_w.getAttribute('aria-invalid'), null);
  h.inputs.tile_w.value = '';
  h.context.flushPreview();
  assert.equal(h.sent.length, 1);
  assert.match(h.context.S.previewMessage, /paused/i);
  h.inputs.tile_w.value = 450;
  h.context.flushPreview();
  assert.deepEqual(h.sent, [{ tile_w: 300 }, { tile_w: 450 }]);
  h.context.setPreviewState({ enabled: true, message: 'Preview updated' });
  assert.doesNotMatch(h.context.S.previewMessage, /paused/i);
  checks += 1;
}

// Preview respects face/line selection, while standalone terrain can start
// without either selection type.
for (const [mode, layout, faces, edges, allowed] of [
  ['tile', 'grid', 0, 0, false], ['tile', 'grid', 1, 0, true],
  ['road', 'tile_curb', 1, 0, false], ['road', 'tile_curb', 0, 1, true],
  ['terrain', 'grid', 0, 0, true]
]) {
  const h = harness();
  Object.assign(h.context.S, { mode, layout, faceCount: faces, edgeCount: edges });
  h.context.updateGenerateButton = function() {};
  h.context.updatePreviewButton = function() {};
  h.context.buildPayload = function() { return { mode }; };
  h.context.togglePreview();
  assert.equal(h.context.S.preview, allowed);
  assert.equal(h.sent.length, allowed ? 1 : 0);
  checks += 1;
}

// Incomplete or out-of-range edits must not overwrite the last saved settings
// with payload defaults. Persistence resumes with the corrected value.
{
  const h = harness();
  h.context.buildPayload = function() { return { tile_w: Number(h.inputs.tile_w.value) || 600 }; };
  h.inputs.tile_w.value = 300;
  h.context.flushPersist();
  h.inputs.tile_w.value = '';
  h.context.flushPersist();
  h.inputs.tile_w.value = -10;
  h.context.flushPersist();
  assert.deepEqual(h.persisted, [{ tile_w: 300 }]);
  h.inputs.tile_w.value = 450;
  h.context.flushPersist();
  assert.deepEqual(h.persisted, [{ tile_w: 300 }, { tile_w: 450 }]);
  checks += 1;
}

console.log(`Dialog validation verification passed (${checks} checks).`);
