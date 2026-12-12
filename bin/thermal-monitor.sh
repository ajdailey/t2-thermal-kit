#!/usr/bin/env bash
# Usage: thermal-monitor.sh
# Appends one line to LOG every LOG_INTERVAL seconds: load, PL1, average package
# power since the previous line, package and per-core throttle counters, CPU
# package temperature and fan1 speed. A field without its sysfs source logs "-".
set -uo pipefail
# shellcheck source=SCRIPTDIR/../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"

CPU=$SYS/devices/system/cpu
rd() { cat "$1" 2>/dev/null || echo -; }

# One CPU per physical core: hyper-threads share the core's throttle counter.
CORES=$(for c in "$CPU"/cpu[0-9]*; do
  [ -r "$c/topology/thread_siblings_list" ] || continue
  first=$(cut -d, -f1 "$c/topology/thread_siblings_list" | cut -d- -f1)
  [ "$first" = "${c##*cpu}" ] && echo "${c##*cpu}"
done | sort -n)

pe=$(rd "$RAPL/energy_uj"); pt=$(date +%s); max=$(rd "$RAPL/max_energy_range_uj")
while :; do
  sleep "$LOG_INTERVAL"
  e=$(rd "$RAPL/energy_uj"); t=$(date +%s); w=-
  if [[ $e$pe$max =~ ^[0-9]+$ ]]; then
    de=$((e - pe)); [ "$de" -lt 0 ] && de=$((de + max))
    dt=$((t - pt)); [ "$dt" -lt 1 ] && dt=1
    w=$((de / dt / 1000000))
  fi
  pe=$e; pt=$t
  pl1=$(rd "$RAPL/constraint_0_power_limit_uw"); [[ $pl1 =~ ^[0-9]+$ ]] && pl1="$((pl1 / 1000000))W"
  temp=-; f=$(pkg_temp_file) && v=$(rd "$f") && [[ $v =~ ^[0-9]+$ ]] && temp="+$((v / 1000)).0°C"
  fan=-; d=$(fan_dir) && fan=$(rd "$d/fan1_input")
  cores=$(for c in $CORES; do rd "$CPU/cpu$c/thermal_throttle/core_throttle_count"; done | tr '\n' ' ')
  echo "$(date '+%F %T') load=$(cut -d' ' -f1 /proc/loadavg) PL1=$pl1 avgW=$w" \
    "pkg=$(rd "$CPU/cpu0/thermal_throttle/package_throttle_count")" \
    "pkg_ms=$(rd "$CPU/cpu0/thermal_throttle/package_throttle_total_time_ms")" \
    "cores=[$cores] temp=$temp fan=$fan" >> "$LOG"
done
