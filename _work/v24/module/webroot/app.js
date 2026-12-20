(function () {
  'use strict';

  const HPApp = globalThis.HPApp = globalThis.HPApp || {};
  const MODE_ORDER = Object.freeze(['powersave', 'balance', 'performance', 'fast']);
  const MODE_LABELS = Object.freeze({
    powersave: '省电',
    balance: '均衡',
    performance: '性能',
    fast: '极速',
    pedestal: '底座'
  });

  // Real static policy caps from the X200s policy tables (preview only).
  // These are policy limits only. No live metric is fabricated in preview mode.
  const PREVIEW_MODES = Object.freeze([
    Object.freeze({
      id: 'powersave',
      label: '省电',
      description: '压低三簇上限，CPU6 离线，优先续航。',
      cpuMin: Object.freeze([339000, 622000, 798000]),
      cpuMax: Object.freeze([1400000, 1300000, 1400000]),
      gpuIndex: 36,
      ddrMin: 754000000,
      eas: Object.freeze([6, 4, 4]),
      topApp: '0-5,7'
    }),
    Object.freeze({
      id: 'balance',
      label: '均衡',
      description: '均衡三簇频率与 GPU 上限，适合日常使用。',
      cpuMin: Object.freeze([339000, 622000, 798000]),
      cpuMax: Object.freeze([1800000, 2100000, 2100000]),
      gpuIndex: 24,
      ddrMin: 754000000,
      eas: Object.freeze([12, 10, 10]),
      topApp: '0-7'
    }),
    Object.freeze({
      id: 'performance',
      label: '性能',
      description: '抬高三簇上限并预留下限，释放持续性能。',
      cpuMin: Object.freeze([700000, 800000, 798000]),
      cpuMax: Object.freeze([2100000, 2500000, 2700000]),
      gpuIndex: 8,
      ddrMin: 2067000000,
      eas: Object.freeze([24, 22, 22]),
      topApp: '0-7'
    }),
    Object.freeze({
      id: 'fast',
      label: '极速',
      description: '接近上限的三簇与 GPU 策略，适合重载场景。',
      cpuMin: Object.freeze([700000, 800000, 798000]),
      cpuMax: Object.freeze([2200000, 2800000, 3100000]),
      gpuIndex: 6,
      ddrMin: 2067000000,
      eas: Object.freeze([25, 25, 25]),
      topApp: '0-7'
    })
  ]);

  const PREVIEW_CAMERA = Object.freeze({
    enabled: true,
    label: '相机增强',
    boostScope: 'powersave:app',
    packages: Object.freeze(['com.android.camera', 'com.vivo.gallery'])
  });

  function defaultLabelResolver(entry) {
    const pkg = entry && typeof entry.package === 'string' ? entry.package : '';
    if (entry && Array.isArray(entry.names) && entry.names.indexOf(pkg) !== -1) {
      for (let i = 0; i < entry.names.length; i += 1) {
        if (typeof entry.names[i] === 'string' && entry.names[i].trim() && entry.names[i].trim() !== pkg) return entry.names[i].trim();
      }
    }
    if (entry && typeof entry.rawLabel === 'string' && entry.rawLabel.trim()) return entry.rawLabel.trim();
    if (entry && Array.isArray(entry.names)) {
      for (let i = 0; i < entry.names.length; i += 1) {
        if (typeof entry.names[i] === 'string' && entry.names[i].trim()) return entry.names[i].trim();
      }
    }
    return pkg;
  }

  class LabelQueue {
    constructor(options) {
      const opts = options && typeof options === 'object' ? options : {};
      this.concurrency = Number.isInteger(opts.concurrency) && opts.concurrency > 0 ? opts.concurrency : 4;
      this.resolver = typeof opts.resolver === 'function' ? opts.resolver : defaultLabelResolver;
      this.generation = 0;
      this.cache = new Map();
    }

    clearCache() {
      this.cache.clear();
    }

    cancel() {
      this.generation += 1;
      return this.generation;
    }

    async resolve(entries, onLabel, onDone) {
      const generation = ++this.generation;
      const list = Array.isArray(entries) ? entries.slice() : [];
      const self = this;
      let cursor = 0;

      async function worker() {
        while (true) {
          if (generation !== self.generation) return;
          const index = cursor;
          cursor += 1;
          if (index >= list.length) return;
          const entry = list[index];
          if (!entry || typeof entry.package !== 'string' || !entry.package) continue;
          const pkg = entry.package;
          let label;
          if (self.cache.has(pkg)) {
            label = self.cache.get(pkg);
          } else {
            try {
              label = await self.resolver(entry);
            } catch (_) {
              label = pkg;
            }
            if (typeof label !== 'string' || !label.trim()) label = pkg;
            label = label.trim();
            if (generation === self.generation) self.cache.set(pkg, label);
          }
          if (generation !== self.generation) return;
          if (typeof onLabel === 'function') {
            try { onLabel(pkg, label, generation); } catch (_) { /* listener failure must not stop queue */ }
          }
        }
      }

      const workerCount = Math.min(this.concurrency, list.length);
      const workers = [];
      for (let i = 0; i < workerCount; i += 1) workers.push(worker());
      await Promise.all(workers);
      if (generation === this.generation && typeof onDone === 'function') {
        try { onDone(generation); } catch (_) { /* ignore listener errors */ }
      }
      return generation;
    }
  }

  HPApp.PREVIEW_MODES = PREVIEW_MODES;
  HPApp.PREVIEW_CAMERA = PREVIEW_CAMERA;
  HPApp.LabelQueue = LabelQueue;
  HPApp.MODE_ORDER = MODE_ORDER;
  HPApp.MODE_LABELS = MODE_LABELS;
  HPApp.normalizeModes = function (raw) {
    if (!raw || typeof raw !== 'object') return null;
    const byId = new Map();
    const source = Array.isArray(raw) ? raw : (raw.modes && typeof raw.modes === 'object' && !Array.isArray(raw.modes) ? raw.modes : null);
    if (!source) return null;
    const isVector = function (a) { return Array.isArray(a) && a.length === 3 && a.every(function (n) { return typeof n === 'number' && Number.isFinite(n); }); };
    const isNumber = function (a) { return typeof a === 'number' && Number.isFinite(a); };
    const add = function (id, item) {
      if (MODE_ORDER.indexOf(id) === -1 || !item || typeof item !== 'object' || byId.has(id)) return;
      const display = item.display && typeof item.display === 'object' ? item.display : {};
      byId.set(id, {
        id: id, label: typeof item.label === 'string' && item.label ? item.label : MODE_LABELS[id],
        desc: typeof item.description === 'string' && item.description ? item.description : (typeof item.usage === 'string' ? item.usage : ''),
        cpuMax: isVector(item.maxKHz) ? item.maxKHz : (isVector(item.cpuMax) ? item.cpuMax : []),
        cpuMin: isVector(item.minKHz) ? item.minKHz : (isVector(item.cpuMin) ? item.cpuMin : []),
        gpuIndex: isNumber(item.gpuIndex) ? item.gpuIndex : null,
        ddrMin: isNumber(item.ddrHz) ? item.ddrHz : (isNumber(item.ddrMin) ? item.ddrMin : null),
        eas: isVector(item.eas) ? item.eas : [], topApp: typeof item.topApp === 'string' ? item.topApp : '',
        display: display, cpu6Online: item.cpu6Online, cpu7Online: item.cpu7Online
      });
    };
    if (Array.isArray(source)) source.forEach(function (item) { if (item) add(item.id, item); });
    else MODE_ORDER.forEach(function (id) { add(id, source[id]); });
    if (!byId.size) return null;
    return { modes: MODE_ORDER.filter(function (id) { return byId.has(id); }).map(function (id) { return byId.get(id); }),
      camera: raw.camera && typeof raw.camera === 'object' ? raw.camera : null, version: raw.version };
  };
  // Reads coalesce; explicit refreshes rerun once after an occupied worker. Device writes are never aborted.
  // Normalize both the public map format and the legacy UI array format.
  HPApp.createFlight = function (request) {
    let active = null, rerun = false, disposed = false;
    const run = async function () {
      do { rerun = false; await request(); if (disposed) return null; } while (rerun && !disposed);
      return null;
    };
    const launch = function () {
      const p = run(); active = p;
      p.finally(function () { if (active === p) active = null; }).catch(function () {});
      return p;
    };
    return {
      get: function (force) { if (active) { if (force) rerun = true; return active; } return launch(); },
      pending: function () { return !!active; }, dispose: function () { disposed = true; rerun = false; active = null; },
      idle: function () { return !active; }
    };
  };

  if (typeof document === 'undefined') return;

  const api = HPApp.api;
  const $ = function (id) { return document.getElementById(id); };

  function paintText(node, value) {
    if (!node) return false;
    const text = value === undefined || value === null ? '' : String(value);
    if (node.textContent === text) return false;
    node.textContent = text;
    return true;
  }
  function setText(node, value) { paintText(node, value); }

  function show(node, visible) {
    if (node) node.hidden = !visible;
  }

  function clearChildren(node) {
    if (!node) return;
    while (node.firstChild) node.removeChild(node.firstChild);
  }

  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined && text !== null) node.textContent = String(text);
    return node;
  }

  function paintPill(node, text, tone) {
    if (!node) return;
    const cls = 'pill' + (tone ? ' ' + tone : '');
    if (node.className !== cls) node.className = cls;
    paintText(node, text);
  }
  function setPill(node, text, tone) { paintPill(node, text, tone); }

  function finiteOrNull(value) {
    return typeof value === 'number' && Number.isFinite(value) ? value : null;
  }

  function errorMessage(err, fallback) {
    if (err && typeof err.message === 'string' && err.message.trim()) return err.message.trim();
    return fallback || '操作失败';
  }

  function isDocumentHidden() {
    return !!document.hidden;
  }

  function pad2(value) {
    return value < 10 ? '0' + value : String(value);
  }

  function formatClock(ms) {
    if (finiteOrNull(ms) === null) return '--';
    const date = new Date(ms);
    if (Number.isNaN(date.getTime())) return '--';
    return pad2(date.getHours()) + ':' + pad2(date.getMinutes()) + ':' + pad2(date.getSeconds());
  }

  function fmtSignedPower(mw) {
    return HPApp.formatSignedPower(mw);
  }

  function powerDirection(mw) {
    const value = finiteOrNull(mw);
    if (value === null) return '--';
    if (value < 0) return '放电';
    if (value > 0) return '充电';
    return '零功率';
  }

  function fmtVoltage(uv) {
    const value = finiteOrNull(uv);
    return value === null ? '--' : (value / 1000000).toFixed(3) + ' V';
  }

  function fmtCurrent(ua) {
    const value = finiteOrNull(ua);
    return value === null ? '--' : (Math.abs(value) / 1000).toFixed(1) + ' mA';
  }

  function fmtTemp(mc) {
    const value = finiteOrNull(mc);
    return value === null ? '--' : (value / 1000).toFixed(1) + ' °C';
  }

  function fmtRawMilliC(mc) {
    const value = finiteOrNull(mc);
    return value === null ? '' : Math.round(value) + ' mC';
  }

  function fmtCapacity(capacity) {
    const value = finiteOrNull(capacity);
    if (value === null) return '--';
    return (Number.isInteger(value) ? String(value) : value.toFixed(1)) + '%';
  }

  function fmtFreq(khz) {
    const value = finiteOrNull(khz);
    if (value === null) return '--';
    const abs = Math.abs(value);
    if (abs >= 1000000) return (value / 1000000).toFixed(2) + ' GHz';
    if (abs >= 1000) return (value / 1000).toFixed(0) + ' MHz';
    return value.toFixed(0) + ' kHz';
  }

  function fmtShortFreq(khz) {
    const value = finiteOrNull(khz);
    if (value === null) return '--';
    if (Math.abs(value) >= 1000000) {
      return (value / 1000000).toFixed(2).replace(/0+$/, '').replace(/\.$/, '') + 'G';
    }
    return Math.round(value / 1000) + 'M';
  }

  function fmtFreqRange(minKhz, maxKhz) {
    const min = finiteOrNull(minKhz);
    const max = finiteOrNull(maxKhz);
    if (min === null && max === null) return '--';
    return fmtShortFreq(min) + '–' + fmtShortFreq(max);
  }

  function fmtGhzValue(khz) {
    const value = finiteOrNull(khz);
    return value === null ? '--' : (value / 1000000).toFixed(2);
  }

  function fmtDdrHz(hz) {
    const value = finiteOrNull(hz);
    if (value === null) return '--';
    const mhz = value / 1000000;
    return (Number.isInteger(mhz) ? String(mhz) : mhz.toFixed(1)) + ' MHz';
  }

  function fmtStorageKb(kb) {
    const value = finiteOrNull(kb);
    if (value === null) return '--';
    if (value >= 1048576) return (value / 1048576).toFixed(1) + ' GB';
    if (value >= 1024) return (value / 1024).toFixed(0) + ' MB';
    return value.toFixed(0) + ' KB';
  }

  function fmtDuration(seconds) {
    const value = finiteOrNull(seconds);
    if (value === null) return '--';
    if (value < 60) return value.toFixed(1) + ' s';
    const total = Math.round(value);
    const minutes = Math.floor(total / 60);
    const secs = total % 60;
    if (minutes >= 60) {
      const hours = Math.floor(minutes / 60);
      const remainMin = minutes % 60;
      return hours + ' 小时 ' + remainMin + ' 分';
    }
    return minutes + ' 分 ' + secs + ' 秒';
  }

  function safeDisplayScalar(value) {
    if (typeof value === 'string') return value.trim() ? value : '--';
    if (typeof value === 'number' && Number.isFinite(value)) return String(value);
    return '--';
  }

  function displayListValues(list) {
    if (!Array.isArray(list)) return null;
    const values = [];
    for (let i = 0; i < list.length; i += 1) {
      const entry = list[i];
      if (typeof entry === 'string' && entry.trim()) values.push(entry);
      else if (typeof entry === 'number' && Number.isFinite(entry)) values.push(String(entry));
    }
    return values;
  }

  function modeLabel(mode) {
    return MODE_LABELS[mode] || (typeof mode === 'string' && mode ? mode : '--');
  }

  function normalizeMode(value) {
    return MODE_ORDER.indexOf(value) !== -1 ? value : null;
  }

  function normalizeInterval(value) {
    if (value === 1 || value === '1') return 1;
    if (value === 2 || value === '2') return 2;
    if (value === 5 || value === '5') return 5;
    return null;
  }

  const state = {
    connected: false,
    activeTab: 'overview',
    scroll: new Map(),
    timer: null,
    toastTimer: null,
    chartRaf: null,
    overview: null,
    overviewError: null,
    overviewSeq: 0,
    overviewPending: null,
    overviewUpdatedAt: null,
    modes: null,
    modesError: null,
    modesSeq: 0,
    modesPending: null,
    modesLoading: false,
    modesLoaded: false,
    renderedModesKey: null,
    pendingMode: null,
    pendingCore: new Set(),
    pendingReapply: false,
    scheduleActionError: null,
    coreRefs: new Map(),
    modeCards: new Map(),
    apps: {
      items: [],
      byPkg: new Map(),
      total: null,
      loaded: false,
      loading: false,
      error: null,
      actionError: null,
      query: '',
      filter: 'all',
      visibleLimit: 60,
      seq: 0,
      pending: new Set(),
      labels: new Map(),
      rowRefs: new Map(),
      renderRaf: 0
    },
    labelQueue: new LabelQueue({ concurrency: 4 }),
    power: {
      live: null,
      liveError: null,
      liveSeq: 0,
      livePending: null,
      liveUpdatedAt: null,
      samples: new HPApp.RingBuffer(60),
      recording: false,
      statusLoaded: false,
      statusError: null,
      recordError: null,
      intervalSec: 2,
      intervalTouched: false,
      count: null,
      pendingAction: null,
      meta: {},
      readResult: null,
      recordSeq: 0,
      recordPending: null
    },
    logs: { loading: false, seq: 0, loaded: false, expanded: false },
    timers: { overview: null, modes: null, foreground: null, power: null, record: null },
    stateClient: null,
    streamStatus: { state: 'idle', error: null, source: null, generatedAtMs: null },
    staleModesNotice: null
  };

  function showToast(message) {
    const node = $('toast');
    if (!node) return;
    const text = String(message === undefined || message === null ? '' : message);
    if (state.toastText === text && node.classList.contains('show')) return;
    node.textContent = text;
    state.toastText = text;
    node.classList.add('show');
    if (state.toastTimer) clearTimeout(state.toastTimer);
    state.toastTimer = setTimeout(function () {
      state.toastTimer = null;
      state.toastText = '';
      node.classList.remove('show');
    }, 2800);
  }

  function isCameraLocked() {
    if (!state.connected || !state.overview) return false;
    const ov = state.overview;
    if (ov.cameraBoost === true) return true;
    return typeof ov.effectiveMode === 'string' && ov.effectiveMode.indexOf('camera:') === 0;
  }

  function isRecording() {
    if (state.power.recording === true) return true;
    return !!(state.overview && state.overview.recording === true);
  }

  function currentRecordingInterval() {
    return normalizeInterval(state.power.intervalSec) || 2;
  }

  function getCoreOnline(core) {
    const cores = state.overview && Array.isArray(state.overview.cores) ? state.overview.cores : [];
    for (let i = 0; i < cores.length; i += 1) {
      const item = cores[i];
      if (item && Number(item.id) === core) {
        return typeof item.online === 'boolean' ? item.online : null;
      }
    }
    return null;
  }

  function isScheduleWriteBusy() {
    return !!state.pendingMode || state.pendingReapply || state.pendingCore.size > 0;
  }

  function buildCoreCards() {
    const grid = $('coreGrid');
    if (!grid || state.coreRefs.size > 0) return;
    clearChildren(grid);
    for (let id = 0; id < 8; id += 1) {
      const card = el('div', 'core-card'), head = el('div', 'core-head');
      const stateEl = el('span', 'core-state', '--'), freq = el('strong', 'core-freq', '--');
      const range = el('span', 'core-range', '--');
      head.append(el('span', 'core-id', 'CPU ' + id), stateEl);
      card.append(head, freq, range); grid.append(card);
      state.coreRefs.set(id, { card: card, stateEl: stateEl, freq: freq, range: range });
    }
  }

  function paintCoreCards() {
    const refs = state.coreRefs;
    if (!refs.size && state.connected) buildCoreCards();
    const ov = state.overview;
    const cores = ov && Array.isArray(ov.cores) ? ov.cores : null;
    let onlineCount = 0, knownCount = 0;
    for (let id = 0; id < 8; id += 1) {
      const ref = refs.get(id);
      if (!ref) continue;
      const core = cores ? cores.find(function (item) { return item && Number(item.id) === id; }) || null : null;
      const online = core && typeof core.online === 'boolean' ? core.online : null;
      const cls = 'core-card' + (online === true ? ' online' : (online === false ? ' offline' : ''));
      if (ref.card.className !== cls) ref.card.className = cls;
      if (online !== null) knownCount += 1;
      if (online === true) onlineCount += 1;
      const missing = !state.connected || !core;
      paintText(ref.stateEl, online === null ? '--' : (online ? '在线' : '离线'));
      paintText(ref.freq, missing || online === false ? '--' : fmtFreq(core.freq));
      paintText(ref.range, missing ? '--' : fmtFreqRange(core.min, core.max));
      if (!missing) ref.range.title = 'min ' + fmtFreq(core.min) + ' · max ' + fmtFreq(core.max);
    }
    paintText($('ovCpuOnline'), '在线 ' + (state.connected && ov && cores && knownCount ? onlineCount : '--') + ' / 8');
  }

  function paintTagList(node, values, empty, absent) {
    if (!node) return;
    const list = values === null ? [absent] : (values.length ? values : [empty]);
    const key = JSON.stringify(list);
    if (node.dataset.painted === key) return;
    clearChildren(node);
    list.forEach(function (item) { node.append(el(node.tagName === 'UL' ? 'li' : 'span', '', item)); });
    node.dataset.painted = key;
  }

  function renderHeader() {
    const connected = state.connected;
    const ov = state.overview;
    const err = state.overviewError;
    const envBadge = $('envBadge');
    const envText = $('envBadgeText');
    const previewBanner = $('previewBanner');
    const phaseBadge = $('phaseBadge');
    const engineBadge = $('engineBadge');
    const foregroundBadge = $('foregroundBadge');
    const cameraBadge = $('cameraBadge');
    const recordingBadge = $('recordingBadge');

    if (!connected) {
      if (envBadge) envBadge.className = 'env-badge preview';
      setText(envText, '桌面预览');
      show(previewBanner, true);
      if (phaseBadge) phaseBadge.className = 'status-chip';
      setText(phaseBadge, '守护状态 --');
      if (engineBadge) engineBadge.className = 'status-chip';
      setText(engineBadge, '引擎 --');
      if (foregroundBadge) {
        foregroundBadge.className = 'status-chip pkg';
        foregroundBadge.title = '';
      }
      setText(foregroundBadge, '前台 --');
      show(cameraBadge, false);
      show(recordingBadge, false);
      return;
    }

    if (envBadge) envBadge.className = 'env-badge connected';
    setText(envText, '已连接');
    show(previewBanner, false);

    let phaseText = '守护状态 --';
    let phaseTone = '';
    const streamDown = state.streamStatus && (state.streamStatus.state === 'error' || state.streamStatus.state === 'reconnecting');
    if (err || streamDown) {
      phaseTone = 'error';
      const phase = ov && typeof ov.phase === 'string' && ov.phase ? ' · ' + ov.phase : '';
      phaseText = (streamDown ? '连接异常' : '异常') + phase;
      if (streamDown && state.streamStatus.error) phaseText += ' · ' + state.streamStatus.error;
    } else if (ov) {
      const phase = typeof ov.phase === 'string' ? ov.phase : '';
      if (phase === 'guarding') {
        phaseText = '守护中';
        phaseTone = 'ok';
      } else if (/fail|error/i.test(phase)) {
        phaseText = '异常 · ' + phase;
        phaseTone = 'error';
      } else if (phase) {
        phaseText = '阶段 · ' + phase;
        phaseTone = 'warn';
      }
    }
    if (phaseBadge) phaseBadge.className = 'status-chip' + (phaseTone ? ' ' + phaseTone : '');
    setText(phaseBadge, phaseText);

    let engineText = '引擎 --';
    let engineTone = '';
    if (ov && typeof ov.engine === 'string' && ov.engine) {
      if (ov.engine === 'scene') {
        engineText = 'Scene';
        engineTone = 'accent';
      } else if (ov.engine === 'standalone') {
        engineText = 'standalone';
      } else {
        engineText = ov.engine;
      }
    }
    if (engineBadge) engineBadge.className = 'status-chip' + (engineTone ? ' ' + engineTone : '');
    setText(engineBadge, engineText);

    if (ov && typeof ov.foregroundPackage === 'string') {
      const pkg = ov.foregroundPackage;
      foregroundBadge.className = 'status-chip pkg' + (pkg ? ' accent' : '');
      foregroundBadge.title = pkg;
      setText(foregroundBadge, pkg ? '前台 · ' + pkg : '前台 · 无');
    } else {
      if (foregroundBadge) foregroundBadge.className = 'status-chip pkg';
      if (foregroundBadge) foregroundBadge.title = '';
      setText(foregroundBadge, '前台 --');
    }

    show(cameraBadge, connected && isCameraLocked());
    if (cameraBadge) cameraBadge.className = 'status-chip accent';
    setText(cameraBadge, '相机增强中');
    show(recordingBadge, connected && isRecording());
    if (recordingBadge) recordingBadge.className = 'status-chip warn';
    setText(recordingBadge, '后台记录中');
  }

  function renderLogsState() {
    const btn = $('logsBtn');
    const status = $('logsStatus');
    const box = $('logsBox');
    if (!btn || !status || !box) return;
    btn.disabled = !state.connected || state.logs.loading;
    btn.textContent = state.logs.loading ? '读取中…' : '读取日志';
    if (!state.connected) {
      status.textContent = '桌面预览 · 不读取设备日志';
      box.textContent = '桌面预览不发起设备请求；连接设备并展开后点击「读取日志」查看末 200 行。';
    } else if (!state.logs.loading && !status.dataset.loaded) {
      status.textContent = '末 200 行，只读';
    }
  }

  function updateTempField(id, rawId, value) {
    setText($(id), fmtTemp(value));
    setText($(rawId), fmtRawMilliC(value));
  }

  function renderOverview() {
    const connected = state.connected;
    const ov = state.overview;
    const err = state.overviewError;
    const errorBox = $('ovError');
    const phaseNotice = $('ovPhaseNotice');
    const liveDot = $('ovLiveDot');
    const updated = $('ovUpdated');
    const phasePill = $('ovPhasePill');

    if (!connected) {
      show(errorBox, false);
      show(phaseNotice, false);
      if (liveDot) liveDot.className = 'live-dot';
      setText(updated, '桌面预览 · 静态结构');
      setPill(phasePill, '--', 'neutral');
      setText($('ovPower'), '--');
      setText($('ovPowerDir'), '--');
      if ($('ovPowerDir')) $('ovPowerDir').className = 'direction-badge';
      setText($('ovVoltage'), '--');
      setText($('ovCurrent'), '--');
      updateTempField('ovBatteryTemp', 'ovBatteryTempRaw', null);
      updateTempField('ovSocTemp', 'ovSocTempRaw', null);
      setText($('ovCapacity'), '--');
      setText($('ovDirection'), '--');

      setText($('ovCpuOnline'), '在线 -- / 8');
      setPill($('ovEnginePill'), '引擎 --', 'neutral');
      setText($('ovRam'), '--');
      setText($('ovRamSub'), '');
      setText($('ovSwap'), '--');
      setText($('ovSwapSub'), '');
      setText($('ovDdr'), '--');
      setText($('ovGpu'), '--');
      setText($('ovCpusetTop'), '--');
      setText($('ovCpusetFg'), '--');
      setText($('ovCpusetSystemBg'), '--');
      setText($('ovCpusetBg'), '--');
      setText($('ovRscBreak'), '--');
      setText($('ovRscLock'), '--');
      setText($('ovRscMax'), '--');
      clearChildren($('ovConstraints'));
      $('ovConstraints').append(el('span', 'muted', '--'));
      clearChildren($('ovWarnings'));
      $('ovWarnings').append(el('li', 'muted', '--'));
      return;
    }

    if (err) {
      show(errorBox, true);
      setText(errorBox, '概览读取失败：' + errorMessage(err, '未知错误'));
    } else {
      show(errorBox, false);
    }

    const phase = ov && typeof ov.phase === 'string' ? ov.phase : '';
    const abnormal = /fail|error/i.test(phase);
    if (ov && !err && phase && phase !== 'guarding') {
      show(phaseNotice, true);
      setText(phaseNotice, abnormal ? '调度阶段异常：' + phase : '当前调度阶段：' + phase);
    } else {
      show(phaseNotice, false);
    }

    if (liveDot) liveDot.className = 'live-dot' + (err ? ' error' : (ov && phase === 'guarding' ? ' active' : ''));
    if (err) {
      setText(updated, '更新失败 · ' + formatClock(state.overviewUpdatedAt));
    } else if (ov) {
      setText(updated, '更新于 ' + formatClock(state.overviewUpdatedAt));
    } else {
      setText(updated, '等待状态');
    }

    if (phasePill) {
      const tone = err ? 'err' : (phase === 'guarding' ? 'ok' : (abnormal ? 'err' : (phase ? 'warn' : 'neutral')));
      setPill(phasePill, phase ? phase : (err ? '异常' : '--'), tone);
    }

    const powerMw = ov ? ov.powerMw : null;
    setText($('ovPower'), fmtSignedPower(powerMw));
    setText($('ovPowerDir'), powerDirection(powerMw));
    if ($('ovPowerDir')) {
      const dir = powerDirection(powerMw);
      $('ovPowerDir').className = 'direction-badge' + (dir === '放电' ? ' discharge' : (dir === '充电' ? ' charge' : ''));
    }
    setText($('ovVoltage'), fmtVoltage(ov ? ov.voltageUv : null));
    setText($('ovCurrent'), fmtCurrent(ov ? ov.currentUa : null));
    updateTempField('ovBatteryTemp', 'ovBatteryTempRaw', ov ? ov.batteryMilliC : null);
    updateTempField('ovSocTemp', 'ovSocTempRaw', ov ? ov.socMilliC : null);
    setText($('ovCapacity'), fmtCapacity(ov ? ov.capacity : null));
    setText($('ovDirection'), ov ? powerDirection(powerMw) : '--');

    paintCoreCards();
    renderSystemDetails(ov);
  }

  function renderSystemDetails(ov) {
    paintPill($('ovEnginePill'), ov && typeof ov.engine === 'string' && ov.engine ? (ov.engine === 'scene' ? 'Scene' : ov.engine) : '引擎 --', 'neutral');
    const ramTotal = finiteOrNull(ov ? ov.ramTotalKb : null), ramAvail = finiteOrNull(ov ? ov.ramAvailKb : null);
    if (ramTotal !== null && ramAvail !== null) {
      setText($('ovRam'), fmtStorageKb(ramAvail) + ' 可用');
      setText($('ovRamSub'), '共 ' + fmtStorageKb(ramTotal) + ' · 已用 ' + fmtStorageKb(Math.max(0, ramTotal - ramAvail)));
    } else { setText($('ovRam'), ramAvail !== null ? fmtStorageKb(ramAvail) + ' 可用' : (ramTotal !== null ? fmtStorageKb(ramTotal) : '--'));
      setText($('ovRamSub'), ramAvail !== null ? '总量 --' : (ramTotal !== null ? '可用 --' : '')); }
    const swapTotal = finiteOrNull(ov ? ov.swapTotalKb : null), swapFree = finiteOrNull(ov ? ov.swapFreeKb : null);
    if (swapTotal !== null && swapFree !== null) {
      setText($('ovSwap'), fmtStorageKb(swapFree) + ' 空闲');
      setText($('ovSwapSub'), '共 ' + fmtStorageKb(swapTotal) + ' · 已用 ' + fmtStorageKb(Math.max(0, swapTotal - swapFree)));
    } else { setText($('ovSwap'), swapTotal !== null ? fmtStorageKb(swapTotal) : '--');
      setText($('ovSwapSub'), swapTotal !== null ? '空闲 --' : ''); }
    setText($('ovDdr'), fmtDdrHz(ov ? ov.ddrHz : null));
    const gpuParts = [];
    if (finiteOrNull(ov ? ov.gpuIndex : null) !== null) gpuParts.push('#' + ov.gpuIndex);
    if (finiteOrNull(ov ? ov.gpuFreq : null) !== null) gpuParts.push(fmtFreq(ov.gpuFreq));
    setText($('ovGpu'), gpuParts.length ? gpuParts.join(' · ') : '--');
    const cpusets = ov && ov.cpusets && typeof ov.cpusets === 'object' ? ov.cpusets : {};
    setText($('ovCpusetTop'), safeDisplayScalar(cpusets.topApp)); setText($('ovCpusetFg'), safeDisplayScalar(cpusets.foreground));
    setText($('ovCpusetSystemBg'), safeDisplayScalar(cpusets.systemBackground)); setText($('ovCpusetBg'), safeDisplayScalar(cpusets.background));
    const rsc = ov && ov.rsc && typeof ov.rsc === 'object' ? ov.rsc : {};
    setText($('ovRscBreak'), safeDisplayScalar(rsc.flaBreak)); setText($('ovRscLock'), safeDisplayScalar(rsc.flaFreqLock)); setText($('ovRscMax'), safeDisplayScalar(rsc.freqMax));
    paintTagList($('ovConstraints'), displayListValues(ov ? ov.constraints : null), '无约束', '--');
    paintTagList($('ovWarnings'), displayListValues(ov ? ov.warnings : null), '无警告', '--');
  }

  function renderSchedule() {
    renderModeCards();
    renderScheduleState();
  }

  function renderModeCards() {
    const grid = $('modeGrid');
    if (!grid) return;
    const source = state.modes && Array.isArray(state.modes.modes) ? state.modes.modes : null;
    if (!source) {
      const key = !state.connected ? 'preview-empty' : (state.modesError ? 'error-empty' : 'loading-empty');
      if (state.renderedModesKey !== key) {
        clearChildren(grid);
        state.modeCards.clear();
        state.renderedModesKey = key;
        let text = '正在读取策略上限…';
        if (!state.connected) text = '--';
        else if (state.modesError) text = '策略上限读取失败，请点击「立即刷新」重试';
        grid.append(el('div', 'empty-inline', text));
      }
      return;
    }
    if (state.renderedModesKey === state.modes && state.renderedModeError === state.modesError) return;

    const byId = new Map();
    for (let i = 0; i < source.length; i += 1) {
      const item = source[i];
      if (item && MODE_ORDER.indexOf(item.id) !== -1 && !byId.has(item.id)) byId.set(item.id, item);
    }

    clearChildren(grid);
    state.modeCards.clear();

    for (let order = 0; order < MODE_ORDER.length; order += 1) {
      const id = MODE_ORDER[order];
      const mode = byId.get(id);
      if (!mode) continue;
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'mode-card';
      button.dataset.mode = id;

      const top = el('span', 'mode-top');
      top.append(el('span', 'mode-name', typeof mode.label === 'string' && mode.label ? mode.label : modeLabel(id)), el('span', 'mode-id', id));

      const desc = el('span', 'mode-desc', typeof mode.description === 'string' ? mode.description : '');

      const caps = el('span', 'mode-caps');
      caps.append(el('span', 'mode-cpu-label', 'CPU 三簇上限 · GHz'));
      const maxValues = Array.isArray(mode.cpuMax) ? mode.cpuMax.slice(0, 3) : [];
      const maxText = maxValues.length === 3 && maxValues.every(function (v) { return finiteOrNull(v) !== null; })
        ? maxValues.map(fmtGhzValue).join(' / ')
        : '--';
      caps.append(el('span', 'mode-cpu-max', maxText));
      const rawText = maxValues.length === 3
        ? maxValues.map(function (v) { return finiteOrNull(v) === null ? '--' : String(v); }).join(' / ') + ' kHz'
        : '--';

      const tags = el('span', 'mode-tags');
      const gpuIndex = finiteOrNull(mode.gpuIndex);
      tags.append(el('span', 'cap-tag', 'GPU ' + (gpuIndex === null ? '--' : '#' + gpuIndex)));
      tags.append(el('span', 'cap-tag', 'DDR min ' + fmtDdrHz(mode.ddrMin)));

      const metaParts = [];
      if (rawText !== '--') metaParts.push('CPU max ' + rawText);
      if (gpuIndex !== null) metaParts.push('GPU #' + gpuIndex);
      metaParts.push('DDR min ' + fmtDdrHz(mode.ddrMin));
      if (Array.isArray(mode.cpuMin) && mode.cpuMin.length === 3) {
        metaParts.push('CPU min ' + mode.cpuMin.map(function (v) { return finiteOrNull(v) === null ? '--' : Math.round(v / 1000); }).join(' / ') + ' MHz');
      }
      if (Array.isArray(mode.eas) && mode.eas.length === 3) metaParts.push('EAS ' + mode.eas.join(' / '));
      if (typeof mode.topApp === 'string' && mode.topApp) metaParts.push('top-app ' + mode.topApp);
      button.title = metaParts.join(' · ');

      const stateEl = el('span', 'mode-card-state', '');
      button.append(top, desc, caps, tags, stateEl);
      grid.append(button);
      state.modeCards.set(id, { button: button, stateEl: stateEl });
    }

    if (state.modeCards.size === 0) {
      grid.append(el('div', 'empty-inline', '设备未返回四档模式策略'));
    }
    state.renderedModesKey = state.modes;
    state.renderedModeError = state.modesError;
  }

  function renderSpecial() {
    const connected = state.connected;
    const camera = state.modes && state.modes.camera && typeof state.modes.camera === 'object' ? state.modes.camera : null;

    if (!connected) {
      setText($('specialCamera'), '模块白名单策略');
      setText($('specialCameraPkgs'), 'com.android.camera · com.vivo.gallery');
      setText($('specialPower'), '--');
      setText($('specialThreads'), '22 条 · 保持原样');
      return;
    }

    if (camera) {
      const label = typeof camera.label === 'string' && camera.label ? camera.label : '相机 / 相册增强';
      const enabled = camera.enabled === false ? '已停用' : (camera.enabled === true ? '已启用' : '按模块配置');
      setText($('specialCamera'), label + ' · ' + enabled);
      const packages = Array.isArray(camera.packages)
        ? camera.packages.filter(function (p) { return typeof p === 'string' && p; })
        : [];
      setText($('specialCameraPkgs'), packages.length ? packages.join(' · ') : '--');
    } else {
      setText($('specialCamera'), '--');
      setText($('specialCameraPkgs'), '--');
    }

    const known = state.power.statusLoaded || !!state.overview;
    setText($('specialPower'), known ? (isRecording() ? '记录中 · ' + currentRecordingInterval() + ' s' : '未启用') : '--');
    setText($('specialThreads'), '22 条 · 保持原样');
  }

  function renderScheduleState() {
    const connected = state.connected;
    const ov = state.overview;
    const errorBox = $('scheduleError');
    const lockBanner = $('cameraLockBanner');
    const locked = isCameraLocked();
    const pendingMode = state.pendingMode;
    const writeBusy = isScheduleWriteBusy();
    const blockedWrites = locked || writeBusy || state.modesLoading;

    const actionError = state.scheduleActionError || '';
    show(errorBox, connected && !!actionError);
    setText(errorBox, actionError);
    show(lockBanner, connected && locked);

    const gm = ov && typeof ov.globalMode === 'string' && ov.globalMode ? ov.globalMode : null;
    if (!connected) {
      setText($('globalModeText'), '--');
      setText($('effectiveModeText'), '--');
      setText($('effectiveBaseText'), '');
    } else {
      setText($('globalModeText'), gm ? (MODE_LABELS[gm] ? MODE_LABELS[gm] + ' / ' + gm : gm) : '--');
      const em = ov && typeof ov.effectiveMode === 'string' && ov.effectiveMode ? ov.effectiveMode : null;
      setText($('effectiveModeText'), em || '--');
      let baseText = '';
      if (locked) baseText = '相机 / 相册临时作用域';
      else if (ov && typeof ov.effectiveBase === 'string' && ov.effectiveBase) {
        baseText = '基础 ' + (MODE_LABELS[ov.effectiveBase] || ov.effectiveBase) + ' / ' + ov.effectiveBase;
      }
      setText($('effectiveBaseText'), baseText);
    }

    setText($('scheduleUpdated'), !connected ? '静态策略上限' : (errSafeText(state.overviewError) || (state.overviewUpdatedAt ? '读回于 ' + formatClock(state.overviewUpdatedAt) : '设备读回为准')));

    state.modeCards.forEach(function (ref, id) {
      const selected = connected && gm === id;
      ref.button.classList.toggle('selected', selected);
      ref.button.classList.toggle('locked', locked);
      ref.button.disabled = !connected || blockedWrites;
      ref.button.setAttribute('aria-pressed', selected ? 'true' : 'false');
      let text;
      if (!connected) text = '预览 · 不可写入';
      else if (pendingMode === id) text = '写入中，等待读回…';
      else if (locked) text = '白名单接管中';
      else if (writeBusy) text = '其他写入进行中';
      else if (state.modesLoading) text = '正在读取…';
      else if (selected) text = '当前全局 · 可重写';
      else text = '点击设为全局';
      setText(ref.stateEl, text);
    });

    const pill = $('whitelistPill');
    const help = $('whitelistHelp');
    if (!connected) {
      setPill(pill, '默认启用 · 静态', 'ok');
      setText(help, '白名单由模块配置持久化，默认启用；桌面预览不提供本地假开关，实际部署状态以设备读回为准。');
    } else if (ov && typeof ov.cameraWhitelistEnabled === 'boolean') {
      if (ov.cameraWhitelistEnabled) setPill(pill, '已启用 · 配置读回', 'ok');
      else setPill(pill, '已停用 · 配置读回', 'warn');
      setText(help, '部署状态来自 overview.cameraWhitelistEnabled（模块配置真实读回）。本页不保存本地布尔值；修改模块配置后，通过「重新应用守护」部署并重新读回。');
    } else if (!ov) {
      setPill(pill, '等待设备读回', 'neutral');
      setText(help, '模块默认启用白名单，由模块配置持久化。正在等待 overview.cameraWhitelistEnabled 读回；本页不提供本地假开关。');
    } else {
      setPill(pill, '状态待后端上报', 'neutral');
      setText(help, '当前后端未上报 overview.cameraWhitelistEnabled，无法显示真实部署状态；模块默认开启。本页不提供本地假开关，部署后重新读回。');
    }

    updateCoreSwitch(6, connected, locked, blockedWrites);
    updateCoreSwitch(7, connected, locked, blockedWrites);

    const refreshBtn = $('scheduleRefreshBtn');
    if (refreshBtn) {
      refreshBtn.disabled = !connected || state.modesLoading;
      refreshBtn.textContent = state.modesLoading ? '正在刷新…' : '立即刷新';
    }
    const reapplyBtn = $('reapplyBtn');
    if (reapplyBtn) {
      reapplyBtn.disabled = !connected || blockedWrites;
      reapplyBtn.textContent = state.pendingReapply ? '正在重新应用…' : '重新应用守护';
    }

    renderSpecial();
  }

  function errSafeText(err) {
    if (!err) return '';
    return '异常 · ' + errorMessage(err, '读取失败');
  }

  function updateCoreSwitch(core, connected, locked, blockedWrites) {
    const stateNode = $(core === 6 ? 'cpu6State' : 'cpu7State');
    const btn = $(core === 6 ? 'cpu6Toggle' : 'cpu7Toggle');
    const row = $(core === 6 ? 'cpu6Row' : 'cpu7Row');
    if (!stateNode || !btn || !row) return;
    const pending = state.pendingCore.has(core);
    const online = connected ? getCoreOnline(core) : null;
    btn.disabled = !connected || blockedWrites || pending;
    btn.classList.toggle('on', online === true && !pending);
    btn.classList.toggle('pending', pending);
    btn.setAttribute('aria-checked', online === true ? 'true' : 'false');
    row.classList.toggle('disabled', !connected || locked);
    let labelText;
    if (pending) labelText = '处理中…';
    else if (!connected || online === null) labelText = '--';
    else labelText = online ? '已开启' : '已关闭';
    setText(btn, labelText);

    let statusText;
    if (pending) statusText = '处理中，等待设备读回…';
    else if (!connected) statusText = '桌面预览 · --';
    else if (online === null) statusText = '--';
    else statusText = online ? '在线 · 点击关闭' : '离线 · 点击开启';
    if (connected && locked && !pending) statusText += ' · 白名单接管中';
    setText(stateNode, statusText);
  }

  // Reads flow through a single StateClient subscription. This returns the
  // device-side readback after any write; it never retries the write itself.
  function refreshOverview() {
    if (!state.connected || isDocumentHidden() || !state.stateClient) return Promise.resolve(null);
    return state.stateClient.refreshSnapshot();
  }
  function refreshModes() { return refreshOverview(); }

  function ensureConnected() {
    if (state.connected) return true;
    showToast('桌面预览 · 未连接设备');
    return false;
  }

  async function onModeClick(mode) {
    if (!ensureConnected()) return;
    if (MODE_ORDER.indexOf(mode) === -1) return;
    if (isCameraLocked()) {
      showToast('白名单接管中，模式写入已停用');
      return;
    }
    if (state.pendingMode || state.pendingReapply || state.pendingCore.size > 0) return;
    state.pendingMode = mode;
    state.scheduleActionError = null;
    renderScheduleState();
    try {
      const data = await api.modeSet(mode);
      const message = data && typeof data.message === 'string' && data.message
        ? data.message
        : '已切换全局模式：' + modeLabel(mode);
      showToast(message);
      await refreshOverview({ force: true });
    } catch (err) {
      state.scheduleActionError = errorMessage(err, '切换全局模式失败');
      showToast(state.scheduleActionError);
      await refreshOverview({ force: true });
    } finally {
      state.pendingMode = null;
      renderScheduleState();
    }
  }

  async function onCoreToggle(core) {
    if (!ensureConnected()) return;
    if (core !== 6 && core !== 7) return;
    if (isCameraLocked()) {
      showToast('白名单接管中，切核操作已停用');
      return;
    }
    if (state.pendingMode || state.pendingReapply || state.pendingCore.size > 0) return;
    const online = getCoreOnline(core);
    if (online === null) {
      showToast('尚未读取到 CPU' + core + ' 的在线状态');
      return;
    }
    const requested = online ? 0 : 1;
    state.pendingCore.add(core);
    state.scheduleActionError = null;
    renderScheduleState();
    try {
      const data = await api.coreSet(core, requested);
      const actual = data && typeof data.online === 'boolean' ? data.online : null;
      const message = actual === null
        ? 'CPU' + core + ' 请求已提交，正在读回'
        : 'CPU' + core + ' ' + (actual ? '已开启' : '已关闭') + '（设备读回）';
      showToast(message);
      await refreshOverview({ force: true });
    } catch (err) {
      state.scheduleActionError = errorMessage(err, 'CPU' + core + ' 开关写入失败');
      showToast(state.scheduleActionError);
      await refreshOverview({ force: true });
    } finally {
      state.pendingCore.delete(core);
      renderScheduleState();
    }
  }

  async function onReapply() {
    if (!ensureConnected()) return;
    if (isCameraLocked()) {
      showToast('白名单接管中，写入操作已停用');
      return;
    }
    if (state.pendingMode || state.pendingReapply || state.pendingCore.size > 0) return;
    state.pendingReapply = true;
    state.scheduleActionError = null;
    renderScheduleState();
    try {
      const data = await api.reapply();
      showToast(data && typeof data.message === 'string' && data.message ? data.message : '已提交重新应用守护');
      await refreshOverview({ force: true });
    } catch (err) {
      state.scheduleActionError = errorMessage(err, '重新应用守护失败');
      showToast(state.scheduleActionError);
      await refreshOverview({ force: true });
    } finally {
      state.pendingReapply = false;
      renderScheduleState();
    }
  }

  async function onManualScheduleRefresh() {
    if (!ensureConnected()) return;
    state.scheduleActionError = null;
    await refreshOverview({ force: true });
    if (state.overviewError) {
      showToast(errorMessage(state.overviewError, '刷新失败'));
    } else {
      showToast('状态已刷新');
    }
  }

  function onVisibilityChange() {
    if (!state.connected) return;
    if (isDocumentHidden()) { stopScreenRequests(); return; }
    startScreenRequests();
  }

  function onStateFromDevice(patch, meta) {
    if (!state.connected || !patch || isDocumentHidden()) return;
    if (meta && meta.connected === false) return;
    const source = meta && meta.source ? meta.source : 'unknown';
    if (source === 'error') {
      const message = patch.error || '读取失败';
      state.streamStatus = { state: 'error', error: message, source: source, generatedAtMs: meta.generatedAtMs || null };
      state.overviewError = new HPApp.HpApiError(message, 'STATE_READ');
      renderHeader(); renderAppsErrorState(); updateAppControlLocks();
      if (state.activeTab === 'power') { renderPowerPage(); renderRecorder(); }
      return;
    }
    if (source === 'snapshot' && patch.snapshot) {
      const s = patch.snapshot;
      state.streamStatus = { state: 'ok', error: null, source: source, generatedAtMs: s.generatedAtMs || null };
      if (s.metrics) {
        const metricTime = s.metrics.generatedAtMs || meta.generatedAtMs || Date.now();
        state.overview = HPApp.mergeLive(state.overview || {}, s.metrics);
        state.overviewUpdatedAt = metricTime;
        if (typeof s.metrics.recording === 'boolean') state.power.recording = s.metrics.recording;
        if (s.metrics.capacity !== undefined || s.metrics.voltageUv !== undefined) {
          state.power.meta = HPApp.extractBatteryMeta(s.metrics, state.power.meta);
        }
      } else if (s.overview) {
        // Legacy snapshot shape: response body is the overview envelope.
        state.overview = HPApp.mergeLive(state.overview || {}, s.overview);
        state.overviewUpdatedAt = meta.generatedAtMs || Date.now();
        state.power.meta = HPApp.extractBatteryMeta(s.overview, state.power.meta);
      }
      if (s.recorder) applyRecordStatus(s.recorder);
      if (s.modes) {
        state.modes = HPApp.normalizeModes(s.modes) || state.modes;
        state.modesLoaded = true; state.modesError = null;
      }
      state.overviewError = null;
      state.power.liveError = null;
    }
    if (source === 'stream') {
      const frame = patch.snapshot;
      state.streamStatus = { state: 'ok', error: null, source: source, generatedAtMs: meta.generatedAtMs || null };
      if (frame && frame.metrics) {
        state.overview = HPApp.mergeLive(state.overview || {}, frame.metrics);
        state.overviewUpdatedAt = meta.generatedAtMs || Date.now();
        state.power.meta = HPApp.extractBatteryMeta(frame.metrics, state.power.meta);
        if (typeof frame.metrics.recording === 'boolean') { state.power.recording = frame.metrics.recording; state.power.statusLoaded = true; }
        if (typeof frame.metrics.recordInterval === 'number') state.power.intervalSec = normalizeInterval(frame.metrics.recordInterval) || state.power.intervalSec;
        if (Number.isFinite(frame.metrics.recordCount)) state.power.count = Math.max(0, frame.metrics.recordCount);
      }
      if (frame && frame.recorder) applyRecordStatus(frame.recorder);
      state.overviewError = null;
    }
    if (patch.modes) {
      const normalized = HPApp.normalizeModes(patch.modes);
      if (normalized) { state.modes = normalized; state.modesLoaded = true; state.modesError = null; }
    }
    if (state.activeTab === 'power' && state.connected) {
      state.power.live = Object.assign({}, state.power.live || {}, state.overview || {});
      state.power.liveUpdatedAt = state.overviewUpdatedAt;
      state.power.liveError = null;
      sampleFromOverview(state.overview);
    }
    renderHeader(); renderOverview(); renderScheduleState(); renderAppsErrorState(); updateAppControlLocks();
    if (state.activeTab === 'power') { renderPowerAnalytics(); renderRecorder(); }
  }

  function createStateClient() {
    if (typeof HPApp.StateClient !== 'function') return null;
    return new HPApp.StateClient({
      api: {
        snapshot: function () {
          return api.invokeRaw('snapshot', []).then(function (raw) {
            try {
              const parsed = typeof raw === 'string' ? JSON.parse(raw) : raw;
              return parsed && parsed.ok === false ? Promise.reject(new HPApp.HpApiError(parsed.error || '读取失败', parsed.code || 'BACKEND_ERROR')) : parsed;
            } catch (_) { return Promise.reject(new HPApp.HpApiError('响应格式错误', 'BAD_JSON')); }
          });
        },
        openStateStream: api.openStateStream
      },
      profile: state.activeTab === 'power' ? 'power' : 'screen',
      isVisible: function () { return state.connected && !isDocumentHidden(); },
      onState: onStateFromDevice
    });
  }

  // ---------------------------------------------------------------------------
  // Applications
  // ---------------------------------------------------------------------------

  function normalizeAppEntry(raw) {
    if (!raw || typeof raw !== 'object') return null;
    const pkg = typeof raw.package === 'string' ? raw.package.trim() : '';
    if (!pkg) return null;
    const names = Array.isArray(raw.names)
      ? raw.names.filter(function (n) { return typeof n === 'string' && n.trim(); }).map(function (n) { return n.trim(); })
      : [];
    const rawLabel = typeof raw.label === 'string' ? raw.label.trim() : '';
    let initial = rawLabel;
    if (!initial) {
      for (let i = 0; i < names.length; i += 1) {
        if (names[i]) { initial = names[i]; break; }
      }
    }
    if (!initial) initial = pkg;
    const recommended = typeof raw.recommendedMode === 'string' && raw.recommendedMode.trim() ? raw.recommendedMode.trim() : null;
    return {
      package: pkg,
      rawLabel: rawLabel,
      label: initial,
      names: names,
      configuredMode: normalizeMode(raw.configuredMode),
      isGame: raw.isGame === true,
      recommendedMode: recommended,
      category: typeof raw.category === 'string' ? raw.category.trim() : ''
    };
  }

  function appDisplayLabel(item) {
    if (!item) return '';
    const cached = state.apps.labels.get(item.package);
    if (typeof cached === 'string' && cached) return cached;
    return item.label || item.package;
  }

  function smallLabelText(label, pkg) {
    return label && label !== pkg ? label : '未解析名称';
  }

  function appMatches(item, query) {
    if (!query) return true;
    const haystack = [item.package, item.label, item.rawLabel, item.names.join(' ')].join(' ').toLowerCase();
    return haystack.indexOf(query) !== -1;
  }

  function filteredApps() {
    const query = state.apps.query.trim().toLowerCase();
    const filter = state.apps.filter;
    return state.apps.items.filter(function (item) {
      if (filter === 'games' && !item.isGame) return false;
      if (filter === 'configured' && !item.configuredMode) return false;
      return appMatches(item, query);
    });
  }

  function setEmptyState(title, body) {
    setText($('appsEmptyTitle'), title);
    setText($('appsEmptyBody'), body);
  }

  function renderAppsErrorState() {
    const notice = $('appsError');
    if (!notice) return;
    const message = state.apps.actionError || (state.apps.error ? errorMessage(state.apps.error, '应用列表读取失败') : '');
    show(notice, state.connected && !!message);
    setText(notice, message ? '应用操作异常：' + message : '');
  }

  function updateAppControlLocks() {
    if (!state.connected) return;
    const locked = isCameraLocked();
    const notice = $('appsNotice');
    if (notice) {
      show(notice, locked);
      setText(notice, locked ? '白名单接管中 · 分应用模式写入已暂时停用，退出相机 / 相册后恢复。' : '');
    }
    const search = $('appSearch');
    if (search) search.disabled = !state.connected || !state.apps.loaded || state.apps.loading;
    const refresh = $('appsRefreshBtn');
    if (refresh) {
      refresh.disabled = !state.connected || state.apps.loading || state.apps.pending.size > 0;
      refresh.textContent = state.apps.loading ? '扫描中…' : '刷新重扫';
    }
    const filterButtons = document.querySelectorAll('#appFilters .filter-btn');
    for (let i = 0; i < filterButtons.length; i += 1) {
      filterButtons[i].disabled = !state.connected || !state.apps.loaded;
    }
    state.apps.rowRefs.forEach(function (ref, pkg) {
      if (!ref || !ref.select) return;
      const pending = state.apps.pending.has(pkg);
      ref.select.disabled = locked || pending || !state.connected || state.apps.loading;
      if (ref.pendingEl) ref.pendingEl.hidden = !pending;
    });
  }

  function updateAppPendingVisual(pkg) {
    const ref = state.apps.rowRefs.get(pkg);
    if (!ref) return;
    const pending = state.apps.pending.has(pkg);
    if (ref.row) ref.row.classList.toggle('pending', pending);
    if (ref.pendingEl) ref.pendingEl.hidden = !pending;
    if (ref.select) ref.select.disabled = pending || isCameraLocked() || !state.connected || state.apps.loading;
  }

  function setModeSelectTone(select, mode) {
    if (!select) return;
    const normalized = normalizeMode(mode);
    select.dataset.mode = normalized || 'inherit';
  }

  function createAppRow(item) {
    const pkg = item.package;
    const row = el('article', 'app-row');
    const main = el('div', 'app-main');
    const pkgEl = el('div', 'app-pkg', pkg);
    const meta = el('div', 'app-meta');
    const labelEl = el('span', 'app-label', smallLabelText(appDisplayLabel(item), pkg));
    labelEl.title = '应用标签只用于展示与搜索，包名是第一标识';
    meta.append(labelEl);
    if (item.isGame) meta.append(el('span', 'tag game', '游戏'));
    if (item.category) meta.append(el('span', 'tag neutral', item.category));
    if (item.recommendedMode) {
      const rec = el('span', 'tag rec', '推荐 ' + modeLabel(item.recommendedMode));
      rec.title = '智能匹配仅提示，不会自动设置';
      meta.append(rec);
    }
    const pendingEl = el('span', 'tag pending', '写入中…');
    pendingEl.hidden = !state.apps.pending.has(pkg);
    meta.append(pendingEl);
    main.append(pkgEl, meta);

    const modeWrap = el('label', 'app-mode');
    const sr = el('span', 'sr-only', pkg + ' 模式');
    const select = document.createElement('select');
    select.dataset.pkg = pkg;
    select.setAttribute('aria-label', pkg + ' 模式');
    const follow = document.createElement('option');
    follow.value = '';
    follow.textContent = '跟随全局';
    select.append(follow);
    for (let i = 0; i < MODE_ORDER.length; i += 1) {
      const id = MODE_ORDER[i];
      const option = document.createElement('option');
      option.value = id;
      option.textContent = MODE_LABELS[id];
      select.append(option);
    }
    select.value = item.configuredMode || '';
    setModeSelectTone(select, item.configuredMode);
    const pending = state.apps.pending.has(pkg);
    select.disabled = pending || isCameraLocked() || !state.connected || state.apps.loading;
    modeWrap.append(sr, select);

    row.append(main, modeWrap);
    state.apps.rowRefs.set(pkg, {
      row: row,
      labelEl: labelEl,
      pendingEl: pendingEl,
      select: select
    });
    return row;
  }

  function renderApps(force) {
    const connected = state.connected;
    const appsKey = connected ? JSON.stringify([state.apps.seq, state.apps.labels.size, state.apps.query, state.apps.filter, state.apps.visibleLimit,
      state.apps.loaded, state.apps.loading, state.apps.items.map(function (i) { return i.label; }),
      state.apps.actionError, state.apps.error ? errorMessage(state.apps.error, '应用列表读取失败') : '']) : '';
    if (force !== true && state.apps.renderedKey === appsKey) { updateAppControlLocks(); return; }
    state.apps.renderedKey = appsKey;
    const apps = state.apps;
    const list = $('appList');
    const empty = $('appsEmpty');
    const more = $('appsMoreBtn');
    const search = $('appSearch');
    const refresh = $('appsRefreshBtn');
    const summary = $('appsCount');
    const notice = $('appsNotice');

    if (search && search.value !== apps.query) search.value = apps.query;
    if (!connected) {
      clearChildren(list);
      apps.rowRefs.clear();
      show(empty, true);
      show(more, false);
      setEmptyState('桌面预览 · 未连接', '连接设备后可读取应用列表；桌面预览不伪造数据，也不发起请求。');
      setText(summary, '桌面预览 · 未连接');
      setText($('countAll'), '--');
      setText($('countGames'), '--');
      setText($('countConfigured'), '--');
      setText($('appsModeHint'), '不发起设备请求');
      if (search) search.disabled = true;
      if (refresh) { refresh.disabled = true; refresh.textContent = '刷新重扫'; }
      const filterButtons = document.querySelectorAll('#appFilters .filter-btn');
      for (let i = 0; i < filterButtons.length; i += 1) {
        filterButtons[i].disabled = true;
        filterButtons[i].setAttribute('aria-pressed', filterButtons[i].dataset.filter === apps.filter ? 'true' : 'false');
      }
      const err = $('appsError');
      show(err, false);
      if (notice) { notice.hidden = true; notice.textContent = ''; }
      if (apps.renderRaf) {
        cancelAnimationFrame(apps.renderRaf);
        apps.renderRaf = 0;
      }
      return;
    }

    const allCount = apps.items.length;
    const gameCount = apps.items.filter(function (item) { return item.isGame; }).length;
    const configuredCount = apps.items.filter(function (item) { return !!item.configuredMode; }).length;
    setText($('countAll'), apps.loaded ? String(allCount) : '--');
    setText($('countGames'), apps.loaded ? String(gameCount) : '--');
    setText($('countConfigured'), apps.loaded ? String(configuredCount) : '--');

    const filterButtons = document.querySelectorAll('#appFilters .filter-btn');
    for (let i = 0; i < filterButtons.length; i += 1) {
      filterButtons[i].disabled = !apps.loaded;
      filterButtons[i].setAttribute('aria-pressed', filterButtons[i].dataset.filter === apps.filter ? 'true' : 'false');
    }

    if (search) search.disabled = !apps.loaded || apps.loading;
    if (refresh) {
      refresh.disabled = apps.loading || apps.pending.size > 0;
      refresh.textContent = apps.loading ? '扫描中…' : '刷新重扫';
    }

    renderAppsErrorState();
    updateAppNoticeOnly();
    clearChildren(list);
    apps.rowRefs.clear();

    if (!apps.loaded) {
      show(empty, true);
      show(more, false);
      if (apps.loading) {
        setEmptyState('正在加载应用列表…', '正在枚举设备应用；完成后标签会独立补齐，不阻塞模式配置。');
        setText(summary, '加载中…');
      } else if (apps.error) {
        setEmptyState('应用列表读取失败', '点击「刷新重扫」重试；不会显示伪造应用。');
        setText(summary, '读取失败');
      } else {
        setEmptyState('应用列表尚未加载', '进入本页后自动加载一次；之后仅在点击「刷新重扫」时重新枚举。');
        setText(summary, '进入本页后加载');
      }
      return;
    }

    const filtered = filteredApps();
    const total = apps.total === null ? apps.items.length : apps.total;
    const shown = Math.min(apps.visibleLimit, filtered.length);
    setText(summary, '共 ' + total + ' · 筛选 ' + filtered.length + ' · 显示 ' + shown);
    setText($('appsModeHint'), apps.loading ? '正在重新扫描…' : '写入设备并读回');

    if (shown === 0) {
      show(empty, true);
      show(more, false);
      if (apps.items.length === 0) {
        setEmptyState('未发现可配置应用', '设备返回的应用列表为空；可点击「刷新重扫」重新枚举。');
      } else {
        setEmptyState('没有匹配的应用', '尝试更换搜索关键词或切换过滤器；标签解析只用于展示与搜索。');
      }
      return;
    }

    show(empty, false);
    const fragment = document.createDocumentFragment();
    for (let i = 0; i < shown; i += 1) fragment.append(createAppRow(filtered[i]));
    list.append(fragment);

    if (filtered.length > apps.visibleLimit) {
      show(more, true);
      more.disabled = apps.loading;
      more.textContent = '加载更多（余 ' + (filtered.length - apps.visibleLimit) + '）';
    } else {
      show(more, false);
    }
  }

  function updateAppNoticeOnly() {
    if (!state.connected) return;
    const notice = $('appsNotice');
    if (!notice) return;
    const locked = isCameraLocked();
    show(notice, locked);
    setText(notice, locked ? '白名单接管中 · 分应用模式写入已暂时停用，退出相机 / 相册后恢复。' : '');
  }

  function scheduleAppsReRender() {
    const apps = state.apps;
    if (!state.connected || !apps.query.trim()) return;
    if (apps.renderRaf) return;
    apps.renderRaf = requestAnimationFrame(function () {
      apps.renderRaf = 0;
      if (!state.connected || !state.apps.query.trim()) return;
      if (state.activeTab === 'apps') renderApps();
    });
  }

  async function startAppLabelQueue(items, scanSeq) {
    state.labelQueue.clearCache();
    try {
      await state.labelQueue.resolve(items, function (pkg, label) {
        if (scanSeq !== state.apps.seq) return;
        state.apps.labels.set(pkg, label);
        const item = state.apps.byPkg.get(pkg);
        if (item) item.label = label;
        const ref = state.apps.rowRefs.get(pkg);
        if (ref && ref.labelEl) setText(ref.labelEl, smallLabelText(label, pkg));
        scheduleAppsReRender();
      });
    } catch (_) {
      // LabelQueue never rejects for individual resolver failures; this is defensive only.
    }
  }

  async function loadApps(options) {
    if (!state.connected) {
      renderApps();
      return;
    }
    if (state.apps.loading) return;
    const opts = options && typeof options === 'object' ? options : {};
    state.labelQueue.cancel();
    const seq = ++state.apps.seq;
    state.apps.loading = true;
    state.apps.error = null;
    if (opts.refresh) state.apps.actionError = null;
    renderApps();
    try {
      const data = await api.appsList();
      if (seq !== state.apps.seq) return;
      if (!data || !Array.isArray(data.packages)) throw new HPApp.HpApiError('响应格式错误', 'BAD_JSON');
      const byPkg = new Map();
      for (let i = 0; i < data.packages.length; i += 1) {
        const item = normalizeAppEntry(data.packages[i]);
        if (!item) continue;
        if (!byPkg.has(item.package)) byPkg.set(item.package, item);
      }
      const items = Array.from(byPkg.values());
      const reportedTotal = finiteOrNull(data.total);
      state.apps.items = items;
      state.apps.byPkg = byPkg;
      state.apps.total = reportedTotal !== null && reportedTotal >= 0 ? reportedTotal : items.length;
      state.apps.loaded = true;
      state.apps.loading = false;
      state.apps.error = null;
      state.apps.actionError = null;
      state.apps.visibleLimit = 60;
      state.apps.labels.clear();
      renderApps();
      updateAppControlLocks();
      startAppLabelQueue(items, seq);
      if (opts.refresh) showToast('已重扫 ' + items.length + ' 个应用');
    } catch (err) {
      if (seq !== state.apps.seq) return;
      state.apps.loading = false;
      state.apps.error = err;
      renderApps();
      updateAppControlLocks();
      showToast(errorMessage(err, '读取应用列表失败'));
    }
  }

  async function onAppModeChange(pkg, value, select) {
    if (!ensureConnected()) return;
    if (isCameraLocked()) {
      showToast('白名单接管中，分应用写入已停用');
      const lockedItem = state.apps.byPkg.get(pkg) || {};
      if (select) {
        select.value = lockedItem.configuredMode || '';
        setModeSelectTone(select, lockedItem.configuredMode);
      }
      return;
    }
    if (state.apps.pending.has(pkg) || state.apps.loading) {
      const busyItem = state.apps.byPkg.get(pkg) || {};
      if (select) {
        select.value = busyItem.configuredMode || '';
        setModeSelectTone(select, busyItem.configuredMode);
      }
      return;
    }
    const item = state.apps.byPkg.get(pkg);
    if (!item) return;
    const requested = value === '' ? null : normalizeMode(value);
    if (value !== '' && requested === null) {
      if (select) {
        select.value = item.configuredMode || '';
        setModeSelectTone(select, item.configuredMode);
      }
      return;
    }
    if ((item.configuredMode || null) === requested) return;

    state.apps.pending.add(pkg);
    state.apps.actionError = null;
    setModeSelectTone(select, requested);
    updateAppPendingVisual(pkg);
    renderAppsErrorState();
    try {
      const data = requested === null
        ? await api.appModeClear(pkg)
        : await api.appModeSet(pkg, requested);
      let actual;
      if (data && Object.prototype.hasOwnProperty.call(data, 'configuredMode')) {
        actual = normalizeMode(data.configuredMode);
      } else {
        actual = requested;
      }
      item.configuredMode = actual;
      const message = data && typeof data.message === 'string' && data.message
        ? data.message
        : (actual ? '已配置 ' + pkg + '：' + modeLabel(actual) : '已恢复跟随全局：' + pkg);
      showToast(message);
    } catch (err) {
      state.apps.actionError = errorMessage(err, '应用模式写入失败');
      showToast(state.apps.actionError);
      await refreshOverview({ force: true });
    } finally {
      state.apps.pending.delete(pkg);
      renderApps();
      updateAppControlLocks();
    }
  }

  // ---------------------------------------------------------------------------
  // Power & recorder
  // ---------------------------------------------------------------------------

  function renderPowerLive() {
    const connected = state.connected;
    const live = state.power.live;
    const errorBox = $('powerError');
    const livePill = $('pwLivePill');
    if (!connected) {
      show(errorBox, false);
      setText($('powerUpdated'), '桌面预览 · 静态结构');
      setText($('pwPower'), '--');
      setText($('pwPowerDir'), '--');
      if ($('pwPowerDir')) $('pwPowerDir').className = 'direction-badge';
      setText($('pwVoltage'), '--');
      setText($('pwCurrent'), '--');
      updateTempField('pwBatteryTemp', 'pwBatteryTempRaw', null);
      updateTempField('pwSocTemp', 'pwSocTempRaw', null);
      setText($('pwCapacity'), '--');
      setText($('pwSampling'), '--');
      setPill(livePill, '--', 'neutral');
      return;
    }
    if (state.power.liveError) {
      show(errorBox, true);
      setText(errorBox, '功耗读数失败：' + errorMessage(state.power.liveError, '未知错误'));
    } else {
      show(errorBox, false);
    }
    setText($('powerUpdated'), state.power.liveError
      ? '更新失败 · ' + formatClock(state.power.liveUpdatedAt)
      : (state.power.liveUpdatedAt ? '更新于 ' + formatClock(state.power.liveUpdatedAt) : '等待状态'));
    setPill(livePill, live ? '实时读数' : (state.power.liveError ? '读取异常' : '--'), live ? 'ok' : (state.power.liveError ? 'err' : 'neutral'));

    const powerMw = live ? live.powerMw : null;
    setText($('pwPower'), fmtSignedPower(powerMw));
    setText($('pwPowerDir'), powerDirection(powerMw));
    if ($('pwPowerDir')) {
      const dir = powerDirection(powerMw);
      $('pwPowerDir').className = 'direction-badge' + (dir === '放电' ? ' discharge' : (dir === '充电' ? ' charge' : ''));
    }
    setText($('pwVoltage'), fmtVoltage(live ? live.voltageUv : null));
    setText($('pwCurrent'), fmtCurrent(live ? live.currentUa : null));
    updateTempField('pwBatteryTemp', 'pwBatteryTempRaw', live ? live.batteryMilliC : null);
    updateTempField('pwSocTemp', 'pwSocTempRaw', live ? live.socMilliC : null);
    setText($('pwCapacity'), fmtCapacity(live ? live.capacity : null));
    setText($('pwSampling'), state.activeTab === 'power' && !isDocumentHidden() ? '采样中 · 2 s' : '已停止');
  }

  function getChartPalette() {
    const styles = getComputedStyle(document.documentElement);
    return {
      line: styles.getPropertyValue('--chart-line').trim() || '#1d5fd1',
      mean: styles.getPropertyValue('--chart-mean').trim() || '#0b7f99',
      grid: styles.getPropertyValue('--chart-grid').trim() || 'rgba(15,23,42,0.10)',
      text: styles.getPropertyValue('--chart-text').trim() || '#5c6e87'
    };
  }

  function scheduleChartDraw() {
    if (state.activeTab !== 'power') return;
    if (state.chartRaf) return;
    state.chartRaf = requestAnimationFrame(function () {
      state.chartRaf = null;
      if (state.activeTab !== 'power') return;
      const canvas = $('powerChart');
      if (!canvas) return;
      const model = HPApp.computeChartModel(state.power.samples.toArray());
      HPApp.drawPowerChart(canvas, model, getChartPalette());
    });
  }

  function runtimeHelpText(stats, capacity, connected) {
    if (!connected) return '桌面预览不估算续航；实时指标均为 --，不会伪造剩余时间。';
    if (stats.runtime) {
      let basisText;
      if (stats.runtime.basis === 'full') basisText = '优先使用有效 charge_full 满充容量';
      else if (stats.runtime.basis === 'design') basisText = '未取得有效 charge_full，按 design 容量粗略估计';
      else if (stats.runtime.basis === 'healthPercent') basisText = '按健康度比例修正后估算';
      else basisText = '粗略估算';
      return '粗估 ' + stats.runtime.hours.toFixed(1) + ' h · 当前 ' + fmtCapacity(stats.runtime.capacity) +
        '，平均放电 ' + stats.runtime.averageDischargeW.toFixed(2) + ' W，' + basisText + '。数据是电池端估算。';
    }
    let reason;
    if (stats.sampleCount === 0) reason = '暂无有效放电样本';
    else if (!stats.discharging) reason = '当前为非放电段（充电 / 已满 / 未充电）';
    else if (stats.averageDischargeW === null || stats.averageDischargeW < 0.05) reason = '平均放电功率低于 0.05 W';
    else if (capacity === null) reason = '缺少当前电量 capacity';
    else reason = '缺少额定电压或有效容量（有效 charge_full 与 design 均不可用）';
    return '续航显示 --：' + reason + '。不会猜测或伪造剩余时间。';
  }

  function renderPowerAnalytics() {
    const connected = state.connected;
    const analyticsKey = connected ? JSON.stringify([state.power.samples.toArray(), state.power.live, state.power.meta, state.overview]) : '';
    if (state.power.analyticsKey === analyticsKey) return;
    state.power.analyticsKey = analyticsKey;
    const samples = state.power.samples.toArray();
    const live = state.power.live;
    const ov = state.overview;
    let capacity = finiteOrNull(live ? live.capacity : null);
    if (capacity === null) capacity = finiteOrNull(ov ? ov.capacity : null);
    if (capacity === null && samples.length) capacity = finiteOrNull(samples[samples.length - 1].capacity);
    const stats = HPApp.computePowerStats(samples, {
      intervalSec: 2,
      capacity: capacity,
      batteryMeta: state.power.meta
    });
    const chart = HPApp.computeChartModel(samples);
    state.power.chartRenderKey = analyticsKey;

    if (!connected) {
      setText($('statDuration'), '--');
      setText($('statInterval'), '--');
      setText($('statSamples'), '--');
      setText($('statAvg'), '--');
      setText($('statPeak'), '--');
      setText($('statValley'), '--');
      setText($('statMaxTemp'), '--');
      setText($('statRuntime'), '--');
      setText($('runtimeHelp'), runtimeHelpText(stats, capacity, false));
      setText($('chartCount'), '--');
      setText($('chartMeanNote'), '均值 --');
      const empty = $('chartEmpty');
      show(empty, true);
      setText(empty, '桌面预览 · 暂无实时采样');
      const canvas = $('powerChart');
      if (canvas) {
        if (canvas.getContext) {
          const ctx = canvas.getContext('2d');
          if (ctx) {
            ctx.setTransform(1, 0, 0, 1, 0, 0);
            ctx.clearRect(0, 0, canvas.width, canvas.height);
          }
        }
        canvas.style.visibility = 'hidden';
        canvas.setAttribute('aria-label', '桌面预览：暂无实时功率采样');
      }
      return;
    }

    setText($('statDuration'), stats.durationSec === null ? '--' : fmtDuration(stats.durationSec));
    setText($('statInterval'), '2 s');
    setText($('statSamples'), stats.sampleCount > 0 ? String(stats.sampleCount) : '--');
    setText($('statAvg'), stats.averageDischargeW === null ? '--' : stats.averageDischargeW.toFixed(2) + ' W');
    setText($('statPeak'), stats.peakDischargeW === null ? '--' : stats.peakDischargeW.toFixed(2) + ' W');
    setText($('statValley'), stats.valleyDischargeW === null ? '--' : stats.valleyDischargeW.toFixed(2) + ' W');
    setText($('statMaxTemp'), stats.maxTempC === null ? '--' : stats.maxTempC.toFixed(1) + ' °C');
    const maxTempNode = $('statMaxTemp');
    if (maxTempNode) {
      const tempParts = [];
      if (stats.maxBatteryTempC !== null) tempParts.push('电池 ' + stats.maxBatteryTempC.toFixed(1) + ' °C');
      if (stats.maxSocTempC !== null) tempParts.push('SoC ' + stats.maxSocTempC.toFixed(1) + ' °C');
      maxTempNode.title = tempParts.join(' · ');
    }
    setText($('statRuntime'), stats.runtime ? stats.runtime.hours.toFixed(1) + ' h' : '--');
    setText($('runtimeHelp'), runtimeHelpText(stats, capacity, true));

    setText($('chartCount'), samples.length ? samples.length + ' / 60 点' : '--');
    setText($('chartMeanNote'), chart.meanW === null ? '均值 --' : '均值 ' + chart.meanW.toFixed(2) + ' W（幅值）');
    const empty = $('chartEmpty');
    show(empty, chart.insufficient);
    if (chart.insufficient) {
      if (samples.length === 0) setText(empty, '等待实时样本 · 数据不足，至少需要 2 个采样点');
      else if (samples.length === 1) setText(empty, '已采样 1 点 · 数据不足，至少需要 2 个采样点');
      else setText(empty, '数据不足 · 至少需要 2 个有效采样点');
    }
    const canvas = $('powerChart');
    if (canvas) {
      if (chart.insufficient) {
        canvas.style.visibility = 'hidden';
        canvas.setAttribute('aria-label', '数据不足：最近 ' + chart.count + ' 个有效采样点');
      } else {
        canvas.setAttribute('aria-label', '最近 ' + chart.count + ' 点电池功率幅值曲线，均值 ' + chart.meanW.toFixed(2) + ' W，纵轴 0 到 ' + chart.axisMax + ' W');
      }
    }
    if (state.power.drawnChartKey !== state.power.chartRenderKey) scheduleChartDraw();
  }

  function renderRecordRead() {
    const wrap = $('recordReadWrap');
    const summary = $('recordReadSummary');
    const box = $('recordReadBox');
    const result = state.power.readResult;
    if (!wrap || !summary || !box) return;
    if (!result) {
      show(wrap, false);
      return;
    }
    show(wrap, true);
    if (result.error) {
      setText(summary, '读取失败');
      setText(box, '读取失败：' + result.error);
      return;
    }
    const parsed = result.parsed;
    if (!parsed || !parsed.ok) {
      setText(summary, '解析失败');
      setText(box, parsed && parsed.error ? parsed.error : '记录格式无法识别');
      return;
    }
    let summaryText = parsed.rows.length + ' 条有效记录';
    if (parsed.skipped > 0) summaryText += ' · 跳过 ' + parsed.skipped + ' 行不完整/损坏数据';
    setText(summary, summaryText);
    const lines = [parsed.header.join(',')];
    for (let i = 0; i < parsed.rows.length; i += 1) {
      const row = parsed.rows[i];
      lines.push([
        row.epochMs, csvText(row.status), row.capacity, row.voltageUv, row.currentUa, row.powerMw,
        row.batteryMilliC, row.socMilliC, row.ddrHz, row.gpuIndex, csvText(row.mode), csvText(row.foreground)
      ].join(','));
    }
    if (parsed.rows.length === 0) lines.push('（无完整数据行）');
    setText(box, lines.join('\n'));
  }

  function csvText(value) {
    const text = String(value === undefined || value === null ? '' : value);
    return /[",\r\n]/.test(text) ? '"' + text.replace(/"/g, '""') + '"' : text;
  }

  function renderRecorder() {
    const connected = state.connected;
    const rec = isRecording();
    const pending = state.power.pendingAction;
    const pill = $('recordStatePill');
    const known = state.power.statusLoaded || !!state.overview;
    const select = $('recordInterval');
    const startBtn = $('recordStartBtn');
    const stopBtn = $('recordStopBtn');
    const readBtn = $('recordReadBtn');
    const clearBtn = $('recordClearBtn');
    const errorBox = $('recordError');
    const stateText = $('recordStateText');
    const countText = $('recordCount');

    if (select) select.value = String(currentRecordingInterval());

    if (!connected) {
      setPill(pill, '桌面预览', 'neutral');
      setText(stateText, '--');
      setText(countText, '--');
      show(errorBox, false);
      if (select) select.disabled = true;
      [startBtn, stopBtn, readBtn, clearBtn].forEach(function (button) {
        if (button) button.disabled = true;
      });
      setText(startBtn, '开始记录');
      setText(stopBtn, '停止记录');
      setText(readBtn, '读取 CSV');
      setText(clearBtn, '清空记录');
      renderRecordRead();
      renderSpecial();
      return;
    }

    let pillText = known ? (rec ? '记录中' : '未启用') : '--';
    let pillTone = rec ? 'ok' : 'neutral';
    if (pending) {
      pillText = '处理中…';
      pillTone = 'warn';
    }
    setPill(pill, pillText, pillTone);

    const actionLabels = { start: '开始记录', stop: '停止记录', read: '读取记录', clear: '清空记录' };
    setText(stateText, pending ? actionLabels[pending] + '中…' : (known ? (rec ? '后台记录中' : '未启用') : '--'));
    setText(countText, state.power.count === null ? '--' : state.power.count + ' 条');

    if (select) select.disabled = !!pending || rec;
    if (startBtn) {
      startBtn.disabled = !!pending || rec || !known;
      startBtn.textContent = pending === 'start' ? '正在开始…' : '开始记录';
    }
    if (stopBtn) {
      stopBtn.disabled = !!pending || !rec;
      stopBtn.textContent = pending === 'stop' ? '正在停止…' : '停止记录';
    }
    if (readBtn) {
      readBtn.disabled = !!pending;
      readBtn.textContent = pending === 'read' ? '读取中…' : '读取 CSV';
    }
    if (clearBtn) {
      clearBtn.disabled = !!pending || rec || !known;
      clearBtn.textContent = pending === 'clear' ? '正在清空…' : '清空记录';
    }

    let recordMessage = '';
    if (state.power.statusError) recordMessage = '记录状态读取失败：' + errorMessage(state.power.statusError, '未知错误');
    else if (state.power.recordError) recordMessage = '记录器异常：' + state.power.recordError;
    show(errorBox, !!recordMessage);
    setText(errorBox, recordMessage);

    renderRecordRead();
    renderSpecial();
  }

  function renderPowerPage() {
    renderPowerLive();
    renderPowerAnalytics();
    renderRecorder();
  }

  function sampleFromOverview(ov) {
    if (!ov || state.activeTab !== 'power' || !state.connected || isDocumentHidden()) return;
    const watts = HPApp.signedPowerW(ov.powerMw);
    const stamp = state.overviewUpdatedAt || 0;
    if (watts === null || !Number.isFinite(stamp) || stamp <= (state.power.lastSampleTs || 0)) return;
    state.power.lastSampleTs = stamp;
    state.power.samples.push({
      ts: stamp,
      elapsedSec: state.power.elapsedSec = (state.power.elapsedSec || 0) + 2,
      powerMw: ov.powerMw,
      capacity: finiteOrNull(ov.capacity),
      batteryMilliC: finiteOrNull(ov.batteryMilliC),
      socMilliC: finiteOrNull(ov.socMilliC),
      batteryStatus: typeof ov.batteryStatus === 'string' ? ov.batteryStatus : (typeof ov.status === 'string' ? ov.status : '')
    });
  }

  async function refreshPowerLive(options) {
    // Alias for manual readback only; live values arrive through the one stream.
    return refreshOverview();
  }

  function applyRecordStatus(data) {
    const rec = data && data.recording === true;
    state.power.recording = rec;
    state.power.statusLoaded = true;
    state.power.statusError = null;
    state.power.recordError = data && typeof data.error === 'string' && data.error ? data.error : null;
    const interval = normalizeInterval(data ? data.interval : null);
    if (interval !== null) {
      if (rec || !state.power.intervalTouched) state.power.intervalSec = interval;
    }
    if (data && finiteOrNull(data.count) !== null) state.power.count = Math.max(0, Math.round(data.count));
    else if (!rec) state.power.count = null;
    if (state.overview) state.overview.recording = rec;
    renderHeader();
    renderRecorder();
  }

  function markPowerWritePending(action) {
    state.power.pendingAction = action;
    state.power.statusError = null;
    state.power.recordError = null;
    renderRecorder();
  }

  function applyRecordWrite(data, fallbackRecording) {
    const rec = data && typeof data.recording === 'boolean' ? data.recording : fallbackRecording === true;
    state.power.recording = rec;
    state.power.statusLoaded = true;
    if (state.overview) state.overview.recording = rec;
    const interval = normalizeInterval(data ? data.interval : null);
    if (interval !== null) {
      state.power.intervalSec = interval;
      state.power.intervalTouched = true;
    }
    if (data && finiteOrNull(data.count) !== null) state.power.count = Math.max(0, Math.round(data.count));
    renderHeader();
    renderRecorder();
  }

  async function onRecordStart() {
    if (!ensureConnected()) return;
    if (state.power.pendingAction || isRecording()) return;
    const interval = currentRecordingInterval();
    markPowerWritePending('start');
    try {
      const data = await api.recordStart(interval);
      applyRecordWrite(data, true);
      showToast(data && typeof data.message === 'string' && data.message
        ? data.message
        : '后台记录已开始 · ' + currentRecordingInterval() + ' s');
      await refreshOverview({ force: true });
    } catch (err) {
      const message = errorMessage(err, '开始后台记录失败');
      state.power.statusError = err;
      showToast(message);
      await refreshOverview({ force: true });
    } finally {
      state.power.pendingAction = null;
      renderRecorder();
    }
  }

  async function onRecordStop() {
    if (!ensureConnected()) return;
    if (state.power.pendingAction || !isRecording()) return;
    markPowerWritePending('stop');
    try {
      const data = await api.recordStop();
      applyRecordWrite(data, false);
      showToast(data && typeof data.message === 'string' && data.message ? data.message : '后台记录已停止');
      await refreshOverview({ force: true });
    } catch (err) {
      const message = errorMessage(err, '停止后台记录失败');
      state.power.statusError = err;
      showToast(message);
      await refreshOverview({ force: true });
    } finally {
      state.power.pendingAction = null;
      renderRecorder();
    }
  }

  async function onRecordClear() {
    if (!ensureConnected()) return;
    if (state.power.pendingAction || isRecording()) return;
    markPowerWritePending('clear');
    try {
      const data = await api.recordClear();
      state.power.readResult = null;
      state.power.recordError = null;
      applyRecordWrite(data, false);
      showToast(data && typeof data.message === 'string' && data.message ? data.message : '记录已清空');
      await refreshOverview({ force: true });
    } catch (err) {
      const message = errorMessage(err, '清空后台记录失败');
      state.power.statusError = err;
      showToast(message);
      await refreshOverview({ force: true });
    } finally {
      state.power.pendingAction = null;
      renderRecorder();
    }
  }

  async function onRecordRead() {
    if (!ensureConnected()) return;
    if (state.power.pendingAction) return;
    markPowerWritePending('read');
    try {
      const data = await api.recordRead(60);
      if (!data || !Array.isArray(data.lines)) throw new HPApp.HpApiError('响应格式错误', 'BAD_JSON');
      const parsed = HPApp.parseRecordCsv(data.lines);
      state.power.readResult = { parsed: parsed, error: null };
      if (parsed.ok) {
        let message = '已读取 ' + parsed.rows.length + ' 条有效记录';
        if (parsed.skipped > 0) message += '，跳过 ' + parsed.skipped + ' 行';
        showToast(message);
      } else {
        showToast(parsed.error || '记录解析失败');
      }
    } catch (err) {
      const message = errorMessage(err, '读取后台记录失败');
      state.power.readResult = { parsed: null, error: message };
      showToast(message);
      if (err && err.code === 'TIMEOUT') await refreshOverview({ force: true });
    } finally {
      state.power.pendingAction = null;
      renderRecorder();
    }
  }

  // ---------------------------------------------------------------------------
  // Logs
  // ---------------------------------------------------------------------------

  async function loadLogs() {
    if (!ensureConnected()) return;
    if (state.logs.loading) return;
    const seq = ++state.logs.seq;
    state.logs.loading = true;
    renderLogsState();
    try {
      const data = await api.logsRead();
      if (seq !== state.logs.seq) return;
      if (!data || !Array.isArray(data.lines)) throw new HPApp.HpApiError('响应格式错误', 'BAD_JSON');
      const lines = data.lines.map(function (line) { return String(line); }).slice(-200);
      setText($('logsBox'), lines.length ? lines.join('\n') : '暂无日志输出');
    state.logs.loaded = true;
      if ($('logsBox')) { $('logsBox').scrollTop = 0; $('logsBox').scrollLeft = 0; }
      setText($('logsStatus'), '已读取 ' + lines.length + ' 行 · 只读 · 末 200 行');
    } catch (err) {
      if (seq !== state.logs.seq) return;
      const message = errorMessage(err, '读取日志失败');
      setText($('logsBox'), '读取失败：' + message);
      setText($('logsStatus'), '日志读取失败');
      showToast(message);
    } finally {
      if (seq === state.logs.seq) {
        state.logs.loading = false;
        renderLogsState();
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Tabs, visibility and the single scheduling loop
  // ---------------------------------------------------------------------------

  function activateTabUI(tab) {
    const buttons = document.querySelectorAll('.tab-btn');
    for (let i = 0; i < buttons.length; i += 1) {
      const active = buttons[i].dataset.tab === tab;
      buttons[i].classList.toggle('active', active);
      buttons[i].setAttribute('aria-selected', active ? 'true' : 'false');
      buttons[i].tabIndex = active ? 0 : -1;
    }
    const pages = document.querySelectorAll('.page');
    for (let i = 0; i < pages.length; i += 1) {
      pages[i].hidden = pages[i].id !== 'page-' + tab;
    }
  }

  function switchTab(tab) {
    if (tab !== 'overview' && tab !== 'schedule' && tab !== 'apps' && tab !== 'power') return;
    if (tab === state.activeTab) return;
    const previous = state.activeTab;
    if (previous === 'power') {
      // Invalidate any in-flight foreground sample when leaving the power page.
    state.power.liveSeq += 1;
    state.power.livePending = null;
    }
    state.activeTab = tab;
    activateTabUI(tab);
    if (typeof window.scrollTo === 'function') window.scrollTo(state.scroll.get(tab) || 0, 0);
    if (!state.connected) return;
    if (tab === 'apps' && !state.apps.loaded && !state.apps.loading) loadApps({ refresh: false });
    if (tab === 'apps') { renderApps(); updateAppControlLocks(); }
    else if (tab === 'power') { renderPowerPage(); scheduleChartDraw(); }
    startScreenRequests();
  }

  function stopScreenRequests() {
    if (state.stateClient) state.stateClient.stop();
    state.power.livePending = null;
    state.power.liveSeq += 1;
  }
  function startScreenRequests() {
    if (!state.connected || !state.stateClient || isDocumentHidden()) return;
    const profile = state.activeTab === 'power' ? 'power' : 'screen';
    if (!state.stateClient.running) {
      state.stateClient.profile = profile;
      state.stateClient.start();
    } else if (state.stateClient.profile !== profile) {
      state.stateClient.setProfile(profile);
    }
    state.power.livePending = null;
  }

  function bindEvents() {
    const tabButtons = document.querySelectorAll('.tab-btn');
    for (let i = 0; i < tabButtons.length; i += 1) {
      tabButtons[i].addEventListener('click', function (event) {
        switchTab(event.currentTarget.dataset.tab);
      });
    }

    const modeGrid = $('modeGrid');
    if (modeGrid) {
      modeGrid.addEventListener('click', function (event) {
        const button = event.target && event.target.closest ? event.target.closest('.mode-card') : null;
        if (!button || button.disabled) return;
        onModeClick(button.dataset.mode);
      });
    }

    const cpu6Btn = $('cpu6Toggle');
    const cpu7Btn = $('cpu7Toggle');
    if (cpu6Btn) cpu6Btn.addEventListener('click', function () { onCoreToggle(6); });
    if (cpu7Btn) cpu7Btn.addEventListener('click', function () { onCoreToggle(7); });

    const refreshBtn = $('scheduleRefreshBtn');
    if (refreshBtn) refreshBtn.addEventListener('click', onManualScheduleRefresh);
    const reapplyBtn = $('reapplyBtn');
    if (reapplyBtn) reapplyBtn.addEventListener('click', onReapply);

    const logsBtn = $('logsBtn');
    if (logsBtn) logsBtn.addEventListener('click', loadLogs);

    const appSearch = $('appSearch');
    if (appSearch) {
      appSearch.addEventListener('input', function () {
        state.apps.query = appSearch.value || '';
        state.apps.visibleLimit = 60;
        renderApps();
      });
    }
    const appFilters = $('appFilters');
    if (appFilters) {
      appFilters.addEventListener('click', function (event) {
        const button = event.target && event.target.closest ? event.target.closest('.filter-btn') : null;
        if (!button || button.disabled) return;
        const filter = button.dataset.filter;
        if (filter !== 'all' && filter !== 'games' && filter !== 'configured') return;
        state.apps.filter = filter;
        state.apps.visibleLimit = 60;
        renderApps();
      });
    }
    const appsRefresh = $('appsRefreshBtn');
    if (appsRefresh) appsRefresh.addEventListener('click', function () { loadApps({ refresh: true }); });
    const appsMore = $('appsMoreBtn');
    if (appsMore) {
      appsMore.addEventListener('click', function () {
        state.apps.visibleLimit += 60;
        renderApps();
      });
    }
    const appList = $('appList');
    if (appList) {
      appList.addEventListener('change', function (event) {
        const target = event.target;
        if (!target || target.tagName !== 'SELECT' || !target.dataset.pkg) return;
        onAppModeChange(target.dataset.pkg, target.value, target);
      });
    }

    const intervalSelect = $('recordInterval');
    if (intervalSelect) {
      intervalSelect.addEventListener('change', function () {
        const value = normalizeInterval(intervalSelect.value);
        if (value === null) return;
        state.power.intervalSec = value;
        state.power.intervalTouched = true;
        renderRecorder();
      });
    }
    const bindButton = function (id, handler) {
      const node = $(id);
      if (node) node.addEventListener('click', handler);
    };
    bindButton('recordStartBtn', onRecordStart);
    bindButton('recordStopBtn', onRecordStop);
    bindButton('recordReadBtn', onRecordRead);
    bindButton('recordClearBtn', onRecordClear);

    document.addEventListener('visibilitychange', onVisibilityChange);
    window.addEventListener('pagehide', stopScreenRequests);

    let resizeRaf = 0;
    window.addEventListener('resize', function () {
      if (resizeRaf) cancelAnimationFrame(resizeRaf);
      resizeRaf = requestAnimationFrame(function () {
        resizeRaf = 0;
        if (state.activeTab === 'power') { state.power.drawnChartKey = null; scheduleChartDraw(); }
      });
    });

    if (typeof window.matchMedia === 'function') {
      const media = window.matchMedia('(prefers-color-scheme: dark)');
      const onSchemeChange = function () {
        if (state.activeTab === 'power') { state.power.drawnChartKey = null; scheduleChartDraw(); }
      };
      if (typeof media.addEventListener === 'function') media.addEventListener('change', onSchemeChange);
      else if (typeof media.addListener === 'function') media.addListener(onSchemeChange);
    }
  }

  function renderAll() {
    renderHeader();
    renderOverview();
    renderSchedule();
    renderApps();
    renderPowerPage();
    renderLogsState();
  }

  function init() {
    buildCoreCards();
    bindEvents();
    state.connected = typeof HPApp.hasBridge === 'function'
      ? HPApp.hasBridge()
      : !!(window.ksu && typeof window.ksu.exec === 'function');

    if (!state.connected) {
      state.modes = { modes: PREVIEW_MODES, camera: PREVIEW_CAMERA, version: 'v2.4.1' };
      state.modesLoaded = true;
      renderAll();
      return;
    }
    state.stateClient = createStateClient();
    if (!state.stateClient) { state.overviewError = new Error('状态客户端不可用'); renderAll(); return; }
    // Static policy cards are available before the first backend response.
    state.modes = { modes: PREVIEW_MODES, camera: PREVIEW_CAMERA, version: 'v2.4.1' };
    state.modesLoaded = true;
    // Rendering helpers must exist before the power tab is opened; polling belongs to the active tab only.
    renderAll();
    renderPowerPage();
    startScreenRequests();
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init, { once: true });
  } else {
    init();
  }
})();
