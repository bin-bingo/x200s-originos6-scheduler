#!/usr/bin/env python3
"""v2.4.2 native backend interpreter — host simulator & static validator.

Reads pack/profile.v242.tsv (the compile product of tools/profile-compile.py),
expands a (mode, scope) scheme to a flat primitive write list.  Used by unit
tests only; on-device the same TSV is consumed by bin/v242/profile-engine.sh.
"""
from __future__ import annotations
import argparse, json, sys
from pathlib import Path

ROOTS = ["0", "4", "7"]


class ExpandError(Exception):
    pass


class Engine:
    def __init__(self, tsv_path: Path):
        self.tsv = tsv_path.read_text("utf-8").splitlines()
        self.aliases = {}
        self.presets = {}
        self.schemes = {}
        self.values = {}
        self.reset_rows = []
        for ln in self.tsv:
            f = ln.split("\t")
            if f[0] == "ALIAS":
                self.aliases[f[1]] = f[2]
            elif f[0] == "PRESET":
                self.presets.setdefault(f[1], []).append(f[2:])
            elif f[0] == "SCHEME":
                self.schemes.setdefault((f[1], f[2]), []).append(f[3:])
            elif f[0] == "VALUES":
                self.values.setdefault(f[1], {})[int(f[2])] = f[3]

    def alias(self, s):
        if s.startswith("$"):
            if s[1:] not in self.aliases:
                raise ExpandError(f"unknown alias {s}")
            return self.aliases[s[1:]]
        return s

    def expand(self, mode, scope, _depth=0, _seen=None):
        """Return flat list of op tuples [op, arg...]."""
        if _seen is None: _seen = set()
        key = (mode, scope)
        if key not in self.schemes: raise ExpandError(f"no scheme {mode}/{scope}")
        out = []
        for row in self.schemes[key]:
            out.extend(self._one(row, _depth, _seen))
        return out

    def _one(self, row, depth, seen):
        op = row[0]; args = list(row[1:])
        if op == "@preset":
            nm = args[0]
            if depth >= 4: raise ExpandError("preset depth exceeded: " + nm)
            if nm in seen: raise ExpandError("preset cycle: " + nm)
            if nm not in self.presets: raise ExpandError("unknown preset " + nm)
            out = []
            for p in self.presets[nm]:
                out.extend(self._one(p, depth + 1, seen | {nm}))
            return out
        return [[op] + args]

    # ---- primitive classifier ----
    def primitives(self, mode, scope):
        """Normalised write intents: dict list.
        kind: write | ioctl | vendor
        constraint: exact | raise | lower  (^ -> raise, < -> lower, #/number -> exact)
        """
        res = []
        for r in self.expand(mode, scope):
            op, args = r[0], r[1:]
            if op == "$hp_thread_mode":
                res.append(dict(kind="state", file="thread-mode", value=args[0])); continue
            if op == "$hp_frequency_state":
                res.append(dict(kind="state", file="frequency-state", value=args[0])); continue
            if op == "@cpu_freqs_min":
                res += [dict(kind="write", path=f"/sys/devices/system/cpu/cpufreq/policy{p}/scaling_min_freq", value=args[i], constraint=cons(args[i])) for i, p in enumerate(ROOTS)]
            elif op == "@cpu_freqs_max":
                res += [dict(kind="write", path=f"/sys/devices/system/cpu/cpufreq/policy{p}/scaling_max_freq", value=args[i], constraint=cons(args[i])) for i, p in enumerate(ROOTS)]
            elif op == "@cpuset":
                for i, nm in enumerate(["background", "system-background", "foreground", "top-app"]):
                    res.append(dict(kind="write", path=f"/dev/cpuset/{nm}/cpus", value=args[i], constraint="exact"))
            elif op == "@values":
                slots = self.values.get(args[0], {})
                for i, v in enumerate(args[1:]):
                    res.append(dict(kind="write", path=slots[i], value=v, constraint="exact"))
            elif op == "@ioctl":
                res.append(dict(kind="ioctl", device=args[0], args=args[1:]))
            elif op == "@limiter":
                res.append(dict(kind="write", path="/sys/rsc/fas/fla_break_freq_enable", value=args[0], constraint="exact"))
            elif op in ("@input_detect", "@ddr_l3_booster", "@governor", "@mtk_reset"):
                res.append(dict(kind="vendor", op=op, args=args))
            elif op.startswith("$"):
                res.append(dict(kind="write", path=self.alias(op), value=args[0], constraint=cons(args[0])))
            elif op.startswith("/"):
                res.append(dict(kind="write", path=op, value=args[0], constraint=cons(args[0])))
            else:
                raise ExpandError("unhandled op " + op)
        return res


def cons(v: str) -> str:
    if v.startswith("^"): return "raise"
    if v.startswith("<"): return "lower"
    return "exact"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("tsv")
    ap.add_argument("mode")
    ap.add_argument("scope")
    ap.add_argument("--primitives", action="store_true")
    a = ap.parse_args()
    e = Engine(Path(a.tsv))
    if a.primitives:
        print(json.dumps(e.primitives(a.mode, a.scope), ensure_ascii=False, indent=1))
    else:
        for r in e.expand(a.mode, a.scope): print("\t".join(r))


if __name__ == "__main__":
    main()
