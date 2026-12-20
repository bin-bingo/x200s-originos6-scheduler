#!/usr/bin/env python3
"""profile.json -> profile.v242.tsv compiler (v2.4.2, M0).

The device-side interpreter never parses JSON.  This build-host tool performs
all syntax checking, alias resolution checks, @preset cycle checking and op
vocabulary checking, then writes one flat, tab-separated table.

Row format (all rows tab-separated, no quoting, no spaces inside fields):
  META   version  <n>  source_sha256  <hex>
  ALIAS  <name>  <absolute-path>
  PRESET <preset-name>  <op>  [arg...]
  SCHEME <mode>  <scope>  <op>  [arg...]
  RESET  -  <op>  [arg...]
  APP    <app-index>  <mode>  <active|inactive>  <op>  [arg...]

Unknown @ops or malformed args are a BUILD ERROR (exit != 0): the runtime is
never allowed to silently skip an op.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
from collections import Counter
from pathlib import Path

ALLOWED_AT = {
    "@preset": "1",
    "@cpu_freqs_min": "3",
    "@cpu_freqs_max": "3",
    "@ioctl": "even>=2",
    "@cpuset": "4",
    "@values": "7",
    "@limiter": "1",
    "@input_detect": "1",
    "@ddr_l3_booster": "2",
    "@mtk_reset": "0",
    "@governor": "1",
}


class CompileError(Exception):
    pass


def _chk_arity(op: str, args: list[str]) -> None:
    if op == "@ioctl":
        # args = device + (request, value) pairs
        if len(args) < 3 or len(args) % 2 != 1:
            raise CompileError(f"{op}: args must be <device> plus request/value pairs; got {len(args)}")
        return
    want = ALLOWED_AT[op]
    if ">=" in want:
        if len(args) < int(want.split(">=")[1]):
            raise CompileError(f"{op}: too few args ({len(args)})")
    elif len(args) != int(want):
        raise CompileError(f"{op}: expected {want} args, got {len(args)}")


def validate_op(op, where: str, aliases: dict[str, str], preset_names: set[str]) -> str:
    """Return the op name to write in the TSV; raise CompileError on any doubt."""
    if not isinstance(op, list) or not op or not isinstance(op[0], str):
        raise CompileError(f"{where}: malformed op (must be non-empty array)")
    name = op[0]
    args = op[1:]
    if all(isinstance(x, str) for x in args) is False:
        raise CompileError(f"{where}: non-string arg in {name!r}: {op!r}")
    if name.startswith("$"):
        if name[1:] not in aliases:
            raise CompileError(f"{where}: unknown alias {name}")
        if len(args) != 1:
            raise CompileError(f"{where}: alias write must have 1 value, got {len(args)}")
        return name
    if name.startswith("/"):
        if len(args) != 1:
            raise CompileError(f"{where}: node write must have 1 value: {op!r}")
        return name
    if name.startswith("@"):
        if name not in ALLOWED_AT:
            raise CompileError(f"{where}: unknown op {name!r} (build fails, never skip at runtime)")
        _chk_arity(name, args)
        if name == "@preset":
            if args[0] not in preset_names:
                raise CompileError(f"{where}: @preset target {args[0]!r} missing")
        if name == "@ioctl" and not args[0].startswith("/proc/"):
            raise CompileError(f"{where}: @ioctl device outside /proc: {args[0]!r}")
        if name == "@cpuset":
            for a in args:
                if not __import__("re").fullmatch(r"[0-7](?:-[0-7])?(?:,[0-7](?:-[0-7])?)*", a):
                    raise CompileError(f"{where}: bad cpuset {a!r}")
        return name
    raise CompileError(f"{where}: unrecognised op {name!r} (build fails)")


def collect(profile: dict):
    """Yield (kind, name-fields..., op) and count all ops seen."""
    aliases = profile.get("alias") or {}
    presets = profile.get("presets") or {}
    preset_names = set(presets)
    all_ops: list[tuple[str, list]] = []
    rows: list[list[str]] = []
    values_defs: list[list[str]] = []

    for name, seq in presets.items():
        if not isinstance(seq, list):
            raise CompileError(f"presets.{name}: not a list")
        if name == "latency":
            # In Scene's profile, "latency" is not a callable preset: it is
            # the six path template slots consumed by @values latency ...
            if len(seq) != 6 or any(not (isinstance(x, list) and len(x) == 1 and isinstance(x[0], str) and x[0].startswith("/")) for x in seq):
                raise CompileError("presets.latency: expected 6 node paths")
            for i, x in enumerate(seq):
                values_defs.append(["VALUES", "latency", str(i), x[0]])
                all_ops.append(("VALUES", "latency", x[0], ""))
            continue
        for i, op in enumerate(seq):
            nm = validate_op(op, f"presets.{name}[{i}]", aliases, preset_names)
            all_ops.append(("PRESET", name, nm, *op[1:]))
            rows.append(["PRESET", name, nm, *op[1:]])

    for mode, scopes in (profile.get("schemes") or {}).items():
        for scope, seq in scopes.items():
            for i, op in enumerate(seq):
                nm = validate_op(op, f"schemes.{mode}.{scope}[{i}]", aliases, preset_names)
                all_ops.append(("SCHEME", mode, scope, nm, *op[1:]))
                rows.append(["SCHEME", mode, scope, nm, *op[1:]])

    for i, op in enumerate(profile.get("reset") or []):
        nm = validate_op(op, f"reset[{i}]", aliases, preset_names)
        all_ops.append(("RESET", "-", nm, *op[1:]))
        rows.append(["RESET", "-", nm, *op[1:]])

    # apps/games: keep the per-app rule tables in the same flat file (for the
    # native builtin app-rule lookup), and count their ops for full coverage.
    for group in ("apps", "games"):
        for ai, rec in enumerate(profile.get(group) or []):
            for mg in rec.get("modes") or []:
                for state in ("active", "inactive"):
                    seq = (mg.get("state") or {}).get(state) or []
                    for i, op in enumerate(seq):
                        nm = validate_op(op, f"{group}[{ai}].modes[{mg.get('mode')}].{state}[{i}]", aliases, preset_names)
                        all_ops.append(("APP", str(ai), nm, *op[1:]))
                        rows.append(["APP", str(ai), ",".join(mg.get("mode") or []), state, nm, *op[1:]])
    rows = values_defs + rows
    return rows, all_ops, aliases


def check_cycles(presets: dict):
    """Raise if @preset recursion has a cycle or exceeds depth 4."""
    def walk(name, stack):
        if len(stack) > 4:
            raise CompileError("@preset depth > 4: " + " > ".join(stack + [name]))
        if name in stack:
            raise CompileError("@preset cycle: " + " > ".join(stack + [name]))
        for op in presets.get(name) or []:
            if isinstance(op, list) and op and op[0] == "@preset":
                walk(op[1], stack + [name])
    for n in presets:
        walk(n, [])


def compile_profile(profile: dict) -> tuple[str, dict]:
    rows, all_ops, aliases = collect(profile)
    check_cycles(profile.get("presets") or {})
    counts = Counter(r[0] for r in rows if r[0] in ("PRESET", "SCHEME", "RESET", "APP", "VALUES"))
    opcounts = Counter(
        r[2] if r[0] == "PRESET"
        else (r[3] if r[0] == "SCHEME"
              else (r[2] if r[0] == "RESET"
                    else ("@values-slot" if r[0] == "VALUES" else r[4])))
        for r in rows)
    src = json.dumps(profile, ensure_ascii=False, sort_keys=True).encode()
    digest = hashlib.sha256(src).hexdigest()
    lines = [f"META\tv242-tsv-v1\t{len(rows)}\t{digest}\t{len(profile.get('presets') or {})}"]
    for a, p in aliases.items():
        lines.append(f"ALIAS\t{a}\t{p}")
    lines.extend("\t".join(row) for row in rows)
    stats = {
        "schema": 1,
        "source": "pack/profile.json",
        "source_sha256_sortkeys": digest,
        "rows": len(rows),
        "presets": len(profile.get("presets") or {}),
        "aliases": len(aliases),
        "op_counts": dict(sorted(opcounts.items())),
        "kind_counts": dict(counts),
        "preset_count": len(profile.get("presets") or {}),
    }
    return "\n".join(lines) + "\n", stats


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--profile", default="pack/profile.json")
    ap.add_argument("--out", default="pack/profile.v242.tsv")
    ap.add_argument("--stats", default="pack/profile.v242.stats.json")
    ap.add_argument("--check", action="store_true", help="do not write; fail if out is stale")
    a = ap.parse_args(argv)
    try:
        data = json.loads(Path(a.profile).read_text(encoding="utf-8"))
        text, stats = compile_profile(data)
    except CompileError as e:
        print(f"COMPILE FAILED: {e}", file=sys.stderr)
        return 2
    if a.check:
        try:
            cur = Path(a.out).read_text(encoding="utf-8")
        except FileNotFoundError:
            print("CHECK FAILED: missing " + a.out, file=sys.stderr); return 1
        if cur != text:
            print("CHECK FAILED: " + a.out + " stale; rerun profile-compile.py", file=sys.stderr); return 1
        print("CHECK OK:", a.out, "rows=" + str(stats["rows"]))
        if a.stats:
            Path(a.stats).write_text(json.dumps(stats, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
        return 0
    with open(a.out, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    Path(a.stats).write_text(json.dumps(stats, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(json.dumps(stats, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
