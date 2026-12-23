/* Keep the original form's styles inside its off-screen adapter. Its controls
   stay rendered so the existing validation and bridge behavior still work. */
(function () {
  'use strict';
  var style = document.getElementById('tc-legacy-styles');
  if (!style || style.getAttribute('data-scoped') === 'true') return;
  var sheet = style.sheet || style.styleSheet;
  if (!sheet) return;

  function scopeSelector(selector) {
    selector = selector.replace(/^\s+|\s+$/g, '');
    if (/^(?::root|html|body)(?=$|[\s.#\[:>+~])/.test(selector)) {
      return selector.replace(/^(?::root|html|body)/, '#tc-legacy-root');
    }
    return '#tc-legacy-root ' + selector;
  }

  function scopeSelectors(value) {
    var parts = [], start = 0, depth = 0, quote = '', escaped = false;
    for (var i = 0; i < value.length; i++) {
      var c = value.charAt(i);
      if (escaped) { escaped = false; continue; }
      if (c === '\\') { escaped = true; continue; }
      if (quote) { if (c === quote) quote = ''; continue; }
      if (c === '"' || c === "'") { quote = c; continue; }
      if (c === '(' || c === '[') depth++;
      else if (c === ')' || c === ']') depth--;
      else if (c === ',' && depth === 0) {
        parts.push(scopeSelector(value.slice(start, i)));
        start = i + 1;
      }
    }
    parts.push(scopeSelector(value.slice(start)));
    return parts.join(', ');
  }

  function scopeRules(rules) {
    for (var i = 0; i < rules.length; i++) {
      var rule = rules[i];
      if (rule.type === 1 && rule.selectorText) {
        rule.selectorText = scopeSelectors(rule.selectorText);
      } else if (rule.type !== 7 && rule.cssRules) {
        // Recurse through media/supports groups, never keyframe selectors.
        scopeRules(rule.cssRules);
      }
    }
  }

  try {
    scopeRules(sheet.cssRules || sheet.rules || []);
  } catch (error) {
    // Chromium can expose a stylesheet whose rules are temporarily unreadable
    // while a local file is still loading. Keep the adapter usable instead of
    // aborting the entire compact UI bootstrap.
    if (window.console && console.warn) console.warn('Tile Crafter: could not scope legacy styles', error);
  }
  style.setAttribute('data-scoped', 'true');

  var probe = document.createElement('div');
  probe.style.cssText = 'position:absolute;left:-100000px;display:flex;flex-direction:column;row-gap:1px;padding:0;border:0;visibility:hidden';
  for (var n = 0; n < 2; n++) {
    var child = document.createElement('div');
    child.style.cssText = 'height:0;min-height:0;padding:0;border:0';
    probe.appendChild(child);
  }
  document.documentElement.appendChild(probe);
  if (probe.scrollHeight !== 1) document.documentElement.className += ' tc-no-flex-gap';
  probe.parentNode.removeChild(probe);
})();
