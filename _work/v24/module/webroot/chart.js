(function () {
  'use strict';

  const HPApp = globalThis.HPApp = globalThis.HPApp || {};

  function finiteNumber(value) {
    return typeof value === 'number' && Number.isFinite(value) ? value : null;
  }

  function signedPowerW(powerMw) {
    const mw = finiteNumber(powerMw);
    if (mw === null) return null;
    const watts = mw / 1000;
    return watts === 0 ? 0 : watts;
  }

  function formatSignedPower(powerMw) {
    const watts = signedPowerW(powerMw);
    if (watts === null) return '--';
    const text = Math.abs(watts).toFixed(2) + ' W';
    if (watts > 0) return '+' + text;
    if (watts < 0) return '-' + text;
    return text;
  }

  class RingBuffer {
    constructor(capacity) {
      const cap = capacity === undefined ? 60 : capacity;
      if (!Number.isInteger(cap) || cap < 1) throw new RangeError('RingBuffer capacity must be a positive integer');
      this.capacity = cap;
      this._items = [];
    }

    get length() {
      return this._items.length;
    }

    get size() {
      return this._items.length;
    }

    push(item) {
      if (this._items.length >= this.capacity) this._items.shift();
      this._items.push(item);
      return this._items.length;
    }

    clear() {
      this._items.length = 0;
    }

    toArray() {
      return this._items.slice();
    }
  }

  function meanFinite(values) {
    if (!Array.isArray(values)) return null;
    let sum = 0;
    let count = 0;
    for (let i = 0; i < values.length; i += 1) {
      const n = finiteNumber(values[i]);
      if (n !== null) {
        sum += n;
        count += 1;
      }
    }
    return count > 0 ? sum / count : null;
  }

  // Axis maxima: 4 W minimum, then 10 / 20 / 50 / 100 ... W.
  // Tick steps therefore progress through 1 / 2 / 5 / 10 ... W.
  function fitAxisMax(peakW) {
    const raw = finiteNumber(peakW);
    const peak = raw === null ? 0 : Math.abs(raw);
    if (peak <= 4) return 4;
    let scale = 10;
    for (let i = 0; i < 300; i += 1) {
      const candidates = [scale, scale * 2, scale * 5];
      for (let j = 0; j < candidates.length; j += 1) {
        if (candidates[j] >= peak) return candidates[j];
      }
      scale *= 10;
    }
    return 1000;
  }

  function axisTicks(axisMax) {
    const top = fitAxisMax(axisMax);
    let divisions = 4;
    if (top > 4) {
      const exponent = Math.floor(Math.log10(top));
      const coefficient = top / Math.pow(10, exponent);
      if (Math.abs(coefficient - 1) < 1e-9 || Math.abs(coefficient - 5) < 1e-9) divisions = 5;
    }
    const step = top / divisions;
    const ticks = [];
    for (let i = 0; i <= divisions; i += 1) {
      const value = Number((i * step).toPrecision(12));
      ticks.push(value === 0 ? 0 : value);
    }
    return ticks;
  }

  function downsampleSeries(values, maxPoints) {
    const limit = Number.isInteger(maxPoints) && maxPoints > 0 ? maxPoints : 60;
    const list = Array.isArray(values) ? values : [];
    if (list.length <= limit) return list.slice();
    const result = [];
    for (let i = 0; i < limit; i += 1) {
      const start = Math.floor(i * list.length / limit);
      const end = Math.floor((i + 1) * list.length / limit);
      let sum = 0;
      let count = 0;
      for (let j = start; j < end; j += 1) {
        const n = finiteNumber(list[j]);
        if (n !== null) {
          sum += n;
          count += 1;
        }
      }
      if (count > 0) result.push(sum / count);
    }
    return result;
  }

  function computeChartModel(samples, options) {
    const opts = options && typeof options === 'object' ? options : {};
    const values = [];
    if (Array.isArray(samples)) {
      for (let i = 0; i < samples.length; i += 1) {
        const entry = samples[i];
        let value = null;
        if (typeof entry === 'number') {
          value = finiteNumber(entry);
          if (value !== null) value = Math.abs(value);
        } else if (entry && typeof entry === 'object') {
          const watts = signedPowerW(entry.powerMw);
          if (watts !== null) value = Math.abs(watts);
        }
        if (value !== null) values.push(value);
      }
    }
    let peakW = 0;
    for (let i = 0; i < values.length; i += 1) {
      if (values[i] > peakW) peakW = values[i];
    }
    const axisMax = fitAxisMax(peakW);
    const ticks = axisTicks(axisMax);
    const meanW = meanFinite(values);
    const maxPoints = Number.isInteger(opts.maxPoints) && opts.maxPoints > 0 ? opts.maxPoints : 240;
    return {
      values: values,
      downsampled: downsampleSeries(values, maxPoints),
      meanW: meanW,
      peakW: peakW,
      axisMax: axisMax,
      ticks: ticks,
      count: values.length,
      insufficient: values.length < 2
    };
  }

  function sourceObjects(sources) {
    const objects = [];
    for (let i = 0; i < sources.length; i += 1) {
      const src = sources[i];
      if (!src || typeof src !== 'object') continue;
      objects.push(src);
      if (src.battery && typeof src.battery === 'object') objects.push(src.battery);
      if (src.batteryMeta && typeof src.batteryMeta === 'object') objects.push(src.batteryMeta);
      if (src.health && typeof src.health === 'object') objects.push(src.health);
      if (src.totals && typeof src.totals === 'object') objects.push(src.totals);
    }
    return objects;
  }

  function firstFiniteKey(objects, keys, options) {
    const opts = options && typeof options === 'object' ? options : {};
    const min = opts.minExclusive !== undefined ? opts.minExclusive : 0;
    for (let i = 0; i < objects.length; i += 1) {
      const obj = objects[i];
      for (let j = 0; j < keys.length; j += 1) {
        const value = finiteNumber(obj[keys[j]]);
        if (value !== null && value > min) return value;
      }
    }
    return null;
  }

  function isPlausibleFullUah(fullUah, designUah) {
    if (fullUah === null || fullUah <= 0) return false;
    if (designUah === null || designUah <= 0) return true;
    return fullUah >= designUah * 0.5 && fullUah <= designUah * 1.5;
  }

  function extractBatteryMeta() {
    const sources = Array.prototype.slice.call(arguments);
    const objects = sourceObjects(sources);

    const nominalVoltageV = firstFiniteKey(objects, [
      'nominalVoltageV', 'batteryNominalVoltageV', 'nominalVoltage', 'nominalVoltageVolts',
      'nominal_voltage_v', 'nominalVoltageVoltsV'
    ]);

    const voltageFromUv = firstFiniteKey(objects, ['nominalVoltageUv', 'batteryNominalVoltageUv']);
    const voltageFromMv = firstFiniteKey(objects, ['nominalVoltageMv', 'batteryNominalVoltageMv']);
    const resolvedVoltageV = nominalVoltageV !== null
      ? nominalVoltageV
      : (voltageFromUv !== null ? voltageFromUv / 1000000 : (voltageFromMv !== null ? voltageFromMv / 1000 : null));

    let designUah = firstFiniteKey(objects, [
      'chargeFullDesignUah', 'batteryChargeFullDesignUah', 'designCapacityUah',
      'designUah', 'chargeFullDesign', 'charge_full_design', 'charge_full_design_uah',
      'batteryDesignUah'
    ]);
    if (designUah === null) {
      // power-live.totals.mah / totals.designMah are design capacity in mAh,
      // not accumulated sampling. Prefer charge_full_design when present.
      const designMah = firstFiniteKey(objects, ['designMah', 'design_capacity_mah', 'mah']);
      if (designMah !== null) designUah = designMah * 1000;
    }

    // Backend effective fields win when valid; otherwise derive from charge_full
    // (health-corrected full capacity), then health percent, then design fallback.
    let effectiveDirectUah = firstFiniteKey(objects, [
      'effectiveFullUah', 'usableFullUah', 'effectiveFullCapacityUah', 'effectiveCapacityUah'
    ]);
    if (effectiveDirectUah === null) {
      const effectiveMah = firstFiniteKey(objects, ['effectiveFullMah', 'usableFullMah', 'effectiveCapacityMah']);
      if (effectiveMah !== null) effectiveDirectUah = effectiveMah * 1000;
    }

    // charge_full / health-corrected full capacity in µAh. totals.fullMah is the
    // charge_full value in mAh, while chargeFullUah stays in µAh.
    let rawFullUah = firstFiniteKey(objects, [
      'healthChargeFullUah', 'chargeFullUah', 'batteryChargeFullUah', 'batteryHealthChargeFullUah',
      'fullChargeUah', 'healthChargeFull'
    ]);
    if (rawFullUah === null) {
      const fullMah = firstFiniteKey(objects, ['fullMah', 'chargeFullMah', 'healthChargeFullMah']);
      if (fullMah !== null) rawFullUah = fullMah * 1000;
    }
    const validFullUah = isPlausibleFullUah(rawFullUah, designUah) ? rawFullUah : null;

    const rawHealthPercent = firstFiniteKey(objects, [
      'healthPercent', 'batteryHealthPercent', 'health_percent'
    ], { minExclusive: 0 });
    const healthPercent = rawHealthPercent !== null && rawHealthPercent <= 150 ? rawHealthPercent : null;

    let effectiveFullUah = null;
    let fullSource = null;
    if (isPlausibleFullUah(effectiveDirectUah, designUah)) {
      effectiveFullUah = effectiveDirectUah;
      const matchesFull = validFullUah !== null && Math.abs(validFullUah - effectiveDirectUah) < 0.5;
      const equalsDesign = designUah !== null && Math.abs(designUah - effectiveDirectUah) < 0.5;
      if (matchesFull) fullSource = 'full';
      else if (equalsDesign) fullSource = 'design';
      else fullSource = 'full';
    }
    if (effectiveFullUah === null && validFullUah !== null) {
      effectiveFullUah = validFullUah;
      fullSource = 'full';
    }
    if (effectiveFullUah === null && healthPercent !== null && designUah !== null) {
      effectiveFullUah = designUah * healthPercent / 100;
      fullSource = 'healthPercent';
    }
    if (effectiveFullUah === null && designUah !== null) {
      effectiveFullUah = designUah;
      fullSource = 'design';
    }

    return {
      nominalVoltageV: resolvedVoltageV,
      chargeFullDesignUah: designUah,
      healthChargeFullUah: validFullUah,
      effectiveFullUah: effectiveFullUah,
      fullSource: fullSource,
      healthPercent: healthPercent
    };
  }

  function estimateRuntime(input) {
    if (!input || typeof input !== 'object') return null;
    let discharging;
    if (typeof input.discharging === 'boolean') {
      discharging = input.discharging;
    } else if (typeof input.isDischarging === 'boolean') {
      discharging = input.isDischarging;
    } else if (typeof input.status === 'string' && input.status.trim()) {
      discharging = /^discharg/i.test(input.status.trim());
    } else {
      discharging = true;
    }
    if (input.charging === true) discharging = false;
    if (!discharging) return null;

    const capacity = finiteNumber(input.capacity);
    let averageDischargeW = finiteNumber(input.averageDischargeW);
    if (averageDischargeW === null) averageDischargeW = finiteNumber(input.avgDischargeW);
    const nominalVoltageV = finiteNumber(input.nominalVoltageV);
    let designUah = finiteNumber(input.chargeFullDesignUah);
    if (designUah === null) designUah = finiteNumber(input.designUah);
    if (capacity === null || capacity < 0 || capacity > 100) return null;
    if (averageDischargeW === null || averageDischargeW < 0.05) return null;
    if (nominalVoltageV === null || nominalVoltageV <= 0) return null;

    let healthUah = finiteNumber(input.healthChargeFullUah);
    if (healthUah === null) healthUah = finiteNumber(input.chargeFullUah);
    if (healthUah === null) healthUah = finiteNumber(input.fullUah);
    const validHealthUah = isPlausibleFullUah(healthUah, designUah) ? healthUah : null;
    const healthPercent = finiteNumber(input.healthPercent);

    let directEffectiveUah = finiteNumber(input.effectiveFullUah);
    if (directEffectiveUah === null) {
      const effectiveMah = finiteNumber(input.effectiveFullMah);
      if (effectiveMah !== null) directEffectiveUah = effectiveMah * 1000;
    }

    let effectiveFullUah = null;
    let basis = null;
    const sourceHint = typeof input.fullSource === 'string' ? input.fullSource : null;
    if (isPlausibleFullUah(directEffectiveUah, designUah)) {
      effectiveFullUah = directEffectiveUah;
      if (sourceHint === 'full' || sourceHint === 'design' || sourceHint === 'healthPercent') {
        basis = sourceHint;
      } else {
        const matchesFull = validHealthUah !== null && Math.abs(validHealthUah - directEffectiveUah) < 0.5;
        const equalsDesign = designUah !== null && Math.abs(designUah - directEffectiveUah) < 0.5;
        basis = matchesFull ? 'full' : (equalsDesign ? 'design' : 'full');
      }
    }
    if (effectiveFullUah === null && validHealthUah !== null) {
      effectiveFullUah = validHealthUah;
      basis = 'full';
    }
    if (effectiveFullUah === null && healthPercent !== null && healthPercent > 0 && healthPercent <= 150 && designUah !== null) {
      effectiveFullUah = designUah * healthPercent / 100;
      basis = 'healthPercent';
    }
    if (effectiveFullUah === null && designUah !== null && designUah > 0) {
      effectiveFullUah = designUah;
      basis = 'design';
    }
    if (effectiveFullUah === null || effectiveFullUah <= 0) return null;

    const designWh = designUah !== null && designUah > 0 ? designUah * nominalVoltageV / 1000000 : null;
    const effectiveWh = effectiveFullUah * nominalVoltageV / 1000000;
    if (!Number.isFinite(effectiveWh) || effectiveWh <= 0) return null;
    const remainingWh = effectiveWh * capacity / 100;
    const hours = remainingWh / averageDischargeW;
    if (!Number.isFinite(hours) || hours < 0) return null;

    const source = basis === 'design' ? 'design' : (basis === 'full' ? 'charge_full' : (basis || null));
    return {
      hours: hours,
      designWh: designWh,
      effectiveWh: effectiveWh,
      fullWh: effectiveWh,
      effectiveFullUah: effectiveFullUah,
      remainingWh: remainingWh,
      capacity: capacity,
      averageDischargeW: averageDischargeW,
      basis: basis,
      source: source,
      estimated: basis !== 'full'
    };
  }

  function sampleTimestamp(sample) {
    if (!sample || typeof sample !== 'object') return null;
    const keys = ['ts', 'timestamp', 'epochMs', 'epoch_ms'];
    for (let i = 0; i < keys.length; i += 1) {
      const value = finiteNumber(sample[keys[i]]);
      if (value !== null) return value;
    }
    return null;
  }

  function normalizeStatus(value) {
    return typeof value === 'string' ? value.trim() : '';
  }

  function computePowerStats(samples, options) {
    const opts = options && typeof options === 'object' ? options : {};
    const list = Array.isArray(samples) ? samples.filter(function (s) { return s && typeof s === 'object'; }) : [];
    const validPower = [];
    const dischargeWatts = [];
    let maxBatteryMilliC = null;
    let maxSocMilliC = null;

    for (let i = 0; i < list.length; i += 1) {
      const sample = list[i];
      const watts = signedPowerW(sample.powerMw);
      if (watts !== null) {
        validPower.push({ watts: watts, ts: sampleTimestamp(sample) });
        if (watts < 0) dischargeWatts.push(Math.abs(watts));
      }
      const batteryMc = finiteNumber(sample.batteryMilliC);
      if (batteryMc !== null && (maxBatteryMilliC === null || batteryMc > maxBatteryMilliC)) maxBatteryMilliC = batteryMc;
      const socMc = finiteNumber(sample.socMilliC);
      if (socMc !== null && (maxSocMilliC === null || socMc > maxSocMilliC)) maxSocMilliC = socMc;
    }

    let durationSec = null;
    const stamps = [];
    for (let i = 0; i < validPower.length; i += 1) {
      if (validPower[i].ts !== null) stamps.push(validPower[i].ts);
    }
    if (stamps.length === 1) {
      durationSec = 0;
    } else if (stamps.length >= 2) {
      const min = Math.min.apply(null, stamps);
      const max = Math.max.apply(null, stamps);
      durationSec = Math.max(0, (max - min) / 1000);
    }

    const avgDischargeW = meanFinite(dischargeWatts);
    const peakDischargeW = dischargeWatts.length ? Math.max.apply(null, dischargeWatts) : null;
    const valleyDischargeW = dischargeWatts.length ? Math.min.apply(null, dischargeWatts) : null;
    const maxTempCandidates = [];
    if (maxBatteryMilliC !== null) maxTempCandidates.push(maxBatteryMilliC / 1000);
    if (maxSocMilliC !== null) maxTempCandidates.push(maxSocMilliC / 1000);
    const maxTempC = maxTempCandidates.length ? Math.max.apply(null, maxTempCandidates) : null;
    const elapsed = Number.isFinite(opts.elapsedSec) && opts.elapsedSec >= 0 ? opts.elapsedSec : durationSec;

    const latest = list.length ? list[list.length - 1] : null;
    const latestW = latest ? signedPowerW(latest.powerMw) : null;
    let discharging = false;
    if (latest) {
      const status = normalizeStatus(latest.batteryStatus) || normalizeStatus(latest.status);
      if (status) discharging = /^discharg/i.test(status);
      else if (latestW !== null) discharging = latestW < 0;
    }

    let capacity = finiteNumber(opts.capacity);
    if (capacity === null && latest && latest.capacity !== undefined) capacity = finiteNumber(latest.capacity);
    const meta = extractBatteryMeta(opts.batteryMeta || {}, latest || {});
    const runtime = estimateRuntime({
      capacity: capacity,
      averageDischargeW: avgDischargeW,
      nominalVoltageV: meta.nominalVoltageV,
      chargeFullDesignUah: meta.chargeFullDesignUah,
      healthChargeFullUah: meta.healthChargeFullUah,
      effectiveFullUah: meta.effectiveFullUah,
      fullSource: meta.fullSource,
      healthPercent: meta.healthPercent,
      discharging: discharging
    });

    return {
      sampleCount: validPower.length,
      dischargeCount: dischargeWatts.length,
      durationSec: elapsed,
      intervalSec: finiteNumber(opts.intervalSec),
      averageDischargeW: avgDischargeW,
      peakDischargeW: peakDischargeW,
      valleyDischargeW: valleyDischargeW,
      maxBatteryTempC: maxBatteryMilliC !== null ? maxBatteryMilliC / 1000 : null,
      maxSocTempC: maxSocMilliC !== null ? maxSocMilliC / 1000 : null,
      maxTempC: maxTempC,
      discharging: discharging,
      capacity: capacity,
      runtime: runtime,
      latestPowerW: latestW
    };
  }

  const CSV_HEADER = Object.freeze([
    'epoch_ms', 'status', 'capacity', 'voltage_uv', 'current_ua', 'power_mw',
    'battery_milli_c', 'soc_milli_c', 'ddr_hz', 'gpu_index', 'mode', 'foreground'
  ]);

  function splitCsvLine(line) {
    const fields = [];
    let current = '';
    let inQuotes = false;
    for (let i = 0; i < line.length; i += 1) {
      const ch = line[i];
      if (inQuotes) {
        if (ch === '"') {
          if (line[i + 1] === '"') {
            current += '"';
            i += 1;
          } else {
            inQuotes = false;
          }
        } else {
          current += ch;
        }
      } else if (ch === '"' && current === '') {
        inQuotes = true;
      } else if (ch === ',') {
        fields.push(current);
        current = '';
      } else {
        current += ch;
      }
    }
    fields.push(current);
    return fields;
  }

  function parseStrictNumber(field) {
    const text = typeof field === 'string' ? field.trim() : '';
    if (!text) return null;
    const value = Number(text);
    return Number.isFinite(value) ? value : null;
  }

  function parseRecordCsv(lines) {
    if (!Array.isArray(lines)) {
      return { ok: false, error: '记录数据格式错误', header: [], rows: [], skipped: 0 };
    }
    let headerIndex = -1;
    let header = [];
    for (let i = 0; i < lines.length; i += 1) {
      if (typeof lines[i] !== 'string') continue;
      const cleaned = lines[i].replace(/^\uFEFF/, '').trim();
      if (!cleaned) continue;
      headerIndex = i;
      header = splitCsvLine(cleaned).map(function (item) { return item.trim(); });
      break;
    }
    if (headerIndex < 0) {
      return { ok: false, error: '记录为空', header: [], rows: [], skipped: 0 };
    }
    if (header.length !== CSV_HEADER.length || header.some(function (name, index) { return name !== CSV_HEADER[index]; })) {
      return { ok: false, error: 'CSV 表头无法识别', header: header, rows: [], skipped: 0 };
    }

    const rows = [];
    let skipped = 0;
    for (let i = headerIndex + 1; i < lines.length; i += 1) {
      if (typeof lines[i] !== 'string') {
        skipped += 1;
        continue;
      }
      const rawLine = lines[i].replace(/\r$/, '');
      if (!rawLine.trim()) continue;
      const fields = splitCsvLine(rawLine);
      if (fields.length !== header.length) {
        skipped += 1;
        continue;
      }
      const status = fields[1].trim();
      const mode = fields[10].trim();
      const foreground = fields[11].trim();
      const epochMs = parseStrictNumber(fields[0]);
      const capacity = parseStrictNumber(fields[2]);
      const voltageUv = parseStrictNumber(fields[3]);
      const currentUa = parseStrictNumber(fields[4]);
      const powerMw = parseStrictNumber(fields[5]);
      const batteryMilliC = parseStrictNumber(fields[6]);
      const socMilliC = parseStrictNumber(fields[7]);
      const ddrHz = parseStrictNumber(fields[8]);
      const gpuIndex = parseStrictNumber(fields[9]);
      if (!status || !mode || epochMs === null || capacity === null || capacity < 0 || capacity > 100 ||
          voltageUv === null || currentUa === null || powerMw === null || batteryMilliC === null ||
          socMilliC === null || ddrHz === null || gpuIndex === null) {
        skipped += 1;
        continue;
      }
      rows.push({
        epochMs: epochMs,
        status: status,
        capacity: capacity,
        voltageUv: voltageUv,
        currentUa: currentUa,
        powerMw: powerMw,
        batteryMilliC: batteryMilliC,
        socMilliC: socMilliC,
        ddrHz: ddrHz,
        gpuIndex: gpuIndex,
        mode: mode,
        foreground: foreground
      });
    }
    return { ok: true, header: header, rows: rows, skipped: skipped };
  }

  function hexToRgb(color) {
    if (typeof color !== 'string') return null;
    const text = color.trim();
    const short = /^#([0-9a-f]{3})$/i.exec(text);
    if (short) {
      return [
        parseInt(short[1][0] + short[1][0], 16),
        parseInt(short[1][1] + short[1][1], 16),
        parseInt(short[1][2] + short[1][2], 16)
      ];
    }
    const full = /^#([0-9a-f]{6})$/i.exec(text);
    if (full) {
      return [
        parseInt(full[1].slice(0, 2), 16),
        parseInt(full[1].slice(2, 4), 16),
        parseInt(full[1].slice(4, 6), 16)
      ];
    }
    const rgb = /^rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)/i.exec(text);
    if (rgb) return [Number(rgb[1]), Number(rgb[2]), Number(rgb[3])];
    return null;
  }

  function drawPowerChart(canvas, model, palette) {
    if (!canvas || typeof canvas.getContext !== 'function') return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    const colors = palette && typeof palette === 'object' ? palette : {};
    const computed = typeof globalThis.getComputedStyle === 'function' ? globalThis.getComputedStyle(canvas) : null;
    function cssVar(name, fallback) {
      if (computed) {
        const value = computed.getPropertyValue(name);
        if (value && value.trim()) return value.trim();
      }
      return fallback;
    }
    const lineColor = colors.line || cssVar('--chart-line', '#1d5fd1');
    const meanColor = colors.mean || cssVar('--chart-mean', '#0b7f99');
    const gridColor = colors.grid || cssVar('--chart-grid', 'rgba(15,23,42,0.10)');
    const textColor = colors.text || cssVar('--chart-text', '#5c6e87');

    const rect = typeof canvas.getBoundingClientRect === 'function'
      ? canvas.getBoundingClientRect()
      : { width: canvas.clientWidth || 640, height: canvas.clientHeight || 220 };
    const width = Math.max(220, Math.round(rect.width || canvas.clientWidth || 640));
    const height = Math.max(150, Math.round(rect.height || canvas.clientHeight || 220));
    const dpr = Math.max(1, Math.min(3, Number(globalThis.devicePixelRatio) || 1));

    if (canvas.width !== Math.round(width * dpr)) canvas.width = Math.round(width * dpr);
    if (canvas.height !== Math.round(height * dpr)) canvas.height = Math.round(height * dpr);
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, width, height);

    if (!model || model.insufficient || !Array.isArray(model.values) || model.values.length < 2) {
      canvas.style.visibility = 'hidden';
      return;
    }
    canvas.style.visibility = 'visible';

    const padL = 42;
    const padR = 12;
    const padT = 22;
    const padB = 22;
    const plotW = Math.max(40, width - padL - padR);
    const plotH = Math.max(40, height - padT - padB);
    const axisMax = model.axisMax > 0 ? model.axisMax : 4;
    const ticks = Array.isArray(model.ticks) && model.ticks.length ? model.ticks : axisTicks(axisMax);

    function yOf(value) {
      const ratio = Math.max(0, Math.min(1, value / axisMax));
      return padT + plotH - ratio * plotH;
    }

    ctx.font = '10.5px -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif';
    ctx.textBaseline = 'middle';
    ctx.lineWidth = 1;

    for (let i = 0; i < ticks.length; i += 1) {
      const tick = ticks[i];
      const y = yOf(tick);
      ctx.beginPath();
      ctx.strokeStyle = gridColor;
      ctx.setLineDash([]);
      ctx.moveTo(padL, Math.round(y) + 0.5);
      ctx.lineTo(padL + plotW, Math.round(y) + 0.5);
      ctx.stroke();
      ctx.fillStyle = textColor;
      ctx.textAlign = 'right';
      const label = Number.isInteger(tick) ? String(tick) + 'W' : tick.toFixed(1) + 'W';
      ctx.fillText(label, padL - 7, y);
    }

    const series = downsampleSeries(model.values, Math.max(2, Math.floor(plotW / 3)));
    const count = series.length;
    function xOf(index) {
      if (count <= 1) return padL + plotW / 2;
      return padL + (plotW * index) / (count - 1);
    }

    const rgb = hexToRgb(lineColor);
    if (count >= 2) {
      ctx.beginPath();
      for (let i = 0; i < count; i += 1) {
        const x = xOf(i);
        const y = yOf(series[i]);
        if (i === 0) ctx.moveTo(x, y);
        else ctx.lineTo(x, y);
      }
      ctx.lineTo(xOf(count - 1), padT + plotH);
      ctx.lineTo(xOf(0), padT + plotH);
      ctx.closePath();
      ctx.save();
      ctx.fillStyle = rgb ? 'rgba(' + rgb.join(',') + ',0.10)' : lineColor;
      ctx.globalAlpha = rgb ? 1 : 0.12;
      ctx.fill();
      ctx.restore();

      ctx.beginPath();
      for (let i = 0; i < count; i += 1) {
        const x = xOf(i);
        const y = yOf(series[i]);
        if (i === 0) ctx.moveTo(x, y);
        else ctx.lineTo(x, y);
      }
      ctx.strokeStyle = lineColor;
      ctx.lineWidth = 2.2;
      ctx.lineJoin = 'round';
      ctx.lineCap = 'round';
      ctx.setLineDash([]);
      ctx.stroke();

      if (count <= 60) {
        ctx.fillStyle = lineColor;
        for (let i = 0; i < count; i += 1) {
          const x = xOf(i);
          const y = yOf(series[i]);
          const radius = i === count - 1 ? 3.2 : 1.8;
          ctx.beginPath();
          ctx.arc(x, y, radius, 0, Math.PI * 2);
          ctx.fill();
        }
      }
    }

    if (model.meanW !== null && model.meanW !== undefined) {
      const meanY = yOf(model.meanW);
      ctx.save();
      ctx.beginPath();
      ctx.strokeStyle = meanColor;
      ctx.lineWidth = 1.6;
      ctx.setLineDash([5, 5]);
      ctx.moveTo(padL, meanY);
      ctx.lineTo(padL + plotW, meanY);
      ctx.stroke();
      ctx.restore();
      ctx.fillStyle = meanColor;
      ctx.textAlign = 'right';
      ctx.fillText('均值 ' + model.meanW.toFixed(2) + ' W', padL + plotW - 2, padT + 9);
    }
  }

  HPApp.signedPowerW = signedPowerW;
  HPApp.mergeLive = function (previous, update) {
    if (!update || typeof update !== 'object') return previous || {};
    const out = Object.assign({}, previous || {}, update);
    if (update.recorder && typeof update.recorder === 'object') {
      if (out.recording === undefined && typeof update.recorder.recording === 'boolean') out.recording = update.recorder.recording;
      if (out.recordInterval === undefined && Number.isFinite(update.recorder.interval)) out.recordInterval = update.recorder.interval;
      if (out.recordCount === undefined && Number.isFinite(update.recorder.count)) out.recordCount = update.recorder.count;
    }
    return out;
  };
  HPApp.formatSignedPower = formatSignedPower;
  HPApp.RingBuffer = RingBuffer;
  HPApp.meanFinite = meanFinite;
  HPApp.fitAxisMax = fitAxisMax;
  HPApp.axisTicks = axisTicks;
  HPApp.downsampleSeries = downsampleSeries;
  HPApp.computeChartModel = computeChartModel;
  HPApp.extractBatteryMeta = extractBatteryMeta;
  HPApp.estimateRuntime = estimateRuntime;
  HPApp.computePowerStats = computePowerStats;
  HPApp.parseRecordCsv = parseRecordCsv;
  HPApp.CSV_HEADER = CSV_HEADER;
  HPApp.drawPowerChart = drawPowerChart;
})();
