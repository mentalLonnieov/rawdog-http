// The JavaScript sandbox scripts run in: a Postman-compatible `pm` object, a chai-style `expect`,
// `console`, timers, base64 helpers and the legacy globals old Postman collections still use.
//
// Swift hands the run's state in as JSON (`__pw_input`) and reads it back with `__pw_collect()`.
// Native hooks handle `pm.sendRequest`, dynamic variables and script exceptions.

enum ScriptPrelude {
    static let source = #"""
(function (global) {
  'use strict';

  var input = JSON.parse(global.__pw_input);
  if (input.response) input.response.body = typeof global.__pw_response_body === 'string' ? global.__pw_response_body : '';
  var hasOwn = function (o, k) { return Object.prototype.hasOwnProperty.call(o, k); };

  var state = {
    globals: input.variables.globals,
    collection: input.variables.collection,
    environment: input.variables.environment,
    local: input.variables.local,
    tests: [],
    logs: [],
    skip: false,
    error: null,
    timers: [],
    timerSeq: 0
  };

  // ---------------------------------------------------------------- formatting

  function inspect(v, depth) {
    depth = depth || 0;
    if (v === undefined) return 'undefined';
    if (v === null) return 'null';
    if (typeof v === 'string') return depth === 0 ? v : JSON.stringify(v);
    if (typeof v === 'function') return '[Function' + (v.name ? ': ' + v.name : '') + ']';
    if (v instanceof Error) return (v.name || 'Error') + ': ' + v.message;
    if (typeof v !== 'object') return String(v);
    try {
      var s = JSON.stringify(v, function (k, val) { return val === undefined ? '[undefined]' : val; }, 2);
      return s === undefined ? String(v) : s;
    } catch (e) {
      return String(v);
    }
  }

  function short(v) {
    if (typeof v === 'string') return JSON.stringify(v);
    var s = inspect(v, 1).replace(/\s*\n\s*/g, ' ');
    return s.length > 120 ? s.slice(0, 117) + '...' : s;
  }

  function errorMessage(e) {
    if (e === undefined || e === null) return String(e);
    if (typeof e === 'object' && 'message' in e) {
      var name = e.name && e.name !== 'Error' ? e.name + ': ' : '';
      return name + e.message;
    }
    return String(e);
  }

  function toVariableString(v) {
    if (v === undefined || v === null) return '';
    if (typeof v === 'string') return v;
    if (typeof v === 'object') { try { return JSON.stringify(v); } catch (e) { return String(v); } }
    return String(v);
  }

  // ---------------------------------------------------------------- console

  // A log flood (console.log in a big loop) would otherwise fill memory and the Console.
  var MAX_LOGS = 1000, MAX_LOG_LENGTH = 10000, droppedLogs = 0;
  function logger(level) {
    return function () {
      if (state.logs.length >= MAX_LOGS) { droppedLogs++; return; }
      var parts = [];
      for (var i = 0; i < arguments.length; i++) parts.push(inspect(arguments[i]));
      var message = parts.join(' ');
      if (message.length > MAX_LOG_LENGTH) {
        message = message.slice(0, MAX_LOG_LENGTH) + '… (' + (message.length - MAX_LOG_LENGTH) + ' more characters)';
      }
      state.logs.push({ level: level, message: message });
    };
  }
  global.console = {
    log: logger('log'), info: logger('info'), warn: logger('warn'), error: logger('error'),
    debug: logger('log'), trace: logger('log'), dir: logger('log'), table: logger('log'),
    clear: function () {}
  };

  // ---------------------------------------------------------------- timers
  // Run once the script finishes, in order; delays are not waited for.

  global.setTimeout = function (fn, delay) {
    var args = Array.prototype.slice.call(arguments, 2);
    var id = ++state.timerSeq;
    if (typeof fn === 'function') state.timers.push({ id: id, fn: fn, args: args });
    return id;
  };
  global.setInterval = function (fn) {
    console.warn('setInterval callbacks run only once in Rawdog HTTP scripts');
    return global.setTimeout.apply(null, arguments);
  };
  global.setImmediate = function (fn) { return global.setTimeout(fn, 0); };
  global.clearTimeout = global.clearInterval = global.clearImmediate = function (id) {
    state.timers = state.timers.filter(function (t) { return t.id !== id; });
  };
  global.__pw_runTimers = function () {
    var guard = 0;
    while (state.timers.length && guard++ < 10000) {
      var t = state.timers.shift();
      try { t.fn.apply(null, t.args); } catch (e) { fail(e); }
    }
  };

  // ---------------------------------------------------------------- base64

  var B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  global.btoa = function (str) {
    str = String(str);
    var out = '';
    for (var i = 0; i < str.length; i += 3) {
      var a = str.charCodeAt(i), b = str.charCodeAt(i + 1), c = str.charCodeAt(i + 2);
      if (a > 255 || b > 255 || c > 255) throw new Error('btoa: the string contains characters outside of the Latin1 range');
      var n = (a << 16) | ((b || 0) << 8) | (c || 0);
      out += B64[(n >> 18) & 63] + B64[(n >> 12) & 63] +
        (i + 1 < str.length ? B64[(n >> 6) & 63] : '=') +
        (i + 2 < str.length ? B64[n & 63] : '=');
    }
    return out;
  };
  global.atob = function (str) {
    str = String(str).replace(/[\s=]/g, '');
    var out = '', bits = 0, buffer = 0;
    for (var i = 0; i < str.length; i++) {
      var v = B64.indexOf(str[i]);
      if (v < 0) throw new Error('atob: invalid base64 string');
      buffer = (buffer << 6) | v;
      bits += 6;
      if (bits >= 8) { bits -= 8; out += String.fromCharCode((buffer >> bits) & 255); }
    }
    return out;
  };

  global.require = function (name) {
    throw new Error("require('" + name + "') is not available in Rawdog HTTP scripts");
  };

  // ---------------------------------------------------------------- variables

  var generateDynamicVariable = global.__pw_dynamic_variable;

  function replaceIn(text, lookup) {
    if (typeof text !== 'string') return text;
    return text.replace(/\{\{([^{}]+)\}\}/g, function (match, name) {
      name = name.trim();
      var v = lookup(name);
      if (v === undefined && name[0] === '$') return generateDynamicVariable(name) ?? match;
      return v === undefined ? match : v;
    });
  }

  function makeScope(getStore, scopeName) {
    var scope = {
      get: function (key) { var s = getStore(); return hasOwn(s, key) ? s[key] : undefined; },
      set: function (key, value) {
        if (key === undefined || key === null || key === '') throw new Error(scopeName + '.set: a variable needs a name');
        getStore()[String(key)] = toVariableString(value);
      },
      unset: function (key) { delete getStore()[key]; },
      has: function (key) { return hasOwn(getStore(), key); },
      clear: function () { var s = getStore(); Object.keys(s).forEach(function (k) { delete s[k]; }); },
      toObject: function () { return Object.assign({}, getStore()); },
      toJSON: function () { return scope.toObject(); },
      replaceIn: function (text) { return replaceIn(text, function (k) { return scope.get(k); }); }
    };
    return scope;
  }

  function resolveVariable(name) {
    var order = [state.local, state.environment, state.collection, state.globals];
    for (var i = 0; i < order.length; i++) if (hasOwn(order[i], name)) return order[i][name];
    return undefined;
  }

  var variables = {
    get: resolveVariable,
    set: function (key, value) { state.local[String(key)] = toVariableString(value); },
    unset: function (key) { delete state.local[key]; },
    has: function (key) { return resolveVariable(key) !== undefined; },
    toObject: function () {
      return Object.assign({}, state.globals, state.collection, state.environment, state.local);
    },
    replaceIn: function (text) { return replaceIn(text, resolveVariable); }
  };

  // ---------------------------------------------------------------- key/value lists

  function normalizeItem(item, extra) {
    if (typeof item === 'string') {
      var idx = item.indexOf(':');
      item = idx < 0 ? { key: item.trim(), value: '' } : { key: item.slice(0, idx).trim(), value: item.slice(idx + 1).trim() };
    }
    var out = {
      key: item && item.key !== undefined ? String(item.key) : '',
      value: item && item.value !== undefined && item.value !== null ? toVariableString(item.value) : '',
      disabled: !!(item && item.disabled)
    };
    if (extra) {
      out.type = item && item.type === 'file' ? 'file' : 'text';
      if (item && item.src !== undefined) out.src = Array.isArray(item.src) ? String(item.src[0] || '') : String(item.src);
    }
    return out;
  }

  function makeList(items, caseInsensitive, extra) {
    function same(a, b) {
      return caseInsensitive ? String(a).toLowerCase() === String(b).toLowerCase() : String(a) === String(b);
    }
    function find(key) {
      for (var i = items.length - 1; i >= 0; i--) if (!items[i].disabled && same(items[i].key, key)) return items[i];
      return undefined;
    }
    var list = {
      __items: function () { return items; },
      get: function (key) { var it = find(key); return it ? it.value : undefined; },
      one: function (key) { return find(key); },
      has: function (key, value) {
        var it = find(key);
        return !!it && (value === undefined || it.value === String(value));
      },
      add: function (item) { items.push(normalizeItem(item, extra)); },
      append: function (item) { list.add(item); },
      prepend: function (item) { items.unshift(normalizeItem(item, extra)); },
      upsert: function (item) {
        var next = normalizeItem(item, extra);
        var existing = items.filter(function (it) { return same(it.key, next.key); });
        if (existing.length) {
          existing.forEach(function (it) { it.value = next.value; it.disabled = false; });
        } else {
          items.push(next);
        }
      },
      remove: function (predicate) {
        for (var i = items.length - 1; i >= 0; i--) {
          var match = typeof predicate === 'function' ? predicate(items[i]) : same(items[i].key, predicate);
          if (match) items.splice(i, 1);
        }
      },
      clear: function () { items.length = 0; },
      populate: function (all) { items.length = 0; (all || []).forEach(list.add); },
      repopulate: function (all) { list.populate(all); },
      all: function () { return items.slice(); },
      count: function () { return items.length; },
      each: function (fn) { items.forEach(fn); },
      forEach: function (fn) { items.forEach(fn); },
      map: function (fn) { return items.map(fn); },
      filter: function (fn) { return items.filter(fn); },
      find: function (fn) { return items.find(fn); },
      indexOf: function (key) {
        for (var i = 0; i < items.length; i++) if (same(items[i].key, key)) return i;
        return -1;
      },
      toObject: function () {
        var o = {};
        items.forEach(function (it) { if (!it.disabled) o[it.key] = it.value; });
        return o;
      },
      toJSON: function () { return items.slice(); },
      toString: function () {
        return items.filter(function (it) { return !it.disabled; })
          .map(function (it) { return it.key + ': ' + it.value; }).join('\n');
      }
    };
    return list;
  }

  function listItems(value, extra) {
    if (value && typeof value.__items === 'function') return value.__items();
    if (Array.isArray(value)) return value.map(function (v) { return normalizeItem(v, extra); });
    if (value && typeof value === 'object') {
      return Object.keys(value).map(function (k) { return normalizeItem({ key: k, value: value[k] }, extra); });
    }
    return [];
  }

  function parseQuery(query) {
    return query.split('&').filter(function (p) { return p.length; }).map(function (p) {
      var i = p.indexOf('=');
      return i < 0 ? { key: p, value: '', disabled: false } : { key: p.slice(0, i), value: p.slice(i + 1), disabled: false };
    });
  }

  // ---------------------------------------------------------------- pm.request

  var req = input.request;
  var urlState = { base: req.url, query: req.query };
  var queryList = makeList(urlState.query, false);

  var url = {
    query: queryList,
    toString: function () {
      var q = urlState.query.filter(function (p) { return !p.disabled && p.key !== ''; })
        .map(function (p) { return p.value === '' ? p.key : p.key + '=' + p.value; }).join('&');
      if (!q) return urlState.base;
      return urlState.base + (urlState.base.indexOf('?') >= 0 ? '&' : '?') + q;
    },
    update: function (value) {
      var text = typeof value === 'string' ? value : String(value);
      var hash = text.indexOf('#');
      var fragment = hash >= 0 ? text.slice(hash) : '';
      if (hash >= 0) text = text.slice(0, hash);
      var qi = text.indexOf('?');
      urlState.base = (qi >= 0 ? text.slice(0, qi) : text) + fragment;
      urlState.query.length = 0;
      if (qi >= 0) parseQuery(text.slice(qi + 1)).forEach(function (p) { urlState.query.push(p); });
    },
    addQueryParams: function (params) {
      (Array.isArray(params) ? params : [params]).forEach(function (p) {
        if (typeof p === 'string') parseQuery(p).forEach(queryList.add); else queryList.add(p);
      });
    },
    removeQueryParams: function (params) {
      (Array.isArray(params) ? params : [params]).forEach(function (p) {
        queryList.remove(typeof p === 'object' && p ? p.key : p);
      });
    },
    getQueryString: function () {
      return urlState.query.filter(function (p) { return !p.disabled; })
        .map(function (p) { return p.key + '=' + p.value; }).join('&');
    },
    toJSON: function () { return url.toString(); }
  };

  var body = {
    mode: req.body.mode,
    raw: req.body.raw,
    options: { raw: { language: req.body.language } },
    urlencoded: makeList(req.body.urlencoded, false),
    formdata: makeList(req.body.formdata, false, true),
    update: function (value) {
      if (typeof value === 'string') {
        body.mode = 'raw';
        body.raw = value;
        return;
      }
      if (!value || typeof value !== 'object') return;
      if (value.mode) body.mode = value.mode;
      if (value.raw !== undefined) body.raw = typeof value.raw === 'string' ? value.raw : toVariableString(value.raw);
      if (value.urlencoded !== undefined) body.urlencoded = makeList(listItems(value.urlencoded), false);
      if (value.formdata !== undefined) body.formdata = makeList(listItems(value.formdata, true), false, true);
      if (value.options && value.options.raw && value.options.raw.language) {
        body.options.raw.language = value.options.raw.language;
      }
    },
    isEmpty: function () {
      if (body.mode === 'raw') return !body.raw;
      if (body.mode === 'urlencoded') return listItems(body.urlencoded).length === 0;
      if (body.mode === 'formdata') return listItems(body.formdata).length === 0;
      return true;
    },
    toString: function () { return body.mode === 'raw' ? String(body.raw || '') : ''; },
    toJSON: function () {
      return { mode: body.mode, raw: body.raw, urlencoded: listItems(body.urlencoded), formdata: listItems(body.formdata, true) };
    }
  };

  var headers = makeList(req.headers, true);
  var request = {
    id: input.info.requestId,
    name: input.info.requestName,
    method: req.method,
    url: url,
    headers: headers,
    body: body,
    addHeader: function (item) { headers.add(item); },
    upsertHeader: function (item) { headers.upsert(item); },
    removeHeader: function (key) { headers.remove(typeof key === 'object' && key ? key.key : key); },
    getHeaders: function () { return headers.toObject(); },
    toJSON: function () {
      return { method: request.method, url: url.toString(), header: headers.all(), body: body.toJSON() };
    }
  };
  // Assigning a string to pm.request.url (allowed in Postman) goes through update().
  Object.defineProperty(request, 'url', {
    enumerable: true,
    get: function () { return url; },
    set: function (value) { url.update(typeof value === 'string' ? value : String(value)); }
  });
  Object.defineProperty(request, 'headers', {
    enumerable: true,
    get: function () { return headers; },
    set: function (value) { headers.populate(listItems(value)); }
  });

  // ---------------------------------------------------------------- assertions

  function AssertionError(message) {
    var e = new Error(message);
    e.name = 'AssertionError';
    return e;
  }

  function deepEqual(a, b, seen) {
    if (a === b) return a !== 0 || 1 / a === 1 / b;
    if (a !== a && b !== b) return true; // NaN
    if (typeof a !== 'object' || typeof b !== 'object' || a === null || b === null) return false;
    if (Object.getPrototypeOf(a) !== Object.getPrototypeOf(b)) return false;
    if (a instanceof Date) return a.getTime() === b.getTime();
    if (a instanceof RegExp) return String(a) === String(b);
    seen = seen || [];
    for (var s = 0; s < seen.length; s++) if (seen[s][0] === a && seen[s][1] === b) return true;
    seen.push([a, b]);
    if (Array.isArray(a)) {
      if (a.length !== b.length) return false;
      for (var i = 0; i < a.length; i++) if (!deepEqual(a[i], b[i], seen)) return false;
      return true;
    }
    var ka = Object.keys(a), kb = Object.keys(b);
    if (ka.length !== kb.length) return false;
    for (var j = 0; j < ka.length; j++) {
      if (!hasOwn(b, ka[j]) || !deepEqual(a[ka[j]], b[ka[j]], seen)) return false;
    }
    return true;
  }

  function typeOf(v) {
    if (v === null) return 'null';
    if (Array.isArray(v)) return 'array';
    if (v instanceof Date) return 'date';
    if (v instanceof RegExp) return 'regexp';
    if (v instanceof Error) return 'error';
    return typeof v;
  }

  function isResponseLike(v) {
    return v && typeof v === 'object' && typeof v.code === 'number' && v.headers && typeof v.text === 'function';
  }

  function Assertion(obj, flags) {
    this.__obj = obj;
    this.__flags = flags || {};
  }

  function assert(a, ok, positive, negative) {
    if (a.__flags.not) ok = !ok;
    if (!ok) throw AssertionError((a.__flags.message ? a.__flags.message + ': ' : '') + (a.__flags.not ? negative : positive));
    return a;
  }

  function subject(a) { return short(a.__obj); }

  var chains = ['to', 'be', 'been', 'is', 'that', 'which', 'and', 'has', 'have', 'with', 'at', 'of', 'same', 'but', 'does', 'still', 'also'];
  chains.forEach(function (word) {
    Object.defineProperty(Assertion.prototype, word, { get: function () { return this; } });
  });
  ['not', 'deep', 'own', 'any', 'all', 'nested', 'ordered'].forEach(function (flag) {
    Object.defineProperty(Assertion.prototype, flag, {
      get: function () { this.__flags[flag] = true; return this; }
    });
  });

  // Words that work both as a call and as a chain (`.include(x)` and `.include.keys(...)`).
  function chainable(name, fn, flag) {
    Object.defineProperty(Assertion.prototype, name, {
      get: function () {
        var self = this;
        if (flag) self.__flags[flag] = true;
        var callable = function () { return fn.apply(self, arguments); };
        Object.setPrototypeOf(callable, self);
        return callable;
      }
    });
  }

  function property(name, getter) {
    Object.defineProperty(Assertion.prototype, name, { get: getter });
  }

  function method(names, fn) {
    names.forEach(function (n) { Assertion.prototype[n] = fn; });
  }

  property('true', function () { return assert(this, this.__obj === true, 'expected ' + subject(this) + ' to be true', 'expected ' + subject(this) + ' to not be true'); });
  property('false', function () { return assert(this, this.__obj === false, 'expected ' + subject(this) + ' to be false', 'expected ' + subject(this) + ' to not be false'); });
  property('null', function () { return assert(this, this.__obj === null, 'expected ' + subject(this) + ' to be null', 'expected ' + subject(this) + ' to not be null'); });
  property('undefined', function () { return assert(this, this.__obj === undefined, 'expected ' + subject(this) + ' to be undefined', 'expected ' + subject(this) + ' to not be undefined'); });
  property('NaN', function () { return assert(this, this.__obj !== this.__obj, 'expected ' + subject(this) + ' to be NaN', 'expected ' + subject(this) + ' to not be NaN'); });
  property('exist', function () { return assert(this, this.__obj !== null && this.__obj !== undefined, 'expected ' + subject(this) + ' to exist', 'expected ' + subject(this) + ' to not exist'); });
  property('empty', function () {
    var o = this.__obj, empty;
    if (typeof o === 'string' || Array.isArray(o)) empty = o.length === 0;
    else if (o && typeof o === 'object') empty = Object.keys(o).length === 0;
    else throw AssertionError('.empty was passed a non-string primitive ' + short(o));
    return assert(this, empty, 'expected ' + subject(this) + ' to be empty', 'expected ' + subject(this) + ' not to be empty');
  });

  function equal(expected) {
    var ok = this.__flags.deep ? deepEqual(this.__obj, expected) : (this.__obj === expected);
    var word = this.__flags.deep ? 'deeply equal ' : 'equal ';
    return assert(this, ok, 'expected ' + subject(this) + ' to ' + word + short(expected),
      'expected ' + subject(this) + ' to not ' + word + short(expected));
  }
  method(['equal', 'equals', 'eq'], equal);
  method(['eql', 'eqls'], function (expected) {
    return assert(this, deepEqual(this.__obj, expected), 'expected ' + subject(this) + ' to deeply equal ' + short(expected),
      'expected ' + subject(this) + ' to not deeply equal ' + short(expected));
  });

  function typeCheck(type) {
    type = String(type).toLowerCase();
    var article = /^[aeiou]/.test(type) ? 'an ' : 'a ';
    return assert(this, typeOf(this.__obj) === type, 'expected ' + subject(this) + ' to be ' + article + type,
      'expected ' + subject(this) + ' not to be ' + article + type);
  }
  chainable('a', typeCheck);
  chainable('an', typeCheck);

  function include(value) {
    var o = this.__obj, ok;
    if (typeof o === 'string') ok = o.indexOf(value) >= 0;
    else if (Array.isArray(o)) {
      var deep = this.__flags.deep;
      ok = o.some(function (item) { return deep ? deepEqual(item, value) : item === value; });
    } else if (o && typeof o === 'object' && value && typeof value === 'object') {
      ok = Object.keys(value).every(function (k) {
        return k in o && (deepEqual(o[k], value[k]));
      });
    } else if (o && typeof o === 'object') {
      ok = value in o;
    } else {
      throw AssertionError('the given combination of arguments (' + typeOf(o) + ' and ' + typeOf(value) + ') is invalid for this assertion');
    }
    return assert(this, ok, 'expected ' + subject(this) + ' to include ' + short(value),
      'expected ' + subject(this) + ' to not include ' + short(value));
  }
  ['include', 'includes', 'contain', 'contains'].forEach(function (n) { chainable(n, include, 'contains'); });

  function compare(name, test, word) {
    method(name, function (n) {
      var o = this.__obj;
      var target = this.__flags.length ? (o === null || o === undefined ? undefined : o.length) : o;
      var what = this.__flags.length ? subject(this) + ' to have a length ' : subject(this) + ' to be ';
      return assert(this, test(target, n), 'expected ' + what + word + ' ' + n, 'expected ' + what.replace(' to ', ' to not ') + word + ' ' + n);
    });
  }
  compare(['above', 'gt', 'greaterThan'], function (a, b) { return a > b; }, 'above');
  compare(['below', 'lt', 'lessThan'], function (a, b) { return a < b; }, 'below');
  compare(['least', 'gte', 'greaterThanOrEqual'], function (a, b) { return a >= b; }, 'at least');
  compare(['most', 'lte', 'lessThanOrEqual'], function (a, b) { return a <= b; }, 'at most');
  method(['within'], function (lo, hi) {
    var o = this.__obj;
    return assert(this, o >= lo && o <= hi, 'expected ' + subject(this) + ' to be within ' + lo + '..' + hi,
      'expected ' + subject(this) + ' to not be within ' + lo + '..' + hi);
  });
  method(['closeTo', 'approximately'], function (expected, delta) {
    return assert(this, Math.abs(this.__obj - expected) <= delta, 'expected ' + subject(this) + ' to be close to ' + expected + ' +/- ' + delta,
      'expected ' + subject(this) + ' not to be close to ' + expected + ' +/- ' + delta);
  });

  function lengthOf(n) {
    var o = this.__obj;
    var len = o === null || o === undefined ? undefined : (o instanceof Map || o instanceof Set ? o.size : o.length);
    return assert(this, len === n, 'expected ' + subject(this) + ' to have a length of ' + n + ' but got ' + len,
      'expected ' + subject(this) + ' to not have a length of ' + n);
  }
  chainable('length', lengthOf, 'length');
  chainable('lengthOf', lengthOf, 'length');

  method(['property'], function (name, value) {
    var o = this.__obj;
    var path = this.__flags.nested ? String(name).split('.') : [name];
    var cur = o, found = true;
    for (var i = 0; i < path.length; i++) {
      if (cur === null || cur === undefined || !(typeof cur === 'object' || typeof cur === 'function') ||
          !(this.__flags.own ? hasOwn(cur, path[i]) : path[i] in Object(cur))) { found = false; break; }
      cur = cur[path[i]];
    }
    if (arguments.length > 1) {
      var ok = found && (this.__flags.deep ? deepEqual(cur, value) : cur === value);
      assert(this, ok, 'expected ' + subject(this) + ' to have property ' + short(name) + ' of ' + short(value) + (found ? ', but got ' + short(cur) : ''),
        'expected ' + subject(this) + ' to not have property ' + short(name) + ' of ' + short(value));
    } else {
      assert(this, found, 'expected ' + subject(this) + ' to have property ' + short(name),
        'expected ' + subject(this) + ' to not have property ' + short(name));
    }
    if (this.__flags.not) return this;
    return new Assertion(cur, { message: this.__flags.message });
  });
  method(['ownProperty', 'haveOwnProperty'], function (name, value) {
    this.__flags.own = true;
    return arguments.length > 1 ? this.property(name, value) : this.property(name);
  });
  method(['nestedProperty'], function (name, value) {
    this.__flags.nested = true;
    return arguments.length > 1 ? this.property(name, value) : this.property(name);
  });

  method(['keys', 'key'], function () {
    var wanted = arguments.length === 1 && Array.isArray(arguments[0]) ? arguments[0]
      : (arguments.length === 1 && arguments[0] && typeof arguments[0] === 'object' ? Object.keys(arguments[0]) : Array.prototype.slice.call(arguments));
    var actual = this.__obj && typeof this.__obj === 'object' ? Object.keys(this.__obj) : [];
    var ok;
    if (this.__flags.any) ok = wanted.some(function (k) { return actual.indexOf(String(k)) >= 0; });
    else {
      ok = wanted.every(function (k) { return actual.indexOf(String(k)) >= 0; });
      if (ok && !this.__flags.contains) ok = actual.length === wanted.length;
    }
    return assert(this, ok, 'expected ' + subject(this) + ' to have keys ' + short(wanted),
      'expected ' + subject(this) + ' to not have keys ' + short(wanted));
  });

  method(['members'], function (list) {
    var o = this.__obj || [];
    var deep = this.__flags.deep;
    var has = function (arr, item) { return arr.some(function (x) { return deep ? deepEqual(x, item) : x === item; }); };
    var ok = list.every(function (item) { return has(o, item); });
    if (ok && !this.__flags.contains) ok = o.length === list.length && o.every(function (item) { return has(list, item); });
    if (ok && this.__flags.ordered) ok = list.every(function (item, i) { return deep ? deepEqual(o[i], item) : o[i] === item; });
    return assert(this, ok, 'expected ' + subject(this) + ' to have the same members as ' + short(list),
      'expected ' + subject(this) + ' to not have the same members as ' + short(list));
  });

  method(['oneOf'], function (list) {
    var o = this.__obj, deep = this.__flags.deep;
    var ok = list.some(function (x) { return deep ? deepEqual(x, o) : x === o; });
    return assert(this, ok, 'expected ' + subject(this) + ' to be one of ' + short(list),
      'expected ' + subject(this) + ' to not be one of ' + short(list));
  });

  method(['match', 'matches'], function (re) {
    return assert(this, re.test(String(this.__obj)), 'expected ' + subject(this) + ' to match ' + re,
      'expected ' + subject(this) + ' not to match ' + re);
  });

  method(['string'], function (sub) {
    return assert(this, String(this.__obj).indexOf(sub) >= 0, 'expected ' + subject(this) + ' to contain ' + short(sub),
      'expected ' + subject(this) + ' to not contain ' + short(sub));
  });

  method(['instanceof', 'instanceOf'], function (ctor) {
    var name = ctor && ctor.name ? ctor.name : 'the given constructor';
    return assert(this, this.__obj instanceof ctor, 'expected ' + subject(this) + ' to be an instance of ' + name,
      'expected ' + subject(this) + ' to not be an instance of ' + name);
  });

  method(['satisfy', 'satisfies'], function (fn) {
    return assert(this, !!fn(this.__obj), 'expected ' + subject(this) + ' to satisfy ' + inspect(fn),
      'expected ' + subject(this) + ' to not satisfy ' + inspect(fn));
  });

  method(['throw', 'throws', 'Throw'], function (expected) {
    var thrown = false, error;
    try { this.__obj(); } catch (e) { thrown = true; error = e; }
    var ok = thrown;
    if (ok && expected !== undefined) {
      if (typeof expected === 'string') ok = String(error && error.message).indexOf(expected) >= 0;
      else if (expected instanceof RegExp) ok = expected.test(String(error && error.message));
      else if (typeof expected === 'function') ok = error instanceof expected;
    }
    return assert(this, ok, 'expected [Function] to throw' + (expected !== undefined ? ' ' + short(expected) : '') + (thrown ? ' but got ' + short(errorMessage(error)) : ''),
      'expected [Function] to not throw' + (thrown ? ' but it threw ' + short(errorMessage(error)) : ''));
  });

  method(['fail'], function (message) { throw AssertionError(message || 'expect.fail()'); });

  // Postman's response assertions, usable as pm.expect(pm.response).to.have.status(200).
  method(['status'], function (expected) {
    var r = this.__obj;
    if (!isResponseLike(r)) throw AssertionError('expected a response, got ' + short(r));
    var ok = typeof expected === 'number' ? r.code === expected : String(r.status).toLowerCase() === String(expected).toLowerCase();
    var got = typeof expected === 'number' ? r.code : JSON.stringify(r.status);
    return assert(this, ok, 'expected response to have status ' + (typeof expected === 'number' ? 'code ' + expected : 'reason ' + JSON.stringify(expected)) + ' but got ' + got,
      'expected response to not have status ' + (typeof expected === 'number' ? 'code ' : 'reason ') + short(expected));
  });
  method(['header'], function (name, value) {
    var r = this.__obj;
    var list = r && r.headers && typeof r.headers.get === 'function' ? r.headers : null;
    if (!list) throw AssertionError('expected a request or response, got ' + short(r));
    var actual = list.get(name);
    var ok = actual !== undefined && (arguments.length < 2 || actual === String(value));
    return assert(this, ok,
      arguments.length < 2 ? 'expected response to have header ' + short(name)
        : 'expected response to have header ' + short(name) + ' with value ' + short(String(value)) + (actual !== undefined ? ' but got ' + short(actual) : ''),
      'expected response to not have header ' + short(name));
  });
  method(['jsonBody'], function (path, value) {
    var r = this.__obj, json, parsed = true;
    try { json = r.json(); } catch (e) { parsed = false; }
    if (arguments.length === 0) {
      return assert(this, parsed, 'expected response body to be valid JSON', 'expected response body to not be valid JSON');
    }
    var cur = json, found = parsed;
    String(path).split('.').forEach(function (p) {
      if (found && cur !== null && typeof cur === 'object' && p in cur) cur = cur[p]; else found = false;
    });
    var ok = found && (arguments.length < 2 || deepEqual(cur, value));
    return assert(this, ok, 'expected response body to have JSON ' + short(path) + (arguments.length > 1 ? ' equal to ' + short(value) : ''),
      'expected response body to not have JSON ' + short(path));
  });
  method(['body'], function (expected) {
    var text = this.__obj.text();
    var ok = expected === undefined ? text.length > 0
      : (expected instanceof RegExp ? expected.test(text)
        : (typeof expected === 'string' ? text === expected : deepEqual(safeJSON(text), expected)));
    return assert(this, ok, 'expected response body to ' + (expected === undefined ? 'not be empty' : 'match ' + short(expected)),
      'expected response body to not ' + (expected === undefined ? 'be empty' : 'match ' + short(expected)));
  });
  function safeJSON(text) { try { return JSON.parse(text); } catch (e) { return undefined; } }
  method(['responseTime'], function () { return new Assertion(this.__obj.responseTime, { message: this.__flags.message }); });

  var statusClasses = {
    info: [100, 199], success: [200, 299], redirection: [300, 399], clientError: [400, 499], serverError: [500, 599], error: [400, 599]
  };
  Object.keys(statusClasses).forEach(function (name) {
    property(name, function () {
      var range = statusClasses[name], code = this.__obj && this.__obj.code;
      return assert(this, code >= range[0] && code <= range[1], 'expected response code to be ' + range[0] + '-' + range[1] + ' but got ' + code,
        'expected response code to not be ' + range[0] + '-' + range[1]);
    });
  });
  var exactStatuses = {
    accepted: 202, badRequest: 400, unauthorized: 401, unauthorised: 401, forbidden: 403, notFound: 404, rateLimited: 429
  };
  Object.keys(exactStatuses).forEach(function (name) {
    property(name, function () {
      var code = this.__obj && this.__obj.code;
      return assert(this, code === exactStatuses[name], 'expected response code to be ' + exactStatuses[name] + ' but got ' + code,
        'expected response code to not be ' + exactStatuses[name]);
    });
  });
  // `.ok` on a response means status 200; on anything else, truthy.
  property('ok', function () {
    if (isResponseLike(this.__obj)) {
      return assert(this, this.__obj.code === 200, 'expected response code to be 200 but got ' + this.__obj.code, 'expected response code to not be 200');
    }
    return assert(this, !!this.__obj, 'expected ' + subject(this) + ' to be truthy', 'expected ' + subject(this) + ' to be falsy');
  });
  property('json', function () {
    var r = this.__obj, parsed = true;
    try { r.json(); } catch (e) { parsed = false; }
    return assert(this, parsed, 'expected response body to be valid JSON', 'expected response body to not be valid JSON');
  });
  property('withBody', function () {
    return assert(this, this.__obj.text().length > 0, 'expected response to have a body', 'expected response to not have a body');
  });

  function expect(value, message) { return new Assertion(value, { message: message }); }
  expect.fail = function (message) { throw AssertionError(message || 'expect.fail()'); };

  // ---------------------------------------------------------------- pm.response

  function makeResponse(r) {
    var headerList = makeList(r.headers.map(function (h) { return { key: h.key, value: h.value, disabled: false }; }), true);
    var res = {
      code: r.code,
      status: r.status,
      reason: function () { return r.status; },
      headers: headerList,
      responseTime: r.responseTime,
      responseSize: r.responseSize,
      text: function () { return r.body; },
      json: function () {
        try {
          return JSON.parse(r.body);
        } catch (e) {
          var err = new Error('the response body is not valid JSON (' + e.message + ')');
          err.name = 'JSONError';
          throw err;
        }
      },
      size: function () { return { body: r.responseSize, header: 0, total: r.responseSize }; },
      toJSON: function () {
        return { code: r.code, status: r.status, header: headerList.all(), body: r.body, responseTime: r.responseTime };
      }
    };
    Object.defineProperty(res, 'to', { get: function () { return expect(res); } });
    return res;
  }

  // ---------------------------------------------------------------- pm.sendRequest

  function normalizeOutgoing(r) {
    if (typeof r === 'string') return { url: r, method: 'GET', headers: [], body: null };
    if (!r || typeof r !== 'object') throw new Error('pm.sendRequest needs a URL or a request object');
    var out = {
      url: r.url && typeof r.url === 'object' && typeof r.url.toString === 'function' ? r.url.toString() : String(r.url || ''),
      method: String(r.method || 'GET').toUpperCase(),
      headers: listItems(r.header || r.headers).filter(function (h) { return !h.disabled; }).map(function (h) { return [h.key, h.value]; }),
      body: null
    };
    var b = r.body;
    if (typeof b === 'string') out.body = b;
    else if (b && typeof b === 'object') {
      if (b.mode === 'urlencoded') {
        out.body = listItems(b.urlencoded).filter(function (p) { return !p.disabled; })
          .map(function (p) { return encodeURIComponent(p.key) + '=' + encodeURIComponent(p.value); }).join('&');
        if (!out.headers.some(function (h) { return h[0].toLowerCase() === 'content-type'; })) {
          out.headers.push(['Content-Type', 'application/x-www-form-urlencoded']);
        }
      } else if (b.mode === 'formdata') {
        var boundary = 'RawdogBoundary' + Date.now().toString(16) + Math.random().toString(16).slice(2);
        out.body = listItems(b.formdata, true).filter(function (p) { return !p.disabled; }).map(function (p) {
          return '--' + boundary + '\r\nContent-Disposition: form-data; name="' + p.key + '"\r\n\r\n' + p.value + '\r\n';
        }).join('') + '--' + boundary + '--\r\n';
        out.headers.push(['Content-Type', 'multipart/form-data; boundary=' + boundary]);
      } else if (b.raw !== undefined) {
        out.body = typeof b.raw === 'string' ? b.raw : JSON.stringify(b.raw);
      }
    }
    return out;
  }

  function sendRequest(r, callback) {
    var error = null, response = null;
    try {
      var result = JSON.parse(global.__pw_http(JSON.stringify(normalizeOutgoing(r))));
      if (result.error) error = new Error(result.error); else response = makeResponse(result);
    } catch (e) {
      error = e;
    }
    if (typeof callback === 'function') {
      try { callback(error, response); } catch (e) { fail(e); }
      return undefined;
    }
    return error ? Promise.reject(error) : Promise.resolve(response);
  }

  // ---------------------------------------------------------------- pm

  function test(name, fn) {
    var record = { name: String(name), status: 'passed', message: null };
    state.tests.push(record);
    if (typeof fn !== 'function') { record.status = 'skipped'; return pm; }
    try {
      var result = fn();
      if (result && typeof result.then === 'function') {
        result.then(null, function (e) { record.status = 'failed'; record.message = errorMessage(e); });
      }
    } catch (e) {
      record.status = 'failed';
      record.message = errorMessage(e);
    }
    return pm;
  }
  test.skip = function (name) { state.tests.push({ name: String(name), status: 'skipped', message: null }); return pm; };

  var pm = {
    info: {
      eventName: input.phase,
      requestName: input.info.requestName,
      requestId: input.info.requestId,
      iteration: 0,
      iterationCount: 1
    },
    environment: makeScope(function () { return state.environment; }, 'pm.environment'),
    globals: makeScope(function () { return state.globals; }, 'pm.globals'),
    collectionVariables: makeScope(function () { return state.collection; }, 'pm.collectionVariables'),
    variables: variables,
    request: request,
    test: test,
    expect: expect,
    sendRequest: sendRequest,
    execution: {
      location: input.info.location,
      skipRequest: function () {
        if (input.phase !== 'prerequest') throw new Error('pm.execution.skipRequest() works only in a pre-request script');
        state.skip = true;
      },
      setNextRequest: function () { console.warn('pm.execution.setNextRequest() has no effect outside a collection run'); }
    },
    iterationData: makeScope(function () { return {}; }, 'pm.iterationData'),
    cookies: makeList([], true)
  };
  pm.environment.name = input.info.environmentName;
  pm.execution.location.current = input.info.location[input.info.location.length - 1] || '';

  if (input.response) {
    pm.response = makeResponse(input.response);
  }

  global.pm = pm;

  // ---------------------------------------------------------------- legacy globals

  global.tests = {};
  global.postman = {
    setEnvironmentVariable: function (k, v) { pm.environment.set(k, v); },
    getEnvironmentVariable: function (k) { return pm.environment.get(k); },
    clearEnvironmentVariable: function (k) { pm.environment.unset(k); },
    clearEnvironmentVariables: function () { pm.environment.clear(); },
    setGlobalVariable: function (k, v) { pm.globals.set(k, v); },
    getGlobalVariable: function (k) { return pm.globals.get(k); },
    clearGlobalVariable: function (k) { pm.globals.unset(k); },
    clearGlobalVariables: function () { pm.globals.clear(); },
    getResponseHeader: function (k) { return pm.response ? pm.response.headers.get(k) : undefined; },
    setNextRequest: function () { pm.execution.setNextRequest(); }
  };
  global.environment = pm.environment.toObject();
  global.globals = pm.globals.toObject();
  global.data = {};
  if (pm.response) {
    global.responseBody = pm.response.text();
    global.responseCode = { code: pm.response.code, name: pm.response.status, detail: pm.response.status };
    global.responseHeaders = pm.response.headers.toObject();
    global.responseTime = pm.response.responseTime;
  }

  // ---------------------------------------------------------------- run & collect

  function fail(e) {
    if (state.error) return;
    var line = e && typeof e === 'object' && typeof e.line === 'number' ? e.line : null;
    state.error = { message: errorMessage(e), line: line };
  }
  global.__pw_fail = fail;

  global.__pw_collect = function () {
    if (droppedLogs > 0) {
      state.logs.push({ level: 'warn', message: droppedLogs + ' more console messages were dropped (the limit is ' + MAX_LOGS + ' per script).' });
      droppedLogs = 0;
    }
    Object.keys(global.tests).forEach(function (name) {
      state.tests.push({ name: name, status: global.tests[name] ? 'passed' : 'failed', message: null });
    });
    var mode = typeof body.mode === 'string' ? body.mode : 'none';
    return JSON.stringify({
      variables: { globals: state.globals, collection: state.collection, environment: state.environment, local: state.local },
      tests: state.tests,
      logs: state.logs,
      skip: state.skip,
      error: state.error,
      request: {
        method: String(request.method || 'GET').toUpperCase(),
        url: urlState.base,
        query: urlState.query,
        headers: listItems(headers),
        body: {
          mode: mode,
          language: body.options && body.options.raw && body.options.raw.language || '',
          raw: typeof body.raw === 'string' ? body.raw : toVariableString(body.raw),
          urlencoded: listItems(body.urlencoded),
          formdata: listItems(body.formdata, true)
        }
      }
    });
  };
})(this);
"""#
}
