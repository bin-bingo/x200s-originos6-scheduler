#!/usr/bin/env python3
"""v2.4.2 §13.5 selfcheck / hwcap —— 枚举 thermal zone 并写 state/hwcap.json。

用法: v242_selfcheck.py --sysroot <mock root> --state-dir <dir> [--accept]
真机 sysroot 默认 /；输出只读 /sys 不写任何节点。
required 缺失 → hwcap.ok=false（调用方/governor 强制 GOV_ENABLE=0、backend 回退）。
"""
import argparse, glob, json, os, time
from pathlib import Path


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sysroot", default="/")
    ap.add_argument("--state-dir", default="state")
    ap.add_argument("--accept", action="store_true")
    a = ap.parse_args()
    sr = Path(a.sysroot)
    zones = []
    for z in sorted((sr / "sys/class/thermal").glob("thermal_zone*")):
        try: typ = (z / "type").read_text().strip()
        except Exception: continue
        if ("soc" in typ.lower()) or ("cpu" in typ.lower()) or ("batt" in typ.lower()):
            zones.append({"index": z.name.replace("thermal_zone", ""), "type": typ})
    soc = [z for z in zones if "soc" in z["type"].lower() or "cpu" in z["type"].lower()]
    batt = [z for z in zones if "batt" in z["type"].lower()]
    clusters = [p for p in ("policy0", "policy4", "policy7") if (sr / "sys/devices/system/cpu/cpufreq" / p).exists()]
    gpu = (sr / "sys/kernel/ged/hal/custom_upbound_gpu_freq").exists()
    ddr = (sr / "sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq").exists()
    ok = bool(soc and batt and len(clusters) == 3)
    out = {"schema": 1, "device": os.environ.get("V242_DEVICE", "unknown"),
           "fingerprint": os.environ.get("V242_BUILD_FINGERPRINT", "unknown"),
           "ok": ok, "zones": zones, "soc_zones": [z["index"] for z in soc],
           "batt_zones": [z["index"] for z in batt], "cluster_count": len(clusters),
           "gpu_path": "/sys/kernel/ged/hal/custom_upbound_gpu_freq" if gpu else "",
           "ddr_path": "/sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq" if ddr else "",
           "probed_at": int(time.time()), "accepted": a.accept}
    sd = Path(a.state_dir); sd.mkdir(parents=True, exist_ok=True)
    (sd / "hwcap.json").write_text(json.dumps(out, ensure_ascii=False) + "\n")
    print(json.dumps(out, ensure_ascii=False)); return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
