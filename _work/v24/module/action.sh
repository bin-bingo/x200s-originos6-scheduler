#!/system/bin/sh
# Serialize reapply through the existing supervisor and print live status.
LIVE=/data/adb/hp_scene_n1_live
STATE=$LIVE/state
echo "=========================================="
echo "天玑9400+ X200s OriginOS 6 调度 v2.4.1"
echo "（二改） 小目丁衤当，原作：梨花雨"
echo "二改作者酷安：https://www.coolapk.com/u/4225416；原作酷安：https://www.coolapk.com/u/25413250"
echo "=========================================="
if [ ! -d "$STATE" ]; then
  echo "[提示] 调度运行目录尚未初始化，请确认已开启 Root 并等待开机完成。"
  exit 1
fi
if [ -r "$STATE/supervisor.pid" ] && kill -0 "$(cat "$STATE/supervisor.pid" 2>/dev/null)" 2>/dev/null; then
  touch "$STATE/reapply.request"
  echo "[操作] 已触发重新应用调度策略 (reapply.request)..."
  sleep 1
else
  echo "[提示] 守护进程未运行；请在 KernelSU/APatch 管理器确认模块已启用且临时 Root 在线。"
fi
echo "[状态] 当前阶段: $(cat "$STATE/phase" 2>/dev/null || echo unknown)"
echo "[模式] 当前线程模式: $(cat "$STATE/thread-mode" 2>/dev/null || echo unknown)"
echo "[前台] $(head -n 1 "$STATE/foreground.package" 2>/dev/null || echo unknown)"
echo "[相机] $(cat "$STATE/camera.active" 2>/dev/null || echo inactive)"
echo "[相机约束] $(cat "$STATE/camera.constrained" 2>/dev/null || echo none)"
echo "[功耗记录] $(cat "$STATE/power-recorder.pid" 2>/dev/null || echo stopped)"
echo "[在线核心] $(cat /sys/devices/system/cpu/online 2>/dev/null || echo NA)"
for p in 0 4 7; do
  if [ -r "/sys/devices/system/cpu/cpufreq/policy$p/scaling_max_freq" ]; then
    echo "[CPU policy$p] max=$(cat /sys/devices/system/cpu/cpufreq/policy$p/scaling_max_freq) cur=$(cat /sys/devices/system/cpu/cpufreq/policy$p/scaling_cur_freq 2>/dev/null)"
  fi
done
echo "[DDR] min=$(cat /sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq 2>/dev/null || echo NA) cur=$(cat /sys/class/devfreq/mtk-dvfsrc-devfreq/cur_freq 2>/dev/null || echo NA)"
echo "完成。如需完整面板请在管理器点击「打开」进入 WebUI。"
