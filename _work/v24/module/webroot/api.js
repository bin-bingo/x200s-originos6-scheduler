(function () {
  'use strict';

  const HPApp = globalThis.HPApp = globalThis.HPApp || {};
  const WEBAPI_BIN = '/data/adb/hp_scene_n1_live/bin/webapi.sh';
  const PACKAGE_RE = /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/;
  const MODES = Object.freeze(['powersave', 'balance', 'performance', 'fast']);

  class HpApiError extends Error {
    constructor(message, code, extra) {
      super(String(message || '操作失败'));
      this.name = 'HpApiError';
      this.code = code || 'API_ERROR';
      if (extra && typeof extra === 'object') {
        if (Object.prototype.hasOwnProperty.call(extra, 'payload')) this.payload = extra.payload;
      }
    }
  }

  const COMMANDS = Object.freeze({
    'overview': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'modes-get': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'mode-set': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze(['mode']) }),
    'core-set': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze(['core', 'bit']) }),
    'reapply': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze([]) }),
    'apps-list': Object.freeze({ kind: 'read', timeout: 20000, args: Object.freeze([]) }),
    'app-mode-set': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze(['package', 'mode']) }),
    'app-mode-clear': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze(['package']) }),
    'power-live': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'record-start': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze(['interval']) }),
    'record-stop': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze([]) }),
    'record-clear': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze([]) }),
    'record-status': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'record-read': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze(['tail']) }),
    'logs-read': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'snapshot': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'stream-abort': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze(['streamId']) }),
    'governor-status': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'decision-status': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'rules-status': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'rules-save': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze(['jsonb64']) }),
    'rules-clear': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze([]) }),
    'dev-status': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'dev-profiles': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'dev-save': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze(['jsonb64']) }),
    'dev-trial': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze(['jsonb64']) }),
    'dev-lock': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze(['jsonb64']) }),
    'dev-restore': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze([]) }),
    'dev-on': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze([]) }),
    'manage-status': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) }),
    'manage-off': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze([]) }),
    'manage-on': Object.freeze({ kind: 'write', timeout: 10000, args: Object.freeze([]) }),
    'compat-notice': Object.freeze({ kind: 'read', timeout: 6000, args: Object.freeze([]) })
  });

  function validatePackage(value) {
    return typeof value === 'string' && PACKAGE_RE.test(value);
  }

  function isMode(value) {
    return typeof value === 'string' && MODES.indexOf(value) !== -1;
  }

  // JSON->base64url for the fixed b64 argv slots. No JSON text ever reaches
  // a shell grammar: the backend decodes only this alphabet and json.loads.
  function encodeJsonArg(value) {
    const text = JSON.stringify(value);
    if (typeof text !== 'string' || text.length > 60000) throw new HpApiError('参数过大', 'BAD_ARG');
    return btoa(unescape(encodeURIComponent(text))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  }

  function normalizeArg(kind, value) {
    if (kind === 'mode') {
      if (!isMode(value)) throw new HpApiError('无效的模式参数', 'BAD_MODE');
      return value;
    }
    if (kind === 'package') {
      if (!validatePackage(value)) throw new HpApiError('无效的包名参数', 'BAD_PACKAGE');
      return value;
    }
    if (kind === 'core') {
      if (value === 6 || value === '6') return '6';
      if (value === 7 || value === '7') return '7';
      throw new HpApiError('无效的核心编号', 'BAD_CORE');
    }
    if (kind === 'bit') {
      if (value === 0 || value === '0') return '0';
      if (value === 1 || value === '1') return '1';
      throw new HpApiError('无效的核心开关值', 'BAD_BIT');
    }
    if (kind === 'interval') {
      if (value === 1 || value === '1') return '1';
      if (value === 2 || value === '2') return '2';
      if (value === 5 || value === '5') return '5';
      throw new HpApiError('无效的记录间隔', 'BAD_INTERVAL');
    }
    if (kind === 'tail') {
      const n = typeof value === 'number' ? value : (typeof value === 'string' && /^[0-9]+$/.test(value) ? Number(value) : NaN);
      if (!Number.isInteger(n) || n < 1 || n > 7200) throw new HpApiError('无效的记录读取行数', 'BAD_TAIL');
      return String(n);
    }
    if (kind === 'streamId') {
      if (typeof value !== 'string' || !/^hp-stream-[0-9]{1,12}-[0-9]{1,12}$/.test(value)) {
        throw new HpApiError('无效的流标识', 'BAD_STREAM');
      }
      return value;
    }
    if (kind === 'jsonb64') {
      if (typeof value !== 'string' || !/^[A-Za-z0-9_-]{1,87382}$/.test(value)) {
        throw new HpApiError('无效的 JSON 参数', 'BAD_ARG');
      }
      return value;
    }
    throw new HpApiError('无效的参数类型', 'BAD_ARG');
  }

  function buildCommand(command, args) {
    if (typeof command !== 'string' || !Object.prototype.hasOwnProperty.call(COMMANDS, command)) {
      throw new HpApiError('无效的 API 命令', 'BAD_COMMAND');
    }
    const spec = COMMANDS[command];
    const list = args === undefined ? [] : args;
    if (!Array.isArray(list)) throw new HpApiError('无效的参数列表', 'BAD_ARGS');
    if (list.length !== spec.args.length) throw new HpApiError('参数数量不匹配', 'BAD_ARGS');
    const rendered = spec.args.map(function (kind, index) {
      return normalizeArg(kind, list[index]);
    });
    return 'sh "' + WEBAPI_BIN + '" ' + command + (rendered.length ? ' ' + rendered.join(' ') : '');
  }

  function getWindow() {
    return typeof window !== 'undefined' && window ? window : null;
  }

  function getKsu() {
    const win = getWindow();
    if (!win || !win.ksu || typeof win.ksu.exec !== 'function') return null;
    return win.ksu;
  }

  function hasBridge() {
    return getKsu() !== null;
  }

  function normalizeExecResult(raw) {
    if (typeof raw === 'string') {
      return { errno: 0, stdout: raw, stderr: '' };
    }
    if (raw && typeof raw === 'object') {
      const hasEnvelope = Object.prototype.hasOwnProperty.call(raw, 'errno') ||
        Object.prototype.hasOwnProperty.call(raw, 'stdout') ||
        Object.prototype.hasOwnProperty.call(raw, 'stderr');
      if (!hasEnvelope && Object.prototype.hasOwnProperty.call(raw, 'ok')) {
        let text;
        try { text = JSON.stringify(raw); } catch (_) { text = ''; }
        return { errno: 0, stdout: text, stderr: '' };
      }
      let errno = 0;
      if (raw.errno !== undefined && raw.errno !== null && raw.errno !== '') {
        const parsedErrno = Number(raw.errno);
        errno = Number.isFinite(parsedErrno) ? parsedErrno : 1;
      }
      let stdout = '';
      if (typeof raw.stdout === 'string') {
        stdout = raw.stdout;
      } else if (raw.stdout && typeof raw.stdout === 'object') {
        try { stdout = JSON.stringify(raw.stdout); } catch (_) { stdout = ''; }
      } else if (raw.stdout !== undefined && raw.stdout !== null) {
        stdout = String(raw.stdout);
      }
      const stderr = raw.stderr === undefined || raw.stderr === null ? '' : String(raw.stderr);
      return { errno: errno, stdout: stdout, stderr: stderr };
    }
    return { errno: 1, stdout: '', stderr: '' };
  }

  function parseExecResult(raw) {
    const normalized = normalizeExecResult(raw);
    const text = normalized.stdout.trim();
    let parsed;
    try {
      parsed = JSON.parse(text);
    } catch (_) {
      throw new HpApiError('响应格式错误', 'BAD_JSON');
    }
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      throw new HpApiError('响应格式错误', 'BAD_JSON');
    }
    if (parsed.ok === false) {
      const message = parsed.error === undefined || parsed.error === null || parsed.error === ''
        ? '操作失败'
        : String(parsed.error);
      throw new HpApiError(message, parsed.code === undefined || parsed.code === null ? 'BACKEND_ERROR' : String(parsed.code), { payload: parsed });
    }
    if (normalized.errno !== 0) {
      const message = parsed.error === undefined || parsed.error === null || parsed.error === ''
        ? '命令执行失败（errno ' + normalized.errno + '）'
        : String(parsed.error);
      throw new HpApiError(message, parsed.code === undefined || parsed.code === null ? 'ERRNO' : String(parsed.code), { payload: parsed });
    }
    if (parsed.ok !== true) {
      throw new HpApiError('响应格式错误', 'BAD_JSON');
    }
    return parsed;
  }

  let callbackSeq = 0;

  function invokeBridge(command, timeout, rawOutput) {
    const bridge = getKsu();
    if (!bridge) return Promise.reject(new HpApiError('未连接设备', 'NO_BRIDGE'));

    return new Promise(function (resolve, reject) {
      let settled = false;
      let timer = null;
      let callbackName = '';
      let callbackFn = null;

      function cleanup() {
        if (timer !== null) {
          clearTimeout(timer);
          timer = null;
        }
        const win = getWindow();
        if (win && callbackName && win[callbackName] === callbackFn) {
          try { delete win[callbackName]; } catch (_) { win[callbackName] = undefined; }
        }
      }

      function finish(ok, value) {
        if (settled) return;
        settled = true;
        cleanup();
        if (ok) resolve(value); else reject(value);
      }

      callbackName = '__hp_webapi_cb_' + (++callbackSeq);
      callbackFn = function (errno, stdout, stderr) {
        if (arguments.length === 1) {
          if (errno && typeof errno === 'object') {
            finish(true, errno);
            return;
          }
          if (typeof errno === 'string') {
            finish(true, errno);
            return;
          }
          finish(true, { errno: errno, stdout: '', stderr: '' });
          return;
        }
        finish(true, { errno: errno, stdout: stdout, stderr: stderr });
      };
      try {
        callbackFn.toString = function () { return callbackName; };
        callbackFn.timeout = timeout;
      } catch (_) { /* function properties are optional */ }

      const win = getWindow();
      if (win) {
        try { win[callbackName] = callbackFn; } catch (_) { /* still supports direct function callbacks */ }
      }

      timer = setTimeout(function () {
        finish(false, new HpApiError('操作超时（' + timeout + ' ms）', 'TIMEOUT'));
      }, timeout);

      function normalizeBridgeError(err) {
        if (err instanceof HpApiError) return err;
        if (err && typeof err.message === 'string' && err.message) {
          return new HpApiError(err.message, err.code ? String(err.code) : 'BRIDGE_ERROR');
        }
        return new HpApiError(String(err || '桥接调用失败'), 'BRIDGE_ERROR');
      }

      // KernelSU's native interface expects JavaScript strings. The callback
      // is a registry key, not a function value passed across the JNI bridge.
      const optionsText = '{"timeout":' + Number(timeout) + '}';
      const callbackKey = callbackName; // string key registered on window (native callback lookup)
      const callbackDirect = callbackKey;

      try {
        let returned;
        const fn = bridge.exec;
        const arity = fn.length;
        const isAsync = Object.prototype.toString.call(fn) === '[object AsyncFunction]' ||
          (fn.constructor && fn.constructor.name === 'AsyncFunction');

        if (arity === 2 && !isAsync) {
          // Two-argument bridge: timeout is enforced by this wrapper.
          returned = fn.call(bridge, command, callbackDirect);
        } else {
          returned = fn.call(bridge, command, optionsText, callbackDirect);
        }

        // Native KernelSU bridges invoke callbackKey; Promise-only bridges resolve directly.
        const callbackFn0 = win ? win[callbackKey] : null;
        if (returned && typeof returned.then === 'function' && (isAsync || fn.length === 2 || !callbackFn0)) {
          returned.then(function (value) {
            finish(true, value);
          }, function (err) {
            finish(false, normalizeBridgeError(err));
          });
        } else if (returned && typeof returned === 'object' &&
                   (Object.prototype.hasOwnProperty.call(returned, 'errno') ||
                    Object.prototype.hasOwnProperty.call(returned, 'stdout'))) {
          // Some lightweight/mock bridges return the envelope synchronously.
          finish(true, returned);
        }
      } catch (err) {
        finish(false, normalizeBridgeError(err));
      }
    }).then(function (raw) { return rawOutput ? raw : parseExecResult(raw); });
  }

  function callWithTimeout(command, args, timeoutOverride) {
    const spec = Object.prototype.hasOwnProperty.call(COMMANDS, command) ? COMMANDS[command] : null;
    if (!spec) return Promise.reject(new HpApiError('无效的 API 命令', 'BAD_COMMAND'));
    let built;
    try {
      built = buildCommand(command, args === undefined ? [] : args);
    } catch (err) {
      return Promise.reject(err);
    }
    if (!hasBridge()) return Promise.reject(new HpApiError('未连接设备', 'NO_BRIDGE'));
    const timeout = typeof timeoutOverride === 'number' && Number.isFinite(timeoutOverride) && timeoutOverride > 0
      ? timeoutOverride
      : spec.timeout;
    return invokeBridge(built, Math.min(timeout, spec.kind === 'write' ? 10000 : 6000));
  }

  function call(command, args) {
    return callWithTimeout(command, args === undefined ? [] : args, null);
  }

  // Output streams are delivered by KernelSU's official spawn API. Never use
  // ksu.io here: only one bounded, read-only snapshot producer may be active.
  function openStateStream(profile, handlers) {
    var PROFILE_INTERVAL = { screen: 4000, apps: 6000, power: 2000 };
    if (!Object.prototype.hasOwnProperty.call(PROFILE_INTERVAL, profile)) {
      return { cancel: function () {}, failed: function (err) { if (handlers && handlers.onEnd) handlers.onEnd(err || new HpApiError('无效的流配置', 'BAD_STREAM')); } };
    }
    var win = getWindow();
    var bridge = getKsu();
    // The stream id is assigned by webapi.sh and arrives in the hello frame.
    // The client cannot know it before that frame; setStreamId() fills it in.
    var streamId = null;
    var done = false;
    var cancelEmit = null;
    var emitEnd = function (err) {
      if (done) return;
      done = true;
      if (cancelEmit) { try { cancelEmit(); } catch (_) {} }
      if (handlers && handlers.onEnd) handlers.onEnd(err || null);
    };
    if (!win || !bridge || !win.ksu.spawn || typeof win.ksu.spawn !== 'function') {
      setTimeout(function () { emitEnd(new HpApiError('官方流不可用', 'NO_STREAM')); }, 0);
      return { cancel: function () {} };
    }
    var callbackName = '__hp_webstream_' + (++callbackSeq);
    var child = null;
    var localListeners = [];
    var listener = function (name, fn) {
      if (!fn) return;
      if (child && child[name] && child[name].on && typeof child[name].on === 'function') child[name].on('data', fn);
      else localListeners.push({ event: name, callback: fn });
    };
    var endpoint = {
      stdout: { on: function (event, fn) { if (event === 'data') listener('stdout', fn); }, emit: function (event, data) { if (handlers && handlers.onChunk) handlers.onChunk('stdout', String(data)); } },
      stderr: { on: function (event, fn) { if (event === 'data') listener('stderr', fn); }, emit: function (event, data) { if (handlers && handlers.onChunk) handlers.onChunk('stderr', String(data)); } },
      on: function (event, fn) { if (event === 'exit') endpoint._exit = fn; else if (event === 'error') endpoint._error = fn; else localListeners.push({ event: event, callback: fn }); },
      emit: function (event, value) {
        if (event === 'exit') {
          if (endpoint._exit) endpoint._exit(value);
          emitEnd(Number(value) === 0 ? null : new HpApiError('流已结束', 'STREAM_EXIT'));
        } else if (event === 'error') {
          if (endpoint._error) endpoint._error(value);
          emitEnd(value instanceof HpApiError ? value : new HpApiError(value && value.message ? value.message : '流连接失败', 'STREAM_ERROR'));
        }
      }
    };
    cancelEmit = function () {
      localListeners = [];
      var current = getWindow();
      if (current && current[callbackName] === endpoint) {
        try { delete current[callbackName]; } catch (_) { current[callbackName] = undefined; }
      }
    };
    try { win[callbackName] = endpoint; } catch (_) { /* direct callback below */ }
    var base = 'sh "' + WEBAPI_BIN + '" stream ' + profile;
    var options = '{"intervalMs":' + PROFILE_INTERVAL[profile] + '}';
    function adopt(value) {
      if (value && typeof value === 'object' && typeof value.on === 'function' && value.stdout && value.stderr) {
        child = value;
        var pending = localListeners.splice(0);
        for (var i = 0; i < pending.length; i += 1) {
          var entry = pending[i];
          var src = entry.event === 'stdout' ? value.stdout : entry.event === 'stderr' ? value.stderr : value;
          if (src && src.on) src.on(entry.event === 'stdout' || entry.event === 'stderr' ? 'data' : entry.event, entry.callback);
        }
      }
    }
    try {
      var returned;
      // webapi.sh stream takes exactly one argument (the profile). Passing a
      // client-made id here makes its arguments check fail and the stream exit.
      returned = bridge.spawn(base, '[]', options, callbackName);
      if (returned && typeof returned.then === 'function') returned.then(adopt, function (err) { emitEnd(new HpApiError(err && err.message ? err.message : '流连接失败', 'STREAM_ERROR')); });
      else adopt(returned);
    } catch (err) { emitEnd(new HpApiError(err && err.message ? err.message : '流连接失败', 'STREAM_ERROR')); }
    return {
      streamId: streamId,
      setStreamId: function (id) { if (streamId === null) streamId = id; },
      cancel: function () {
        if (done) return;
        done = true;
        cancelEmit();
        if (streamId) call('stream-abort', [streamId]).catch(function () {});
      }
    };
  }
  var streamSeq = 0;
  function abortStateStream(streamId) {
    return call('stream-abort', [streamId]);
  }
  function snapshot() { return call('snapshot', []); }
  // Structured readbacks keep the device's exact signed values. The legacy
  // overview API still uses JSON stdout; no writes are ever retried here.
  function invokeRaw(command, args) {
    if (!hasBridge()) return Promise.reject(new HpApiError('未连接设备', 'NO_BRIDGE'));
    const spec = Object.prototype.hasOwnProperty.call(COMMANDS, command) ? COMMANDS[command] : null;
    if (!spec || spec.kind !== 'read') return Promise.reject(new HpApiError('无效的只读命令', 'BAD_COMMAND'));
    let built;
    try { built = buildCommand(command, args === undefined ? [] : args); } catch (err) { return Promise.reject(err); }
    return invokeBridge(built, spec.timeout, true).then(function (raw) {
      const normalized = normalizeExecResult(raw);
      if (normalized.errno !== 0) {
        let msg = normalized.stderr.trim() || ('命令执行失败（errno ' + normalized.errno + '）');
        try { const e = JSON.parse(normalized.stdout); if (e && e.ok === false && e.error) msg = String(e.error); } catch (_) {}
        throw new HpApiError(msg, 'ERRNO');
      }
      return raw;
    });
  }
  const api = {
    hasBridge: hasBridge,
    overview: function () { return call('overview', []); },
    modesGet: function () { return call('modes-get', []); },
    modeSet: function (mode) { return call('mode-set', [mode]); },
    coreSet: function (core, online) { return call('core-set', [core, online]); },
    reapply: function () { return call('reapply', []); },
    appsList: function () { return call('apps-list', []); },
    appModeSet: function (pkg, mode) { return call('app-mode-set', [pkg, mode]); },
    appModeClear: function (pkg) { return call('app-mode-clear', [pkg]); },
    powerLive: function () { return call('power-live', []); },
    recordStart: function (interval) { return call('record-start', [interval]); },
    recordStop: function () { return call('record-stop', []); },
    recordClear: function () { return call('record-clear', []); },
    recordStatus: function () { return call('record-status', []); },
    recordRead: function (tail) { return call('record-read', [tail === undefined ? 60 : tail]); },
    logsRead: function () { return call('logs-read', []); },
    governorStatus: function () { return call('governor-status', []); },
    decisionStatus: function () { return call('decision-status', []); },
    rulesStatus: function () { return call('rules-status', []); },
    rulesSave: function (doc) { return call('rules-save', [encodeJsonArg(doc)]); },
    rulesClear: function () { return call('rules-clear', []); },
    devStatus: function () { return call('dev-status', []); },
    devProfiles: function () { return call('dev-profiles', []); },
    devSave: function (profile) { return call('dev-save', [encodeJsonArg(profile)]); },
    devTrial: function (profile, meta) { return call('dev-trial', [encodeJsonArg(Object.assign({ profile: profile }, meta || {}))]); },
    devLock: function (id) { return call('dev-lock', [encodeJsonArg({ id: id })]); },
    devRestore: function () { return call('dev-restore', []); },
    devOn: function () { return call('dev-on', []); },
    manageStatus: function () { return call('manage-status', []); },
    manageOff: function () { return call('manage-off', []); },
    manageOn: function () { return call('manage-on', []); },
    compatNotice: function () { return call('compat-notice', []); },
    snapshot: snapshot,
    invokeRaw: invokeRaw,
    openStateStream: openStateStream,
    abortStateStream: abortStateStream,
    _testCallWithTimeout: callWithTimeout
  };

  const apiPure = {
    WEBAPI_BIN: WEBAPI_BIN,
    PACKAGE_RE: PACKAGE_RE,
    MODES: MODES,
    COMMANDS: COMMANDS,
    validatePackage: validatePackage,
    isMode: isMode,
    encodeJsonArg: encodeJsonArg,
    normalizeArg: normalizeArg,
    buildCommand: buildCommand,
    normalizeExecResult: normalizeExecResult,
    parseExecResult: parseExecResult
    ,STREAM_PROFILES: Object.freeze({ screen: 4000, apps: 6000, power: 2000 })
    ,buildStreamCommand: function (profile) {
      if (!Object.prototype.hasOwnProperty.call({ screen: 1, apps: 1, power: 1 }, profile)) throw new HpApiError('无效的流配置', 'BAD_STREAM');
      return 'sh "' + WEBAPI_BIN + '" stream ' + profile;
    }
  };

  HPApp.HpApiError = HpApiError;
  HPApp.api = api;
  HPApp.apiPure = apiPure;
  HPApp.hasBridge = hasBridge;
  HPApp.buildWebApiCommand = buildCommand;
  HPApp.validatePackage = validatePackage;
})();
