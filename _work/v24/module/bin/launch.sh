#!/system/bin/sh
PATH=/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/system/bin:/system/xbin:$PATH
SOURCE=$1
LIVE=/data/adb/hp_scene_n1_live
BACKUP=/data/adb/hp_scene_n1_backups
if [ -z "$SOURCE" ] || [ ! -d "$SOURCE" ]; then
  echo "ERR[2]: Invalid module directory: $SOURCE"
  exit 2
fi
if [ "$(sed -n 's/^id=//p' "$SOURCE/module.prop" 2>/dev/null)" != hp_scene_n1_ps ]; then
  echo "ERR[2]: Unexpected module id in $SOURCE/module.prop"
  exit 2
fi
[ -r "$SOURCE/payload.sha256" ] || { echo "ERR[3]: Missing payload.sha256"; exit 3; }
(cd "$SOURCE" && sha256sum -c payload.sha256 >/dev/null 2>&1) || { echo "ERR[4]: payload SHA256 check failed"; exit 4; }
DEPLOY_LOCK=/data/adb/hp_scene_n1_deploy.lock
DEPLOY_GATE="$DEPLOY_LOCK.gate"
deploy_lock() {
  dl_n=0
  while [ "$dl_n" -lt 300 ]; do
    dl_n=$((dl_n + 1))
    if mkdir "$DEPLOY_GATE" 2>/dev/null; then
      echo $$ > "$DEPLOY_GATE/pid" 2>/dev/null || :
      dl_owner=$(cat "$DEPLOY_LOCK/pid" 2>/dev/null | head -n 1 | tr -cd '0-9')
      if [ -n "$dl_owner" ] && kill -0 "$dl_owner" 2>/dev/null; then
        rm -f "$DEPLOY_GATE/pid" 2>/dev/null || :; rmdir "$DEPLOY_GATE" 2>/dev/null || :
      else
        if [ -e "$DEPLOY_LOCK" ]; then
          dl_stale="$DEPLOY_LOCK.stale.$$.$dl_n"
          mv "$DEPLOY_LOCK" "$dl_stale" 2>/dev/null && rm -rf "$dl_stale" 2>/dev/null || :
        fi
        if mkdir "$DEPLOY_LOCK" 2>/dev/null; then
          echo $$ > "$DEPLOY_LOCK/pid" 2>/dev/null || :
          chmod 700 "$DEPLOY_LOCK" 2>/dev/null || :
          rm -f "$DEPLOY_GATE/pid" 2>/dev/null || :; rmdir "$DEPLOY_GATE" 2>/dev/null || :
          return 0
        fi
        rm -f "$DEPLOY_GATE/pid" 2>/dev/null || :; rmdir "$DEPLOY_GATE" 2>/dev/null || :
      fi
    else
      dl_owner=$(cat "$DEPLOY_GATE/pid" 2>/dev/null | head -n 1 | tr -cd '0-9')
      if [ -n "$dl_owner" ] && ! kill -0 "$dl_owner" 2>/dev/null; then
        dl_stale="$DEPLOY_LOCK.gate.stale.$$.$dl_n"
        mv "$DEPLOY_GATE" "$dl_stale" 2>/dev/null && rm -rf "$dl_stale" 2>/dev/null || :
      elif [ -z "$dl_owner" ]; then
        dl_now=$(date +%s 2>/dev/null || echo 0)
        dl_mtime=$(stat -c %Y "$DEPLOY_GATE" 2>/dev/null || echo 0)
        case "$dl_now:$dl_mtime" in *[!0-9:]*) dl_now=0; dl_mtime=0 ;; esac
        if [ "$dl_now" -gt 0 ] && [ $((dl_now - dl_mtime)) -ge 2 ]; then
          dl_stale="$DEPLOY_LOCK.gate.stale.$$.$dl_n"
          mv "$DEPLOY_GATE" "$dl_stale" 2>/dev/null && rm -rf "$dl_stale" 2>/dev/null || :
        fi
      fi
    fi
    sleep 0.05 2>/dev/null || sleep 1
  done
  return 1
}
deploy_lock || { echo "ERR[5]: Cannot acquire deploy lock"; exit 5; }
deploy_unlock() {
  rm -f "$DEPLOY_LOCK/pid" 2>/dev/null || :; rmdir "$DEPLOY_LOCK" 2>/dev/null || :
  rm -f "$DEPLOY_GATE/pid" 2>/dev/null || :; rmdir "$DEPLOY_GATE" 2>/dev/null || :
  rm -f "${DEPLOY_LOCK}.gate.stale.$$".* 2>/dev/null || :
}
trap deploy_unlock EXIT
mkdir -p "$LIVE/state" "$BACKUP" || { echo "ERR[5]: Cannot create $LIVE"; exit 5; }
chmod 700 "$LIVE" "$LIVE/state" "$BACKUP" 2>/dev/null || :
if [ -r "$LIVE/state/supervisor.pid" ]; then
  read owner < "$LIVE/state/supervisor.pid"
  case "$owner" in ''|*[!0-9]*) owner=0 ;; esac
  if [ "$owner" -gt 1 ] && tr '\000' '\n' < "/proc/$owner/cmdline" 2>/dev/null | grep -qxF "$LIVE/bin/controller.sh"; then
    echo upgrade > "$LIVE/state/stop-reason" 2>/dev/null || :
    touch "$LIVE/state/stopping"
    for tick in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$owner" 2>/dev/null || break; sleep 1; done
    if kill -0 "$owner" 2>/dev/null; then echo 'ERR[6]: Existing controller did not stop'; exit 6; fi
  fi
fi
rm -f "$LIVE/state/stop-reason" 2>/dev/null || :
if [ ! -s "$BACKUP/original-scene.tar.gz" ]; then
  tar_targets=""
  [ -d /data/user/0/com.omarea.vtools/files ] && tar_targets="$tar_targets data/user/0/com.omarea.vtools/files"
  [ -d /data/user/0/com.omarea.vtools/shared_prefs ] && tar_targets="$tar_targets data/user/0/com.omarea.vtools/shared_prefs"
  if [ -n "$tar_targets" ]; then
    tar -czf "$BACKUP/original-scene.tar.gz.next" -C / $tar_targets 2>/dev/null || {
      rm -f "$BACKUP/original-scene.tar.gz.next"
      echo "WARN: Scene backup skipped (tar failed); continuing in compatible mode"
    }
    if [ -s "$BACKUP/original-scene.tar.gz.next" ]; then
      chmod 600 "$BACKUP/original-scene.tar.gz.next" 2>/dev/null || :
      mv "$BACKUP/original-scene.tar.gz.next" "$BACKUP/original-scene.tar.gz" || { echo "ERR[7]: Cannot save Scene backup"; exit 7; }
    fi
  else
    echo "INFO: Scene data dir not found yet; skipping backup (standalone mode ready)"
  fi
fi
previous_version=""
[ ! -r "$LIVE/state/applied" ] || read _boot previous_version < "$LIVE/state/applied"
previous_version=${previous_version:-v2.3}
while read sum relative; do
  case "$relative" in ''|/*|*..*) echo "ERR[8]: Bad payload path $relative"; exit 8 ;; esac
  case "$relative" in config/*) echo "INFO: user configuration is not part of the immutable payload: $relative"; continue ;; esac
  mkdir -p "$LIVE/$(dirname "$relative")" || { echo "ERR[8]: mkdir failed for $relative"; exit 8; }
  cp "$SOURCE/$relative" "$LIVE/$relative.next" && mv "$LIVE/$relative.next" "$LIVE/$relative" || { echo "ERR[8]: copy failed for $relative"; exit 8; }
done < "$SOURCE/payload.sha256"
cp "$SOURCE/payload.sha256" "$LIVE/payload.sha256" || { echo "ERR[8]: copy failed for payload.sha256"; exit 8; }
(cd "$LIVE" && sha256sum -c payload.sha256 >/dev/null 2>&1) || { echo "ERR[9]: Runtime SHA256 check failed"; exit 9; }
chmod 700 "$LIVE/bin/hp-affinity" "$LIVE/bin/hp-eas" 2>/dev/null || :
# v2.3/v2.4 -> v2.4.1 and repeated v2.4.1 installs: clear transient camera/guard/seed
# arbitration only. Scene XML, per-app choices, original backup and recorder
# data/request are intentionally preserved.
rm -f "$LIVE/state/stopping" "$LIVE/state/supervisor.pid" "$LIVE/state/install.error" "$LIVE/state/install.success" "$LIVE/state/install.worker.ready" "$LIVE/state/last-core-mode"
rm -rf "$LIVE/state/config.lock" "$LIVE/state/webapi.lock" 2>/dev/null || :
rm -f "$LIVE/state/ps.fast.signature" "$LIVE/state/thread-mode" "$LIVE/state/bootstrap-mode" "$LIVE/state/bridge-active" "$LIVE/state/camera.lease" "$LIVE/state/camera.active" "$LIVE/state/camera.package" "$LIVE/state/camera.base-mode" "$LIVE/state/camera.eas-applied" "$LIVE/state/camera.repair-limit" "$LIVE/state/camera.constrained" "$LIVE/state/camera.ordinary-since" "$LIVE/state/camera.arbitrating" "$LIVE/state/camera.enter" "$LIVE/state/guard.active" "$LIVE/state/profile-effective" "$LIVE/state/guard.constraints" 2>/dev/null || :
rmdir "$LIVE/state/supervisor.lock" 2>/dev/null || :
touch "$LIVE/state/reapply.request"
 printf 'previous=%s current=v2.4.2 forced_reapply=1\n' "$previous_version" > "$LIVE/state/upgrade.migration" 2>/dev/null || :
# v2.4.2 §3.4 first-boot migration record (idempotent, never fails install)
if [ -f "$LIVE/bin/v242/migrate.sh" ]; then /system/bin/sh "$LIVE/bin/v242/migrate.sh" once >/dev/null 2>&1 || :; fi
# §13.5 hwcap probe at install/start when missing; OTA fingerprint change disables gov+native.
if [ ! -f "$LIVE/state/hwcap.json" ] && command -v python3 >/dev/null 2>&1 && [ -f "$LIVE/tools/v242_selfcheck.py" ]; then
 V242_BUILD_FINGERPRINT="$(getprop ro.build.fingerprint 2>/dev/null)" python3 "$LIVE/tools/v242_selfcheck.py" --state-dir "$LIVE/state" >/dev/null 2>&1 || :
fi
if [ -f "$LIVE/state/hwcap.json" ]; then
 curfp="$(getprop ro.build.fingerprint 2>/dev/null)"; oldfp=$(sed -n 's/.*"fingerprint"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$LIVE/state/hwcap.json" 2>/dev/null | head -n1)
 if [ -n "$oldfp" ] && [ -n "$curfp" ] && [ "$oldfp" != "$curfp" ] && ! grep -q '"accepted"[[:space:]]*:[[:space:]]*true' "$LIVE/state/hwcap.json" 2>/dev/null; then
  sed -i 's/^GOV_ENABLE=.*/GOV_ENABLE=0/' "$LIVE/config/v242.conf" 2>/dev/null || true
  sed -i 's/^BACKEND=.*/BACKEND=scene/' "$LIVE/config/v242.conf" 2>/dev/null || true
  echo "$(date '+%F %T') hwcap fingerprint changed: $oldfp -> $curfp; GOV_ENABLE=0 BACKEND=scene" >> "$LIVE/state/migration.log"
 fi
fi
echo 'Runtime payload SHA256 verified'
deploy_unlock
trap - EXIT
[ -s "$LIVE/state/app-labels.os.cache" ] || /system/bin/sh "$LIVE/bin/app-config.sh" labels >/dev/null 2>&1 &
if [ "${2:-start}" = prepare ]; then
  rm -f /data/powercfg.json /data/powercfg.sh
  exit 0
fi
# §13.4 launch watchdog (heartbeat >15s or pid dead → restart up to twice → safe mode)
if [ -f "$LIVE/bin/v242/watchdog.sh" ]; then ( /system/bin/sh "$LIVE/bin/v242/watchdog.sh" >/dev/null 2>&1 & ) || :; fi
exec /system/bin/sh "$LIVE/bin/controller.sh" start
