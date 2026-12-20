#!/system/bin/sh
LIVE=/data/adb/hp_scene_n1_live
[ -f "$LIVE/common.sh" ] || exit 0
. "$LIVE/common.sh"

case "$1" in
  powersave|balance|performance|fast|pedestal)
    hp_sync_state_file "$1"
    if [ -d "$SCENE/shared_prefs" ]; then
      pref "$SCENE/shared_prefs/powercfg.xml" string '*' "$1" >/dev/null 2>&1 || :
    fi
    hp_apply_standalone
    ;;
  standby)
    hp_apply_inactive
    ;;
  *)
    hp_apply_standalone
    ;;
esac
