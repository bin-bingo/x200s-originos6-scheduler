(function () {
  'use strict';
  const HP = globalThis.HPApp = globalThis.HPApp || {};
  const P = HP.stateClientPure = {};
  const PROFILES = Object.freeze({ screen: 4000, apps: 6000, power: 2000 });
  const DIGEST_RE = /^sha256:[a-f0-9]{64}$/;
  P.PROFILES = PROFILES;
  P.MAX_CHUNK = 256 * 1024;
  P.isObject = function (v) { return v !== null && typeof v === 'object' && !Array.isArray(v); };
  P.isDigest = function (v) { return v === null || (typeof v === 'string' && DIGEST_RE.test(v)); };
  P.parseLine = function (line) {
    if (typeof line !== 'string') return { ok: false, kind: 'bad_json', message: '响应格式错误' };
    let frame;
    try { frame = JSON.parse(line); } catch (_) { return { ok: false, kind: 'bad_json', message: '响应格式错误' }; }
    if (!P.isObject(frame) || frame.v !== 1 || !['hello', 'modes', 'snapshot', 'error', 'bye'].includes(frame.type)) {
      return { ok: false, kind: 'bad_frame', message: '响应格式错误' };
    }
    return { ok: true, kind: frame.type, frame: frame };
  };
  // Chunks are not line boundaries. Keep only one bounded, incomplete line.
  class LineDecoder {
    constructor() { this.buffer = ''; this.overflow = false; }
    push(chunk) {
      const lines = [];
      if (typeof chunk !== 'string' || this.overflow) return lines;
      const parts = (this.buffer + chunk).split('\n');
      this.buffer = parts.pop() || '';
      for (let i = 0; i < parts.length; i += 1) {
        const line = parts[i].replace(/\r$/, '');
        if (line.trim()) lines.push(line);
      }
      // KernelSU's CallbackList delivers one stdout line per data event and
      // does not include the trailing newline. A complete JSON object is
      // therefore a whole frame even when split('\n') found no boundary.
      if (lines.length === 0 && this.buffer.trim().endsWith('}')) {
        try { JSON.parse(this.buffer); lines.push(this.buffer.trim()); this.buffer = ''; } catch (_) {}
      }
      if (this.buffer.length > P.MAX_CHUNK) {
        this.buffer = ''; this.overflow = true; lines.push(null);
      }
      return lines;
    }
    end() {
      const tail = this.overflow ? null : (this.buffer.trim() ? this.buffer.replace(/\r$/, '') : undefined);
      this.buffer = ''; this.overflow = false;
      return tail;
    }
  }
  P.LineDecoder = LineDecoder;

  class StreamValidator {
    constructor(stream, profile) {
      this.stream = stream; this.profile = profile; this.seq = null;
      this.rev = null; this.digest = undefined; this.hasModes = false;
    }
    /** Returns null when acceptable; callers may publish only this null. */
    accept(frame) {
      if (!P.isObject(frame) || frame.v !== 1 || frame.stream !== this.stream || typeof frame.type !== 'string') return '响应格式错误';
      if (frame.type === 'error') return '流错误：' + (typeof frame.message === 'string' && frame.message ? frame.message : '读取失败');
      if (frame.type === 'bye') return null;
      if (!['hello', 'modes', 'snapshot'].includes(frame.type)) return '响应格式错误';
      if (frame.type === 'hello') {
        if (this.seq !== null) return '响应格式错误';
        if (frame.profile !== undefined && frame.profile !== this.profile) return '响应格式错误';
        // The wire protocol's hello frame has no seq field; it is the
        // implicit sequence baseline (0) for the frames that follow.
        this.seq = 0;
        return null;
      }
      if (this.seq === null) return '响应格式错误';
      if (!Number.isSafeInteger(frame.seq) || frame.seq < 0 || frame.seq <= this.seq) return '响应格式错误';
      if (!P.isDigest(frame.modesDigest === undefined ? null : frame.modesDigest)) return '响应格式错误';
      if (!Number.isFinite(frame.rev) || frame.rev < 0 || !Number.isFinite(frame.generatedAtMs) || frame.generatedAtMs <= 0) return '响应格式错误';
      if (this.hasModes && frame.modesDigest !== this.digest) return 'MODES_DIGEST';
      if (frame.type === 'modes') {
        if (!P.isObject(frame.modes)) return '响应格式错误';
        this.digest = frame.modesDigest === undefined ? null : frame.modesDigest;
        this.hasModes = true;
      }
      this.seq = frame.seq;
      this.rev = frame.rev;
      return null;
    }
  }
  P.StreamValidator = StreamValidator;
  P.validateSnapshot = function (data) {
    if (!P.isObject(data) || data.ok !== true || data.v !== 1 || typeof data.version !== 'string') return '响应格式错误';
    if (!Number.isFinite(data.rev) || data.rev < 0 || !Number.isFinite(data.generatedAtMs) || data.generatedAtMs <= 0) return '响应格式错误';
    if (data.modesDigest !== undefined && !P.isDigest(data.modesDigest)) return '响应格式错误';
    if (data.metrics !== undefined && data.metrics !== null && !P.isObject(data.metrics)) return '响应格式错误';
    if (data.recorder !== undefined && data.recorder !== null && !P.isObject(data.recorder)) return '响应格式错误';
    if (data.modes !== undefined && data.modes !== null) {
      if (!P.isObject(data.modes)) return '响应格式错误';
      const rawModes = data.modes.modes;
      let modes;
      if (Array.isArray(rawModes)) modes = rawModes;
      else if (P.isObject(rawModes)) modes = Object.keys(rawModes).map(function (id) { return Object.assign({ id: id }, rawModes[id]); });
      else return '响应格式错误';
      if (!['powersave', 'balance', 'performance', 'fast'].every(function (id) { return modes.some(function (m) { return m && m.id === id; }); })) return '响应格式错误';
    }
    return null;
  };
  P.replaceSnapshot = function (prev, patch) {
    if (!P.isObject(patch)) return null;
    return Object.assign({}, prev || {}, patch);
  };
  P.canPublish = function (meta, incoming, current) {
    if (!P.isObject(meta) || !meta.connected) return false;
    if (typeof meta.visible === 'function' && !meta.visible()) return false;
    if (!Number.isFinite(incoming.gen) || !Number.isFinite(current.gen) || incoming.gen !== current.gen) return false;
    if (!Number.isFinite(incoming.gatedAtMs) || incoming.gatedAtMs < 1104537600000) return false;
    if (Number.isFinite(current.gatedAtMs) && incoming.gatedAtMs < current.gatedAtMs) return false;
    if (incoming.phase !== 'write' && Number.isFinite(current.rev) && incoming.rev < current.rev) return false;
    if (incoming.modesDigest !== current.modesDigest && current.modesDigest) return false;
    return true;
  };
  P.backoff = function (n) { return Math.max(250, Math.min(12000, 500 * Math.pow(2, Math.max(0, n)))); };

  class StateClient {
    constructor(options) {
      this.opts = options || {};
      this.api = this.opts.api;
      this.profile = Object.prototype.hasOwnProperty.call(PROFILES, this.opts.profile) ? this.opts.profile : 'screen';
      this.onState = typeof this.opts.onState === 'function' ? this.opts.onState : function () {};
      const timers = this.opts.timers || {};
      this.setT = typeof timers.setTimeout === 'function' ? timers.setTimeout.bind(timers)
        : (typeof window !== 'undefined' && typeof window.setTimeout === 'function' ? window.setTimeout.bind(window) : setTimeout);
      this.clearT = typeof timers.clearTimeout === 'function' ? timers.clearTimeout.bind(timers)
        : (typeof window !== 'undefined' && typeof window.clearTimeout === 'function' ? window.clearTimeout.bind(window) : clearTimeout);
      this.now = typeof timers.now === 'function' ? timers.now.bind(timers) : Date.now;
      this.gen = 0; this.running = false; this.destroyed = false;
      this.stream = null; this.streamGen = 0; this.decoder = null; this.validator = null;
      this.timer = null; this.pending = false; this.fallback = false; this.failures = 0;
      this.lastRev = -1; this.lastGeneratedAtMs = 0; this.lastModesDigest = null;
      this.snapseq = 0; this.snapshotInFlightGen = 0; this.modesFresh = false;
    }
    isVisible() { return typeof this.opts.isVisible === 'function' ? this.opts.isVisible() !== false : true; }
    start() {
      if (this.destroyed || this.running) return this;
      this.running = true;
      this.gen += 1;
      this.arm(0);
      return this;
    }
    stop() {
      this.running = false;
      this.gen += 1;
      this.clearTimer();
      this.closeStream();
    }
    setProfile(profile) {
      if (!Object.prototype.hasOwnProperty.call(PROFILES, profile) || this.destroyed) return false;
      if (this.profile === profile) return true;
      this.profile = profile;
      this.gen += 1; this.failures = 0;
      this.clearTimer(); this.closeStream();
      if (this.running) this.arm(0);
      return true;
    }
    arm(delay) {
      this.clearTimer();
      if (!this.running || this.destroyed || !this.isVisible()) return;
      const gen = this.gen;
      this.timer = this.setT(function () {
        this.timer = null;
        if (gen === this.gen && this.running && this.isVisible()) this.tick();
      }.bind(this), delay);
    }
    clearTimer() { if (this.timer !== null) this.clearT(this.timer); this.timer = null; }
    closeStream() {
      this.streamGen += 1;
      if (this.stream) {
        const s = this.stream; this.stream = null;
        try { s.cancel(); } catch (_) {}
      }
      this.decoder = null; this.validator = null;
    }
    fail(err, fallback) {
      if (!this.running || this.destroyed) return;
      this.failures += 1;
      this.closeStream();
      this.fallback = fallback !== undefined;
      const message = err && err.message ? err.message : '读取失败';
      this.publish({ error: message }, { source: 'error', revision: this.lastRev });
      this.arm(P.backoff(this.failures));
    }
    publish(patch, meta) {
      if (!this.running || this.destroyed || !this.isVisible()) return;
      this.onState(patch, Object.assign({ source: 'stream', revision: null, generatedAtMs: this.lastGeneratedAtMs, connected: true }, meta || {}));
    }
    tick() {
      if (this.pending || this.destroyed || !this.running || !this.isVisible()) return;
      const gen = this.gen;
      this.fallback = false;
      if (typeof this.api.openStateStream !== 'function') {
        this.fallback = true;
        this.refreshSnapshot();
        return;
      }
      this.pending = true;
      const streamKey = ++this.streamGen;
      const decoder = this.decoder = new LineDecoder();
      const received = new Map();
      let validator = null;
      let firstStamp = 0;
      let cleanBye = false;
      let acceptedNonHello = false;
      const processLine = (line) => {
        if (gen !== this.gen || streamKey !== this.streamGen || this.destroyed) return;
        const parsed = P.parseLine(line);
        if (!parsed.ok) { this.fail(new Error(parsed.message), true); return; }
        const frame = parsed.frame;
        if (frame.type !== 'hello') {
          const count = received.get(frame.type) || 0;
          if (count >= (frame.type === 'snapshot' ? 16 : 2)) { this.fail(new Error('响应格式错误'), true); return; }
          received.set(frame.type, count + 1);
        }
        if (!validator) {
          if (frame.type !== 'hello') { this.fail(new Error('响应格式错误'), true); return; }
          if (typeof frame.stream !== 'string' || !frame.stream || frame.stream.length > 128) { this.fail(new Error('响应格式错误'), true); return; }
          validator = this.validator = new StreamValidator(frame.stream, this.profile);
          if (this.stream && typeof this.stream.setStreamId === 'function') this.stream.setStreamId(frame.stream);
        }
        // Every stream starts at a seq-less hello frame, then a policy frame
        // and a snapshot. The validator enforces monotonic sequence after it.
        if (frame.type === 'modes' && this.lastModesDigest !== null &&
            (frame.modesDigest || null) !== this.lastModesDigest) {
          this.fail(new Error('策略版本不一致，正在重新同步'), false); return;
        }
        const issue = validator.accept(frame);
        if (issue) { this.fail(new Error(issue === 'MODES_DIGEST' ? '策略版本不一致，正在重新同步' : issue), true); return; }
        if (frame.type === 'bye') {
          this.pending = false;
          this.failures = 0;
          if (frame.reason === 'lease-expired') { cleanBye = true; return; }
          this.fail(new Error('流已结束：' + (typeof frame.reason === 'string' ? frame.reason : '未说明')), true);
          return;
        }
        if (frame.type === 'hello') return;
        acceptedNonHello = true;
        if (!firstStamp) firstStamp = frame.generatedAtMs;
        if (frame.generatedAtMs < firstStamp) { this.fail(new Error('响应格式错误'), true); return; }
        this.pending = false;
        this.failures = 0;
        if (frame.type === 'modes') {
          validator.lastModesDigest = this.lastModesDigest = frame.modesDigest || null;
          this.modesFresh = true;
          if (frame.modes.camera === undefined && this.lastModes && this.lastModes.camera !== undefined) frame.modes.camera = this.lastModes.camera;
          if (frame.modesDigest !== undefined && this.lastSnapshot && this.lastSnapshot.modesDigest && this.lastSnapshot.modesDigest !== frame.modesDigest) {
            this.publish({ modes: frame.modes, error: '策略版本不一致，重新连接中' }, { source: 'error', generatedAtMs: frame.generatedAtMs, revision: frame.rev });
            this.fail(new Error('策略版本不一致，重新连接中'), false); return;
          }
          this.lastModes = frame.modes;
          this.publish({ modes: frame.modes }, { source: 'stream', generatedAtMs: frame.generatedAtMs, revision: frame.rev });
          return;
        }
        if (this.lastModesDigest !== null && (frame.modesDigest || null) !== this.lastModesDigest) {
          this.fail(new Error('策略版本不一致，正在重新同步'), false); return;
        }
        if (this.lastModesDigest === null) this.lastModesDigest = frame.modesDigest || null;
        this.lastSnapshot = frame;
        this.lastGeneratedAtMs = Math.max(this.lastGeneratedAtMs || 0, frame.generatedAtMs);
        this.lastRev = Math.max(this.lastRev, frame.rev);
        this.publish({ snapshot: frame }, { source: 'stream', generatedAtMs: frame.generatedAtMs, revision: frame.rev });
      };
      let handle;
      let currentHandle = null;
      try {
        handle = this.api.openStateStream(this.profile, {
          onChunk: (kind, chunk) => {
            if (gen !== this.gen || streamKey !== this.streamGen || this.destroyed) return;
            if (kind === 'stderr' || typeof chunk !== 'string') return;
            const lines = decoder.push(chunk);
            for (let i = 0; i < lines.length; i += 1) {
              if (lines[i] === null) { this.fail(new Error('流帧过大或未分隔'), true); return; }
              processLine(lines[i]);
            }
          },
          onEnd: (err) => {
            if (gen !== this.gen || streamKey !== this.streamGen) return;
            this.stream = null; this.decoder = null; this.validator = null; this.pending = false;
            if (!err && (cleanBye || acceptedNonHello)) { this.failures = 0; this.arm(0); return; }
            if (!err && !currentHandle) { this.fail(new Error('流连接中断'), true); return; }
            this.fail(err || new Error('流已结束，重新连接中'), true);
          }
        });
      } catch (err) { this.pending = false; this.fail(err, true); return; }
      if (!handle || typeof handle.cancel !== 'function') { this.pending = false; this.fail(new Error('官方流不可用'), true); return; }
      if (gen === this.gen && streamKey === this.streamGen) this.stream = currentHandle = handle;
    }
    /** All write actions call this; timeout never triggers direct replay. */
    refreshSnapshot() {
      if (this.destroyed || !this.running || !this.isVisible()) return Promise.resolve(null);
      const gen = this.gen;
      if (this.snapshotInFlightGen === gen) return Promise.resolve(null);
      this.snapshotInFlightGen = gen;
      const key = ++this.snapseq;
      let request;
      try { request = typeof this.api.snapshot === 'function' ? this.api.snapshot() : Promise.reject(new Error('官方流不可用')); }
      catch (err) { request = Promise.reject(err); }
      return Promise.resolve(request).then((data) => {
        if (key !== this.snapseq || gen !== this.gen || !this.running || this.destroyed || !this.isVisible()) return null;
        const issue = P.validateSnapshot(data);
        if (issue) throw new Error(issue);
        if (data.rev < this.lastRev || (this.lastModesDigest && data.modesDigest !== undefined && data.modesDigest !== this.lastModesDigest)) {
          throw new Error('状态版本已变化，重新同步中');
        }
        this.modesFresh = true;
        if (data.modes) {
          this.lastModes = data.modes;
          this.lastModesDigest = data.modesDigest || null;
        }
        if (data.modesDigest !== undefined) this.lastModesDigest = data.modesDigest;
        this.lastRev = Math.max(this.lastRev, data.rev);
        this.lastGeneratedAtMs = Math.max(this.lastGeneratedAtMs || 0, data.generatedAtMs);
        this.lastSnapshot = data;
        this.failures = 0; this.fallback = false;
        const patch = { snapshot: data };
        if (this.lastModes) patch.modes = this.lastModes;
        this.publish(patch, { source: 'snapshot', generatedAtMs: data.generatedAtMs, revision: data.rev });
        return data;
      }).catch((err) => {
        if (key === this.snapseq && gen === this.gen && this.running && !this.destroyed && this.isVisible()) {
          this.publish({ error: err && err.message ? err.message : '读取失败' }, { source: 'error', revision: this.lastRev });
        }
        return null;
      }).finally(() => {
        if (this.snapshotInFlightGen === gen) this.snapshotInFlightGen = 0;
      });
    }
  }
  P.createStatePatch = function (previous, incoming) { return P.replaceSnapshot(previous, incoming); };
  HP.StateClient = StateClient;
  HP.stateClientPure = P;
})();
