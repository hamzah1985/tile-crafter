/* ==========================================================================
 *  Bridge — Ruby <-> HtmlDialog messaging (dialog half)
 *
 *  A port of the DESIGN of SketchUp Bridge by Aerilius (MIT licence, see
 *  NOTICE.md). The upstream distribution is an ES2017 webpack bundle; this
 *  repo's dialogs have to parse in SketchUp 2017's Chromium, so this file is
 *  deliberately ES5 — var, function, no arrows, no classes, no template
 *  literals, no spread.
 *
 *      Bridge.on("setFaceCount", function (count, area, ok) { ... });
 *      Bridge.call("generate", settings);
 *      Bridge.get("readSettings").then(function (settings) { ... },
 *                                      function (message) { ... });
 *
 *  Everything crosses as JSON in both directions, so a value with a quote, a
 *  backslash or a newline in it arrives as that value rather than as a syntax
 *  error. A Ruby handler that raises rejects the promise here, so the dialog
 *  gets to run its own error path instead of hanging on a reply that never
 *  comes.
 *
 *  window.onerror is wired to the Ruby console at the bottom of this file: a
 *  JavaScript error in the dialog prints where the developer will see it
 *  rather than into a console nobody has open.
 * ========================================================================== */

var Bridge = (function () {
  'use strict';

  var RECEIVE = 'Bridge.receive';

  var handlers = {};   // name -> function, callable from Ruby
  var pending = {};    // id -> {resolve, reject}, awaiting a Ruby answer
  var counter = 0;

  function nextId() {
    counter += 1;
    return 'j' + counter;
  }

  function isSketchUp() {
    return typeof window !== 'undefined' &&
           typeof window.sketchup === 'object' &&
           typeof window.sketchup[RECEIVE] === 'function';
  }

  /* Native Promise where there is one; otherwise the smallest thing that
   * satisfies .then(onOk, onFail) and .catch(onFail), which is all this file
   * and its callers use. SketchUp 2017's Chromium does have Promise, but a
   * WebDialog fallback on an older host does not. */
  function makeDeferred() {
    var deferred = {};
    if (typeof Promise === 'function') {
      deferred.promise = new Promise(function (resolve, reject) {
        deferred.resolve = resolve;
        deferred.reject = reject;
      });
      return deferred;
    }

    var state = 'pending';
    var value = null;
    var okCallbacks = [];
    var failCallbacks = [];

    function adopt(child, callback, settledValue, fulfilled) {
      if (typeof callback !== 'function') {
        if (fulfilled) { child.resolve(settledValue); }
        else { child.reject(settledValue); }
        return;
      }
      try {
        var result = callback(settledValue);
        if (result && typeof result.then === 'function') {
          result.then(child.resolve, child.reject);
        } else {
          child.resolve(result);
        }
      } catch (error) {
        child.reject(error);
      }
    }

    function settle(nextState, list, settledValue) {
      if (state !== 'pending') { return; }
      state = nextState;
      value = settledValue;
      for (var i = 0; i < list.length; i += 1) {
        try { list[i](value); } catch (ignore) {}
      }
      okCallbacks = [];
      failCallbacks = [];
    }

    deferred.resolve = function (v) { settle('resolved', okCallbacks, v); };
    deferred.reject = function (v) { settle('rejected', failCallbacks, v); };
    deferred.promise = {
      then: function (onOk, onFail) {
        var child = makeDeferred();
        var ok = function (settledValue) { adopt(child, onOk, settledValue, true); };
        var fail = function (settledValue) { adopt(child, onFail, settledValue, false); };
        if (state === 'resolved') { ok(value); }
        else if (state === 'rejected') { fail(value); }
        else { okCallbacks.push(ok); failCallbacks.push(fail); }
        return child.promise;
      },
      'catch': function (onFail) { return this.then(null, onFail); }
    };
    return deferred;
  }

  function send(message) {
    if (!isSketchUp()) {
      /* Opened in a plain browser for layout work — say so once rather than
       * throwing on every interaction. */
      if (typeof console !== 'undefined' && console.warn) {
        console.warn('Bridge: not running inside SketchUp; ignored', message);
      }
      return false;
    }
    window.sketchup[RECEIVE](JSON.stringify(message));
    return true;
  }

  var api = {};

  /* ---- register a function Ruby can call ------------------------------- */
  api.on = function (name, fn) {
    if (typeof name !== 'string') { throw new TypeError('name must be a string'); }
    if (typeof fn !== 'function') { throw new TypeError('handler must be a function'); }
    handlers[name] = fn;
    return api;
  };

  api.off = function (name) {
    delete handlers[name];
    return api;
  };

  /* ---- call Ruby -------------------------------------------------------- */
  api.call = function (name) {
    var parameters = Array.prototype.slice.call(arguments, 1);
    return send({ name: name, parameters: parameters, id: null });
  };

  api.get = function (name) {
    var parameters = Array.prototype.slice.call(arguments, 1);
    var deferred = makeDeferred();
    var id = nextId();
    pending[id] = deferred;
    if (!send({ name: name, parameters: parameters, id: id })) {
      delete pending[id];
      deferred.reject('Bridge: not running inside SketchUp');
    }
    return deferred.promise;
  };

  api.puts = function (text) { return api.call('Bridge.puts', String(text)); };

  api.error = function (errorOrText, metadata) {
    var type = 'Error';
    var message = String(errorOrText);
    var backtrace = [];
    if (errorOrText && typeof errorOrText === 'object') {
      type = errorOrText.name || 'Error';
      message = errorOrText.message || String(errorOrText);
      if (errorOrText.stack) { backtrace = String(errorOrText.stack).split('\n'); }
    } else if (metadata) {
      backtrace = [String(metadata.filename || '') + ':' + String(metadata.lineNumber || '')];
    }
    return api.call('Bridge.error', type, message, backtrace);
  };

  /* ---- called BY Ruby --------------------------------------------------- */

  /* Ruby's #call and #get both land here: [id, name, parameters].
   * A null id means no answer is expected. */
  api.__invoke = function (args) {
    var id = args[0], name = args[1], parameters = args[2] || [];
    var handler = handlers[name];
    if (!handler) {
      var missing = 'No dialog handler named "' + name + '"';
      if (id) { send({ kind: 'settle', id: id, success: false, parameters: [missing] }); }
      api.error(new Error(missing));
      return;
    }
    var result;
    try {
      result = handler.apply(null, parameters);
    } catch (error) {
      if (id) { send({ kind: 'settle', id: id, success: false, parameters: [String(error && error.message || error)] }); }
      api.error(error);
      return;
    }
    if (!id) { return; }

    /* A handler may return a promise; settle with what it settles with. */
    if (result && typeof result.then === 'function') {
      result.then(
        function (value) { send({ kind: 'settle', id: id, success: true, parameters: [value === undefined ? null : value] }); },
        function (reason) { send({ kind: 'settle', id: id, success: false, parameters: [String(reason)] }); }
      );
    } else {
      send({ kind: 'settle', id: id, success: true, parameters: [result === undefined ? null : result] });
    }
  };

  /* Ruby answering something the dialog asked for: [id, success, values]. */
  api.__settle = function (args) {
    var id = args[0], success = args[1], values = args[2] || [];
    var deferred = pending[id];
    if (!deferred) { return; }
    delete pending[id];
    if (success) { deferred.resolve(values.length > 1 ? values : values[0]); }
    else { deferred.reject(values.length > 1 ? values : values[0]); }
  };

  api.inSketchUp = isSketchUp;

  return api;
})();

/* A JavaScript error in a dialog is otherwise completely silent — there is no
 * console to open. Send it to the Ruby one. */
if (typeof window !== 'undefined') {
  window.addEventListener('error', function (event) {
    try {
      Bridge.error(event.error || event.message, {
        filename: event.filename, lineNumber: event.lineno
      });
    } catch (ignored) { /* reporting the report failing helps nobody */ }
  });
  window.Bridge = Bridge;
}
