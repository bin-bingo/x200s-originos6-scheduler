#!/usr/bin/env python3
"""v2.4.2 WebUI 写操作的最小宿主助手（§6 F4 / §7 F5 / P1-4）。

webapi.sh 只受理白名单 action，不接收路径/命令。本助手只读固定根目录下的
固定文件，复用 tools/v242_rules.py 与 tools/v242_dev.py 的既有校验函数，
以临时文件 + os.replace 做原子写。每条命令只输出一行 JSON。
"""
from __future__ import annotations
import argparse
import base64
import binascii
import json
import os
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
import v242_rules  # noqa: E402
import v242_dev  # noqa: E402

MAX_PAYLOAD = 64 * 1024


def emit(obj, rc=0):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "\n")
    return rc


def _live(args):
    live = getattr(args, "live", None) or os.environ.get("HP_LIVE") or os.environ.get("LIVE")
    if not live:
        raise SystemExit(emit({"ok": False, "error": "缺少 LIVE 根目录", "code": "E_BACKEND"}, 1))
    return Path(live)


def _decode_payload(text):
    """JS btoa() / URL-safe base64 → UTF-8 JSON object。"""
    if not isinstance(text, str) or not text or len(text) > MAX_PAYLOAD:
        raise ValueError("载荷长度无效")
    try:
        raw = base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))
        obj = json.loads(raw.decode("utf-8"))
    except (binascii.Error, UnicodeDecodeError, ValueError) as exc:
        raise ValueError("载荷不是有效 base64 JSON") from exc
    if not isinstance(obj, dict):
        raise ValueError("顶层必须是对象")
    return obj


def _read_json(path):
    with open(path, "r", encoding="utf-8") as fh:
        return json.load(fh)


def _atomic_write(path, obj):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".v242u.", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(obj, fh, ensure_ascii=False, separators=(",", ":"))
            fh.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _args_live(argv):
    p = argparse.ArgumentParser(add_help=False)
    p.add_argument("--live", default=None)
    ns, rest = p.parse_known_args(argv)
    ns.rest = rest
    return ns


def _payload_arg(ns):
    if not ns.rest or len(ns.rest) != 1:
        raise ValueError("缺少单个载荷参数")
    return _decode_payload(ns.rest[0])


def cmd_rules_get(ns):
    live = _live(ns)
    path = live / "config" / "user-rules.json"
    if path.is_file():
        try:
            return emit({"ok": True, "rules": _read_json(path)})
        except Exception as exc:
            return emit({"ok": False, "error": f"旧规则文件无法解析: {exc}", "code": "E_STATE"}, 1)
    return emit({"ok": True, "rules": None})


def cmd_rules_save(ns):
    live = _live(ns)
    data = _payload_arg(ns)
    path = live / "config" / "user-rules.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    old = {"schema": 1, "revision": 0, "rules": []}
    if path.exists():
        try:
            old = _read_json(path)
        except Exception as exc:
            return emit({"ok": False, "error": f"旧规则文件无法解析，已拒绝覆盖: {exc}", "code": "E_STATE"}, 1)
    candidate = dict(data)
    candidate["schema"] = 1
    candidate["revision"] = int(old.get("revision", 0) or 0) + 1
    fd, tmp = tempfile.mkstemp(prefix=".v242u.", suffix=".json", dir=str(path.parent))
    os.close(fd)
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(candidate, fh, ensure_ascii=False, separators=(",", ":"))
        result = v242_rules.validate_file(tmp)
    finally:
        try:
            os.unlink(tmp)
        except OSError:
            pass
    if not result.get("ok"):
        return emit({"ok": False, "error": "规则校验失败，旧规则未改", "code": "E_VALIDATE",
                     "errors": result.get("errors", [])}, 1)
    _atomic_write(path, candidate)
    return emit({"ok": True, "action": "rules-save", "revision": candidate["revision"],
                 "count": len(candidate.get("rules", []))})


def cmd_rules_clear(ns):
    live = _live(ns)
    path = live / "config" / "user-rules.json"
    old = {"revision": 0}
    if path.exists():
        try:
            old = _read_json(path)
        except Exception:
            old = {"revision": 0}
    candidate = {"schema": 1, "revision": int(old.get("revision", 0) or 0) + 1, "rules": []}
    tmp = _write_temp_json(candidate, path.parent)
    try:
        result = v242_rules.validate_file(tmp)
    finally:
        try:
            os.unlink(tmp)
        except OSError:
            pass
    if not result.get("ok"):
        return emit({"ok": False, "error": "清空规则校验失败", "code": "E_VALIDATE",
                     "errors": result.get("errors", [])}, 1)
    _atomic_write(path, candidate)
    return emit({"ok": True, "action": "rules-clear", "revision": candidate["revision"], "count": 0})


def _write_temp_json(obj, directory):
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".v242u.", suffix=".json", dir=str(directory))
    os.close(fd)
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(obj, fh, ensure_ascii=False, separators=(",", ":"))
    return tmp


def _hw(live):
    """Build 允许值表 only from bin/mode-metadata.json (never forks ps)."""
    meta = _read_json(live / "bin" / "mode-metadata.json")
    modes = meta.get("modes", []) if isinstance(meta, dict) else []
    if isinstance(modes, dict):
        modes = list(modes.values())
    khz = [set(), set(), set()]
    gpu = {}
    ddr = set()
    for m in modes:
        for key in ("minKHz", "maxKHz"):
            v = m.get(key)
            if isinstance(v, list):
                for i in range(min(3, len(v))):
                    if isinstance(v[i], int):
                        khz[i].add(v[i])
        if isinstance(m.get("gpuIndex"), int):
            gpu[m["gpuIndex"]] = m.get("gpuMHz")
        if isinstance(m.get("ddrHz"), int):
            ddr.add(m["ddrHz"])
    return {"khz": [sorted(x) for x in khz], "gpuIndexToMHz": gpu,
            "ddr": sorted(ddr), "cpu6Online": True, "cpu7Online": True}


def _dev_doc(live):
    path = live / "config" / "dev-profiles.json"
    if path.exists():
        try:
            return path, _read_json(path)
        except Exception as exc:
            raise ValueError(f"旧开发者档案无法解析: {exc}") from exc
    return path, {"schema": 1, "revision": 0, "profiles": []}


def cmd_dev_profiles(ns):
    live = _live(ns)
    try:
        _, doc = _dev_doc(live)
    except ValueError as exc:
        return emit({"ok": False, "error": str(exc), "code": "E_STATE"}, 1)
    return emit({"ok": True, "doc": doc, "hw": _hw(live)})


def _dev_validate_doc(doc, hw):
    return v242_dev.validate(doc, hw)


def cmd_dev_save(ns):
    live = _live(ns)
    data = _payload_arg(ns)
    try:
        path, doc = _dev_doc(live)
    except ValueError as exc:
        return emit({"ok": False, "error": str(exc), "code": "E_STATE"}, 1)
    prof = data.get("profile") if isinstance(data.get("profile"), dict) else data
    prof = dict(prof)
    if not prof.get("id"):
        return emit({"ok": False, "error": "档案缺少 id", "code": "E_VALIDATE"}, 1)
    ps = list(doc.get("profiles", []))
    found = -1
    for i, p in enumerate(ps):
        if isinstance(p, dict) and p.get("id") == prof["id"]:
            found = i
            break
    if found >= 0:
        ps[found] = prof
    else:
        ps.append(prof)
    newdoc = {"schema": 1, "revision": int(doc.get("revision", 0) or 0) + 1, "profiles": ps}
    errs = _dev_validate_doc(newdoc, _hw(live))
    if errs:
        return emit({"ok": False, "error": "开发者档案校验失败，旧档案未改", "code": "E_VALIDATE",
                     "errors": errs}, 1)
    _atomic_write(path, newdoc)
    return emit({"ok": True, "action": "dev-save", "revision": newdoc["revision"], "id": prof["id"]})


def cmd_dev_trial(ns):
    live = _live(ns)
    data = _payload_arg(ns)
    try:
        _, doc = _dev_doc(live)
    except ValueError as exc:
        return emit({"ok": False, "error": str(exc), "code": "E_STATE"}, 1)
    prof = data.get("profile") if isinstance(data.get("profile"), dict) else data
    prof = dict(prof)
    prof.setdefault("id", "dev-trial-" + str(int(time.time())))
    if not prof.get("id"):
        return emit({"ok": False, "error": "档案缺少 id", "code": "E_VALIDATE"}, 1)
    errs = _dev_validate_doc({"schema": 1, "profiles": [prof]}, _hw(live))
    if errs:
        return emit({"ok": False, "error": "试运行档案校验失败", "code": "E_VALIDATE", "errors": errs}, 1)
    duration = data.get("duration", data.get("seconds", 15))
    try:
        duration = max(1, min(60, int(duration)))
    except Exception:
        duration = 15
    state = {"id": prof["id"], "expires": int(time.time()) + duration,
             "prev": data.get("basedOn", data.get("prev", "balance")), "duration": duration}
    _atomic_write(live / "state" / "dev-trial.json", state)
    _atomic_write(live / "state" / "dev-active", prof["id"])
    return emit({"ok": True, "action": "dev-trial", "id": prof["id"], "duration": duration,
                 "expires": state["expires"]})


def cmd_dev_lock(ns):
    live = _live(ns)
    data = _payload_arg(ns)
    pid = data.get("id")
    if not isinstance(pid, str) or not pid:
        return emit({"ok": False, "error": "缺少档案 id", "code": "E_VALIDATE"}, 1)
    try:
        path, doc = _dev_doc(live)
    except ValueError as exc:
        return emit({"ok": False, "error": str(exc), "code": "E_STATE"}, 1)
    ps = list(doc.get("profiles", []))
    hit = next((i for i, p in enumerate(ps) if isinstance(p, dict) and p.get("id") == pid), None)
    if hit is None:
        return emit({"ok": False, "error": "找不到要锁定的档案", "code": "E_NOTFOUND"}, 1)
    ps[hit] = v242_dev.lock_profile(ps[hit])
    newdoc = {"schema": 1, "revision": int(doc.get("revision", 0) or 0) + 1, "profiles": ps}
    errs = _dev_validate_doc(newdoc, _hw(live))
    if errs:
        return emit({"ok": False, "error": "锁定档案校验失败", "code": "E_VALIDATE", "errors": errs}, 1)
    _atomic_write(path, newdoc)
    return emit({"ok": True, "action": "dev-lock", "id": pid, "revision": newdoc["revision"],
                 "valueHash": ps[hit].get("valueHash")})


def cmd_dev_restore(ns):
    live = _live(ns)
    path = live / "config" / "dev-profiles.json"
    doc = {"schema": 1, "revision": 0, "profiles": []}
    _atomic_write(path, doc)
    for name in ("dev-trial.json", "dev-active"):
        try:
            (live / "state" / name).unlink()
        except FileNotFoundError:
            pass
    return emit({"ok": True, "action": "dev-restore"})


def cmd_compat_notice(ns):
    live = _live(ns)
    path = live / "state" / "compat-notice.json"
    if path.is_file():
        try:
            return emit({"ok": True, "present": True, "notice": _read_json(path)})
        except Exception:
            return emit({"ok": True, "present": True, "notice": None})
    return emit({"ok": True, "present": False, "notice": None})


def main(argv):
    ns = _args_live(argv)
    if not ns.rest:
        return emit({"ok": False, "error": "缺少命令", "code": "E_USAGE"}, 2)
    cmd, rest = ns.rest[0], ns.rest[1:]
    ns.rest = rest
    table = {
        "rules-get": cmd_rules_get,
        "rules-save": cmd_rules_save,
        "rules-clear": cmd_rules_clear,
        "dev-profiles": cmd_dev_profiles,
        "dev-save": cmd_dev_save,
        "dev-trial": cmd_dev_trial,
        "dev-lock": cmd_dev_lock,
        "dev-restore": cmd_dev_restore,
        "compat-notice": cmd_compat_notice,
    }
    fn = table.get(cmd)
    if fn is None:
        return emit({"ok": False, "error": "未知命令", "code": "E_USAGE"}, 2)
    try:
        return fn(ns)
    except ValueError as exc:
        return emit({"ok": False, "error": str(exc), "code": "E_VALIDATE"}, 1)
    except Exception as exc:
        return emit({"ok": False, "error": f"内部错误: {exc}", "code": "E_INTERNAL"}, 1)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
