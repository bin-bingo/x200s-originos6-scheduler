#!/usr/bin/env python3
"""v2.4.2 F4 — 自定义规则 user-rules.json 校验 / 匹配（§6）。

CLI:
  v242_rules.py validate <file>
  v242_rules.py lookup <file> <package> [<activity>]
"""
from __future__ import annotations
import json, re, sys
from pathlib import Path

ALLOWED_MODES = ("powersave", "balance", "performance", "fast", "pedestal")
PKG_RE = re.compile(r"^[A-Za-z0-9_.]{1,128}$")
MAX_RULES = 256
MAX_BYTES = 64 * 1024


def validate_file(path):
    p = Path(path)
    try:
        raw = p.read_bytes()
    except OSError as e:
        return {"ok": False, "errors": [f"cannot read: {e}"], "revision": None}
    if len(raw) > MAX_BYTES:
        return {"ok": False, "errors": [f"file too large: {len(raw)} > {MAX_BYTES} bytes"], "revision": None}
    try:
        obj = json.loads(raw.decode("utf-8"))
    except Exception as e:
        return {"ok": False, "errors": [f"invalid JSON: {e}"], "revision": None}
    errs = []
    if not isinstance(obj, dict): return {"ok": False, "errors": ["top-level must be object"], "revision": None}
    if obj.get("schema") != 1: errs.append("schema must be 1")
    rules = obj.get("rules")
    if not isinstance(rules, list): errs.append("rules must be an array")
    else:
        if len(rules) > MAX_RULES: errs.append(f"too many rules: {len(rules)} > {MAX_RULES}")
        seen = set()
        for i, r in enumerate(rules):
            pre = f"rules[{i}]"
            if not isinstance(r, dict): errs.append(pre + ": not object"); continue
            rid = r.get("id")
            if not isinstance(rid, str) or not rid: errs.append(pre + ".id required string")
            elif rid in seen: errs.append(pre + f".id duplicate: {rid}")
            else: seen.add(rid)
            if "enabled" in r and not isinstance(r["enabled"], bool): errs.append(pre + ".enabled must be bool")
            pri = r.get("priority")
            if not isinstance(pri, int) or isinstance(pri, bool) or not (1 <= pri <= 999):
                errs.append(pre + ".priority must be int 1..999")
            m = r.get("match")
            if not isinstance(m, dict): errs.append(pre + ".match must be object"); m = {}
            pkg = m.get("package")
            if not isinstance(pkg, str) or not PKG_RE.match(pkg): errs.append(pre + ".match.package invalid")
            act = m.get("activity")
            if act is not None and (not isinstance(act, str) or (act != "*" and ("*" in act or "/" not in act))):
                errs.append(pre + ".match.activity must be full component or *")
            s = r.get("set")
            if not isinstance(s, dict): errs.append(pre + ".set must be object"); s = {}
            if s.get("mode") not in ALLOWED_MODES: errs.append(pre + ".set.mode invalid")
            if "note" in s and not isinstance(s["note"], str): errs.append(pre + ".note must be string")
    try: rev = obj.get("revision", 0)
    except Exception: rev = None
    if not isinstance(rev, int) or isinstance(rev, bool) or rev < 0: errs.append("revision must be non-negative int")
    return {"ok": len(errs) == 0, "errors": errs, "revision": rev if "rev" in locals() else None}


def lookup(obj, package, activity=""):
    """first-match wins: enabled first, priority desc, then array order."""
    rules = obj.get("rules") or []
    cand = [ (i, r) for i, r in enumerate(rules) if r.get("enabled", True) is not False ]
    cand.sort(key=lambda x: (-int(x[1].get("priority", 0)), x[0]))
    for i, r in cand:
        m = r.get("match") or {}
        if m.get("package") != package: continue
        a = m.get("activity")
        if a and a != "*" and a != activity: continue
        return {"matched": True, "rule_id": r.get("id"), "mode": (r.get("set") or {}).get("mode"), "index": i}
    return {"matched": False}


def main(argv):
    if len(argv) < 2: print("usage: v242_rules.py validate <file> | lookup <file> <pkg> [<activity>]"); return 2
    if argv[0] == "validate":
        r = validate_file(argv[1]); print(json.dumps(r, ensure_ascii=False)); return 0 if r["ok"] else 1
    if argv[0] == "lookup":
        obj = json.loads(Path(argv[1]).read_text("utf-8")); print(json.dumps(lookup(obj, argv[2], argv[3] if len(argv) > 3 else ""), ensure_ascii=False)); return 0
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
