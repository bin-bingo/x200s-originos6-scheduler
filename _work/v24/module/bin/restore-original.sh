#!/system/bin/sh
LIVE=/data/adb/hp_scene_n1_live
BACKUP=/data/adb/hp_scene_n1_backups/original-scene.tar.gz
[ -s "$BACKUP" ] || { echo 'Original Scene backup missing'; exit 2; }
[ -f "$LIVE/common.sh" ] || exit 3
. "$LIVE/common.sh"
touch "$STATE/stopping"
scene_stop || exit 4
for tick in 1 2 3 4 5 6 7 8; do
  owner=$(cat "$STATE/supervisor.pid" 2>/dev/null)
  owned_pid "$owner" "$LIVE/bin/controller.sh" || break
  sleep 1
done
owner=$(cat "$STATE/supervisor.pid" 2>/dev/null)
if owned_pid "$owner" "$LIVE/bin/controller.sh"; then echo 'Controller still stopping'; exit 5; fi
release_live || { echo 'Hardware/thread restore incomplete; backup preserved'; exit 6; }
restore_scene_backup || exit 7
restorecon -R "$SCENE/files" "$SCENE/shared_prefs" >/dev/null 2>&1 || :
touch /data/adb/modules/hp_scene_n1_ps/disable
echo 'Original Scene files, preferences and saved hardware state restored. Open Scene to resume original HP.'
