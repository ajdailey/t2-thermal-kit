#!/usr/bin/env bash
# Usage: power-cap.sh apply|restore
# Sets the CPU package power limits (PL1, PL2) through the intel-rapl powercap
# zone and reads them back. Exits 1 when the zone is missing or a limit does
# not hold, 2 on a bad argument.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"

case "${1:-}" in
  apply)   p1=$PL1_W; p2=$PL2_W ;;
  restore) p1=$PL1_RESTORE_W; p2=$PL2_RESTORE_W ;;
  *) echo "usage: $0 apply|restore" >&2; exit 2 ;;
esac
[ -w "$RAPL/constraint_0_power_limit_uw" ] || { echo "no writable intel-rapl:0 powercap zone" >&2; exit 1; }
echo $((p1 * 1000000)) > "$RAPL/constraint_0_power_limit_uw"
echo $((p2 * 1000000)) > "$RAPL/constraint_1_power_limit_uw"
got1=$(( $(cat "$RAPL/constraint_0_power_limit_uw") / 1000000 ))
got2=$(( $(cat "$RAPL/constraint_1_power_limit_uw") / 1000000 ))
echo "CPU power limits now PL1=${got1} W PL2=${got2} W"
if [ "$got1" != "$p1" ] || [ "$got2" != "$p2" ]; then
  echo "power limits did not hold: requested PL1=${p1} W PL2=${p2} W" >&2; exit 1
fi
