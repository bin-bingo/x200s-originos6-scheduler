#!/usr/bin/env python3
"""v2.4.2 — 决策选择 + decision.json 全快照构造（§3.1 / §13.2 / §6）。

priority: 相机租约 > 用户规则 > 内置 app/game 规则 > 全局档
effective = min(desired, ceiling) in powersave<balance<performance<fast<pedestal order.
"""
from __future__ import annotations
import json, time
from pathlib import Path
from v242_rules import lookup

MODES = ["powersave", "balance", "performance", "fast", "pedestal"]
CEILING_FOR_LEVEL = {0: "pedestal", 1: "performance", 2: "balance", 3: "powersave"}


def rank(m): return MODES.index(m)
def capped(desired, ceiling): return desired if rank(desired) <= rank(ceiling) else ceiling


def select(global_mode="balance", fg_pkg="", fg_activity="", screen_on=True,
           camera_active=False, camera_base="balance", rules_doc=None):
    """Returns a Selection dict per §3.1."""
    if not screen_on:
        return dict(desired_mode=global_mode, scope="inactive", source="global", rule_id=None)
    if camera_active:
        # camera:boost 是临时 desired；governor 判定 level>=2 时取消
        return dict(desired_mode="camera_boost", scope="camera", source="camera", rule_id=None,
                    camera_base=camera_base)
    if rules_doc:
        hit = lookup(rules_doc, fg_pkg, fg_activity or "")
        if hit.get("matched"):
            return dict(desired_mode=hit["mode"], scope="app", source="rule:" + str(hit["rule_id"]), rule_id=hit["rule_id"])
    # 内置 app/game 规则以一个简单判定为准（完整表由 profile.json apps/games 提供）
    if fg_pkg:
        return dict(desired_mode=global_mode, scope="app", source="app", rule_id=None)
    return dict(desired_mode=global_mode, scope="app", source="global", rule_id=None)


def build_decision(seq, ts, selection, level=0, before=None, backend="native", apply_ok=True,
                   charging=False, screen=True, fg_pkg="", fg_activity=""):
    ceiling = CEILING_FOR_LEVEL.get(level, "powersave")
    desired = selection.get("desired_mode", "balance")
    eff = capped(desired if desired in MODES else before or "balance", ceiling)
    return {
        "schema": 1, "seq": seq, "ts": ts, "screen": bool(screen), "charging": bool(charging),
        "fg": {"pkg": fg_pkg, "activity": fg_activity, "src": selection.get("source", "global")},
        "desired": {"mode": desired, "scope": selection.get("scope", "app"),
                    "source": selection.get("source", "global"), "rule_id": selection.get("rule_id")},
        "governor": {"level": level, "ceiling": ceiling, "desired_before": before or desired, "effective": eff},
        "backend": backend, "apply": {"ok": bool(apply_ok)},
    }
