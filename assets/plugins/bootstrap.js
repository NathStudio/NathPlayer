/*
 * NathPlayer plugin bootstrap (Plugin API v1).
 *
 * This file runs inside the sandboxed JavaScript engine BEFORE the plugin's
 * own code. It:
 *   1. captures the native bridge in a closure and removes it from the global
 *      scope, so plugin code can never talk to the app directly;
 *   2. exposes one frozen `host` object, the only thing a plugin can use to
 *      reach the outside world (every call is checked by the app);
 *   3. lets the app call the functions the plugin registered.
 *
 * The real security checks are NOT here: they are in Dart, in the app process.
 * Plugin code could replace anything in this file (it is its own sandbox) but
 * that only changes what the plugin asks for, never what the app allows.
 */
(function () {
  'use strict';

  var send = globalThis.sendMessage;
  var stringify = JSON.stringify;
  var parse = JSON.parse;
  var P = Promise;
  var nextId = 1;
  var pending = new Map();
  var handlers = Object.create(null);
  var registered = false;
  var MAX_RESULT_CHARS = 2 * 1024 * 1024;

  function toStr(v) {
    return typeof v === 'string' ? v : String(v);
  }

  function request(kind, payload) {
    return new P(function (resolve, reject) {
      var id = nextId++;
      pending.set(id, { resolve: resolve, reject: reject });
      send('host', stringify({ t: 'req', id: id, kind: kind, payload: payload }));
    });
  }

  function cleanHeaders(headers) {
    var out = {};
    if (headers && typeof headers === 'object') {
      var keys = Object.keys(headers);
      for (var i = 0; i < keys.length; i++) {
        out[toStr(keys[i])] = toStr(headers[keys[i]]);
      }
    }
    return out;
  }

  var host = Object.freeze({
    apiVersion: 1,

    /** Registers the functions the app may call. Can be called once. */
    register: function (impl) {
      if (registered) throw new Error('register() can only be called once');
      if (!impl || typeof impl !== 'object') {
        throw new Error('register() needs an object');
      }
      var names = ['search', 'suggest', 'getStream', 'getLyrics'];
      for (var i = 0; i < names.length; i++) {
        if (typeof impl[names[i]] === 'function') handlers[names[i]] = impl[names[i]];
      }
      registered = true;
    },

    http: Object.freeze({
      /** Resolves to { status, contentType, body } (body is a string). */
      get: function (url, options) {
        return request('http', {
          method: 'GET',
          url: toStr(url),
          headers: cleanHeaders(options && options.headers),
        });
      },
      post: function (url, body, options) {
        return request('http', {
          method: 'POST',
          url: toStr(url),
          headers: cleanHeaders(options && options.headers),
          body: body === undefined || body === null ? '' : toStr(body),
        });
      },
    }),

    storage: Object.freeze({
      get: function (key) {
        return request('storage.get', { key: toStr(key) });
      },
      set: function (key, value) {
        return request('storage.set', { key: toStr(key), value: toStr(value) });
      },
      remove: function (key) {
        return request('storage.remove', { key: toStr(key) });
      },
    }),

    log: function (level, message) {
      send('host', stringify({ t: 'log', level: toStr(level), message: toStr(message) }));
    },
  });

  Object.defineProperty(globalThis, 'host', {
    value: host,
    writable: false,
    configurable: false,
    enumerable: true,
  });

  /** Called by the app with the answer to a host.* request. */
  Object.defineProperty(globalThis, '__nathResolve', {
    enumerable: false,
    value: function (json) {
      var m = parse(json);
      var p = pending.get(m.id);
      if (!p) return;
      pending.delete(m.id);
      if (m.ok) p.resolve(m.value);
      else p.reject(new Error(toStr(m.error)));
    },
  });

  /** Called by the app to run a registered function. */
  Object.defineProperty(globalThis, '__nathCall', {
    enumerable: false,
    value: function (callId, name, argsJson) {
      function done(ok, value, error) {
        var payload;
        try {
          payload = ok ? stringify(value === undefined ? null : value) : '';
        } catch (e) {
          ok = false;
          error = 'Result is not valid JSON';
        }
        if (ok && payload.length > MAX_RESULT_CHARS) {
          ok = false;
          error = 'Result is too large';
        }
        send('host', stringify({
          t: 'done', callId: callId, ok: ok,
          value: ok ? payload : '', error: ok ? '' : toStr(error),
        }));
      }
      try {
        var fn = handlers[name];
        if (typeof fn !== 'function') {
          done(false, null, 'Plugin does not implement ' + name);
          return;
        }
        var args = parse(argsJson);
        P.resolve(fn.apply(null, args)).then(
          function (v) { done(true, v); },
          function (e) { done(false, null, (e && e.message) || e); }
        );
      } catch (e) {
        done(false, null, (e && e.message) || e);
      }
    },
  });

  // The bridge must not be reachable from plugin code.
  try { delete globalThis.sendMessage; } catch (e) { globalThis.sendMessage = undefined; }
  var dropped = ['fetch', 'XMLHttpRequest', 'WebSocket', 'importScripts', 'require', 'process'];
  for (var i = 0; i < dropped.length; i++) {
    try { delete globalThis[dropped[i]]; } catch (e) { /* ignore */ }
  }
})();
