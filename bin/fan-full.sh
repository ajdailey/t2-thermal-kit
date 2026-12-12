#!/usr/bin/env bash
# Usage: fan-full.sh apply|restore
# apply: every fan in manual mode at FAN_RPM ("max" uses each fan's fanN_max),
# clamped to [fanN_min, fanN_max]: the driver passes any value to the SMC.
# restore: every fan back to firmware control.
# apply needs an applesmc driver with T2 support and waits up to FAN_WAIT_S for
# it. restore without the driver exits 0: the firmware already controls the fans.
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
else
  D=$(wait_fan_dir)
fi
for n in $(fan_names "$D"); do
  if [ "$1" = apply ]; then
    lo=$(cat "$D/${n}_min"); hi=$(cat "$D/${n}_max"); rpm=$FAN_RPM
    [ "$rpm" = max ] && rpm=$hi
    if [ "$rpm" -gt "$hi" ]; then echo "$n: FAN_RPM $rpm above fan maximum, using $hi"; rpm=$hi; fi
    if [ "$rpm" -lt "$lo" ]; then echo "$n: FAN_RPM $rpm below fan minimum, using $lo"; rpm=$lo; fi
    echo 1 > "$D/${n}_manual"
    echo "$rpm" > "$D/${n}_output"
    echo "$n: manual, target $(cat "$D/${n}_output") RPM"
  else
    echo 0 > "$D/${n}_manual"
    echo "$n: firmware control"
  fi
done
