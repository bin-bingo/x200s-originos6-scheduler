#!/usr/bin/env python3
"""v2.4.2 F5 — 开发者模式 dev-profiles.json 校验 + DRAFT/TRIAL/SAVE/LOCK 状态机（§7）。"""
from __future__ import annotations
import hashlib, json, re

ALLOWED_MODES = ("powersave", "balance", "performance", "fast", "pedestal")
CPUSET_RE = re.compile(r"^[0-7](-[0-7])?(,[0-7](-[0-7])?)*$")
FIELDS = ("minKHz", "maxKHz", "gpuIndex", "ddrHz", "eas", "topApp", "foreground",
          "background", "systemBackground", "cpu6Online", "cpu7Online")


def _cpuset_ok(s):
    if not isinstance(s, str) or not CPUSET_RE.match(s): return False
    for part in s.split(","):
        a, _, b = part.partition("-")
        if b and int(a) > int(b): return False
    return True


def validate(obj, hw):
    """hw = {"khz": [[...],[...],[...]], "gpuIndexToMHz": {...}, "ddr": [...],
             "cpu6Online": true, "cpu7Online": true}; returns (errors)."""
    e = []
    if not isinstance(obj, dict): return ["top-level must be object"]
    if obj.get("schema") != 1: e.append("schema must be 1")
    ps = obj.get("profiles")
    if not isinstance(ps, list): return e + ["profiles must be array"]
    for i, p in enumerate(ps):
        pre = f"profiles[{i}]"
        if not isinstance(p, dict): e.append(pre + " not object"); continue
        if not p.get("id"): e.append(pre + ".id missing")
        for j, key in enumerate(("minKHz", "maxKHz")):
            v = p.get(key)
            if not isinstance(v, list) or len(v) != 3: e.append(pre + f".{key} must be [3]"); continue
            for c, x in enumerate(v):
                if not isinstance(x, int) or x not in hw["khz"][c]: e.append(pre + f".{key}[{c}]={x} not in scaling_available_frequencies")
        try:
            if any(p["minKHz"][c] > p["maxKHz"][c] for c in range(3)): e.append(pre + ".minKHz>maxKHz")
        except Exception: pass
        gi = p.get("gpuIndex")
        if not isinstance(gi, int) or str(gi) not in {str(k) for k in hw.get("gpuIndexToMHz", {})}:
            e.append(pre + ".gpuIndex not in gpuIndex->MHz table")
        if p.get("ddrHz") not in hw.get("ddr", []): e.append(pre + ".ddrHz not in ddr_mapping.conf")
        if not isinstance(p.get("eas"), list) or len(p["eas"]) != 3: e.append(pre + ".eas must be [3]")
        for k in ("topApp", "foreground", "background", "systemBackground"):
            if not _cpuset_ok(p.get(k)): e.append(pre + f".{k} invalid cpuset")
        for k in ("cpu6Online", "cpu7Online"):
            if not isinstance(p.get(k), bool): e.append(pre + f".{k} must be bool")
        if "locked" in p and not isinstance(p["locked"], bool): e.append(pre + ".locked must be bool")
    return e


def value_hash(p):
    payload = {k: p.get(k) for k in FIELDS}
    return hashlib.sha256(json.dumps(payload, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


class DevState:
    """Tiny state machine; state file = state/dev-trial.json（§7）。
    None -> DRAFT; start_trial -> TRIAL (expires); tick after expires -> restores basedOn.
    """
    def __init__(self, state_path=None): self.state = {"id": None, "expires": 0, "prev": None} if state_path is None else None

    def start_trial(self, profile_id, basedOn, now, duration=15):
        duration = min(int(duration), 60)
        self.state = {"id": profile_id, "expires": now + duration, "prev": basedOn}
        return self.state

    def tick(self, now):
        """returns ('trial', id) | ('expired', prev)."""
        if self.state.get("id") and now >= self.state.get("expires", 0):
            prev = self.state.get("prev"); self.state = {}; return ("expired", prev)
        if self.state.get("id"): return ("trial", self.state["id"])
        return ("draft", None)


def lock_profile(p):
    p = dict(p); p["locked"] = True; p["valueHash"] = value_hash(p); return p


def check_locked(p):
    """LOCK 档载入时 hash 不符 → 拒该档回退默认。"""
    if p.get("locked"):
        return p.get("valueHash") == value_hash(p)
    return True
