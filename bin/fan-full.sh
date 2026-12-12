#!/usr/bin/env bash
# Usage: fan-full.sh apply|restore
# apply: every fan under manual control at FAN_RPM ("max" uses each fan's
# fanN_max), clamped to [fanN_min, fanN_max]. Needs a fan driver and waits up to
# FAN_WAIT_S for it; on macsmc_hwmon it also needs fan_control=Y.
# restore: every fan back to firmware control. Exits 0 without a driver or with
# macsmc_hwmon fan_control off: no fan can then be under manual control.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"

case "${1:-}" in
  apply|restore) ;;
  *) echo "usage: $0 apply|restore" >&2; exit 2 ;;
esac
if [ "$1" = apply ] && [ "$FAN_RPM" != max ] && ! [[ $FAN_RPM =~ ^[0-9]+$ ]]; then
  echo "FAN_RPM must be max or a whole number of RPM, got '$FAN_RPM'" >&2; exit 1
fi
if [ "$1" = restore ]; then
  D=$(fan_dir) || { echo "no Apple SMC fan control; fans are under firmware control"; exit 0; }
  fan_writable "$D" 2>/dev/null || { echo "macsmc_hwmon fan_control is off; nothing to restore"; exit 0; }
else
  D=$(wait_fan_dir)
  fan_writable "$D" || exit 1
fi
for n in $(fan_names "$D"); do
  if [ "$1" = apply ]; then
    lo=$(cat "$D/${n}_min"); hi=$(cat "$D/${n}_max"); rpm=$FAN_RPM
    [ "$rpm" = max ] && rpm=$hi
    if [ "$rpm" -gt "$hi" ]; then echo "$n: FAN_RPM $rpm above fan maximum, using $hi"; rpm=$hi; fi
    if [ "$rpm" -lt "$lo" ]; then echo "$n: FAN_RPM $rpm below fan minimum, using $lo"; rpm=$lo; fi
    fan_set "$D" "$n" "$rpm"
    echo "$n: manual, target $(cat "$(fan_target_file "$D" "$n")") RPM"
  else
    fan_release "$D" "$n"
    echo "$n: firmware control"
  fi
done
