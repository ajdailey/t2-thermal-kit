#!/usr/bin/env bash
# Runs every test against a fake sysfs tree in a temporary directory. Needs no
# root, no Apple hardware and no running systemd: install.sh runs in --dry-run
# with a stub systemctl.
#
#   tests/run.sh
set -uo pipefail
REPO=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
TMP=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$TMP"' EXIT
# Results go to a file: the step() tests run in a subshell.
RESULTS=$TMP/results
ok()   { echo PASS >> "$RESULTS"; echo "[PASS] $1"; }
bad()  { echo FAIL >> "$RESULTS"; echo "[FAIL] $1"; }
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }
has()  { if grep -qF -- "$3" <<<"$2"; then ok "$1"; else bad "$1: no '$3' in output:"; awk '{print "    " $0}' <<<"$2"; fi; }
hasnt() { if grep -qF -- "$3" <<<"$2"; then bad "$1: unexpected '$3' in output"; else ok "$1"; fi; }
# Waits up to 5 s for file $1 to read $2.
wait_for() { local i; for i in $(seq 50); do [ "$(cat "$1" 2>/dev/null)" = "$2" ] && return 0; sleep 0.1; done; return 1; }

# Fake sysfs under $1: RAPL zone, two fans, coretemp, two cores with two threads each.
mksys() {
  local r=$1/sys z f c
  z=$r/class/powercap/intel-rapl:0; mkdir -p "$z"
  echo 100000000 > "$z/constraint_0_power_limit_uw"; echo 125000000 > "$z/constraint_1_power_limit_uw"
  echo 1000000000 > "$z/energy_uj"; echo 262143328850 > "$z/max_energy_range_uj"
  f=$r/bus/acpi/devices/APP0001:00; mkdir -p "$f"
  echo 1700 > "$f/fan1_min"; echo 4400 > "$f/fan1_max"; echo 1800 > "$f/fan1_input"; echo 1700 > "$f/fan1_output"; echo 0 > "$f/fan1_manual"
  echo 1000 > "$f/fan2_min"; echo 5000 > "$f/fan2_max"; echo 1100 > "$f/fan2_input"; echo 1000 > "$f/fan2_output"; echo 0 > "$f/fan2_manual"
  # The kit never writes fanN_min (the SMC minimum): Macmini8,1 rejects the
  # write with EIO and other models are unverified. min_untouched checks this date.
  touch -d 2000-01-01 "$f"/fan*_min
  mkdir -p "$r/class/hwmon/hwmon0" "$r/class/hwmon/hwmon3"
  echo acpitz > "$r/class/hwmon/hwmon0/name"; echo 99000 > "$r/class/hwmon/hwmon0/temp1_input"
  echo coretemp > "$r/class/hwmon/hwmon3/name"
  echo "Core 0" > "$r/class/hwmon/hwmon3/temp1_label"; echo 30000 > "$r/class/hwmon/hwmon3/temp1_input"
  echo "Package id 0" > "$r/class/hwmon/hwmon3/temp2_label"; echo 55000 > "$r/class/hwmon/hwmon3/temp2_input"
  for c in 0 1 2 3; do
    mkdir -p "$r/devices/system/cpu/cpu$c/topology" "$r/devices/system/cpu/cpu$c/thermal_throttle"
    echo "$((c % 2)),$((c % 2 + 2))" > "$r/devices/system/cpu/cpu$c/topology/thread_siblings_list"
    echo "$((c + 10))" > "$r/devices/system/cpu/cpu$c/thermal_throttle/core_throttle_count"
  done
  echo 7 > "$r/devices/system/cpu/cpu0/thermal_throttle/package_throttle_count"
  echo 1234 > "$r/devices/system/cpu/cpu0/thermal_throttle/package_throttle_total_time_ms"
}

# Fails when anything wrote a fanN_min since mksys.
min_untouched() {
  local m d=ok
  for m in "$F"/fan*_min; do [ "$(date -r "$m" +%F)" = 2000-01-01 ] || d="$m written"; done
  eq "$1: fanN_min never written" "$d" ok
}

# Fresh tree in $R; settings from the shipped file with $@ appended.
setup() {
  R=$TMP/$1; shift; rm -rf "$R"; mkdir -p "$R"; mksys "$R"
  F=$R/sys/bus/acpi/devices/APP0001:00
  RAPL=$R/sys/class/powercap/intel-rapl:0
  { cat "$REPO/t2-thermal-kit.conf"; printf '%s\n' "FAN_WAIT_S=0" "$@"; } > "$R/conf"
  export T2TK_SYSFS=$R T2TK_CONF=$R/conf
}

# setup, with macsmc_hwmon (Linux 7.3 and later) in place of applesmc and its
# fan_control parameter reading $1. hwmon1 is another driver's fan; discovery
# skips it.
setup_macsmc() {
  local fc=$1 h; shift
  setup "$@"; rm -rf "$F"
  h=$R/sys/class/hwmon; F=$h/hwmon5
  mkdir -p "$F" "$h/hwmon1" "$R/sys/module/macsmc_hwmon/parameters"
  echo macsmc_hwmon > "$F/name"
  echo 1700 > "$F/fan1_min"; echo 4400 > "$F/fan1_max"; echo 1800 > "$F/fan1_input"; echo 1800 > "$F/fan1_target"; echo Main > "$F/fan1_label"
  echo 1000 > "$F/fan2_min"; echo 5000 > "$F/fan2_max"; echo 1100 > "$F/fan2_input"; echo 1100 > "$F/fan2_target"; echo Aux > "$F/fan2_label"
  touch -d 2000-01-01 "$F"/fan*_min
  echo nct6775 > "$h/hwmon1/name"; echo 0 > "$h/hwmon1/fan1_target"
  echo "$fc" > "$R/sys/module/macsmc_hwmon/parameters/fan_control"
}

echo "== power-cap.sh"
setup cap
out=$("$REPO/bin/power-cap.sh" apply 2>&1); eq "apply rc" $? 0
eq "apply PL1" "$(cat "$RAPL/constraint_0_power_limit_uw")" 65000000
eq "apply PL2" "$(cat "$RAPL/constraint_1_power_limit_uw")" 65000000
has "apply reports limits" "$out" "PL1=65 W PL2=65 W"
"$REPO/bin/power-cap.sh" restore >/dev/null; eq "restore rc" $? 0
eq "restore PL1" "$(cat "$RAPL/constraint_0_power_limit_uw")" 100000000
eq "restore PL2" "$(cat "$RAPL/constraint_1_power_limit_uw")" 125000000
"$REPO/bin/power-cap.sh" bogus 2>/dev/null; eq "bad argument rc" $? 2
rm -rf "$RAPL"; "$REPO/bin/power-cap.sh" apply 2>/dev/null; eq "no RAPL zone rc" $? 1

echo "== fan-full.sh"
setup full
out=$("$REPO/bin/fan-full.sh" apply); eq "apply rc" $? 0
eq "apply fan1 manual" "$(cat "$F/fan1_manual")" 1
eq "apply fan1 at max" "$(cat "$F/fan1_output")" 4400
eq "apply fan2 at max" "$(cat "$F/fan2_output")" 5000
"$REPO/bin/fan-full.sh" restore >/dev/null; eq "restore rc" $? 0
eq "restore fan1" "$(cat "$F/fan1_manual")" 0
eq "restore fan2" "$(cat "$F/fan2_manual")" 0
setup full-rpm FAN_RPM=3000
"$REPO/bin/fan-full.sh" apply >/dev/null; eq "FAN_RPM=3000" "$(cat "$F/fan1_output")" 3000
min_untouched fan-full
setup full-clamp FAN_RPM=9000
out=$("$REPO/bin/fan-full.sh" apply); eq "FAN_RPM above max: fan1 clamped" "$(cat "$F/fan1_output")" 4400
eq "FAN_RPM above max: fan2 clamped" "$(cat "$F/fan2_output")" 5000
has "clamp logged" "$out" "above fan maximum"
setup full-clamp-low FAN_RPM=500
"$REPO/bin/fan-full.sh" apply >/dev/null; eq "FAN_RPM below min: fan1 clamped" "$(cat "$F/fan1_output")" 1700
setup full-bad FAN_RPM=fast
"$REPO/bin/fan-full.sh" apply 2>/dev/null; eq "FAN_RPM not a number rc" $? 1
eq "FAN_RPM not a number: no manual mode" "$(cat "$F/fan1_manual")" 0
setup full-nodrv; rm -rf "$F"
"$REPO/bin/fan-full.sh" apply 2>/dev/null; eq "apply without driver rc" $? 1
"$REPO/bin/fan-full.sh" restore >/dev/null; eq "restore without driver rc" $? 0
"$REPO/bin/fan-full.sh" 2>/dev/null; eq "missing argument rc" $? 2
setup full-platform; mkdir -p "$R/sys/devices/platform"; mv "$F" "$R/sys/devices/platform/applesmc.768"
"$REPO/bin/fan-full.sh" apply >/dev/null
eq "t2linux applesmc path" "$(cat "$R/sys/devices/platform/applesmc.768/fan1_manual")" 1

echo "== fan-curve.sh step()"
setup curve FAN_CURVE_HOLD_S=0
(
  T2TK_SOURCE_ONLY=1 . "$REPO/bin/fan-curve.sh"
  init
  f1() { cat "$F/fan1_output"; }
  step 40000 >/dev/null; eq "below low: fan1 min" "$(f1)" 1700
  eq "below low: fan2 min" "$(cat "$F/fan2_output")" 1000
  eq "manual mode set" "$(cat "$F/fan1_manual")" 1
  step 60000 >/dev/null; eq "midpoint: fan1" "$(f1)" 3050
  eq "midpoint: fan2" "$(cat "$F/fan2_output")" 3000
  step 75000 >/dev/null; eq "above high: rises at once" "$(f1)" 4400
  step 60000 >/dev/null; eq "falls one step" "$(f1)" 4300
  for _ in $(seq 20); do step 60000 >/dev/null; done
  # 60 C plus 3 C hysteresis: 1700 + 2700 * 0.65
  eq "fall stops at hysteresis point" "$(f1)" 3455
  step 61000 >/dev/null; eq "inside hysteresis band: holds" "$(f1)" 3455
  step 65000 >/dev/null; eq "rise above current: at once" "$(f1)" 3725
  # step runs in this shell, not $(...), so its state carries to the next call
  step "" > "$R/out"; out=$(cat "$R/out"); eq "unreadable temperature: max" "$(f1)" 4400
  has "failsafe logged" "$out" "failsafe"
  step 40000 >/dev/null; step 40000 >/dev/null; eq "after failsafe: normal fall" "$(f1)" 4200
  echo 0 > "$F/fan1_manual"; step 40000 >/dev/null
  eq "manual mode reasserted" "$(cat "$F/fan1_manual")" 1
  # a directory fails the write even for root, which ignores mode 444
  mv "$F/fan2_output" "$R/fan2_output"; mkdir "$F/fan2_output"
  step 40000 > "$R/out" 2>&1; out=$(cat "$R/out")
  has "write failure: failsafe" "$out" "write to"
  eq "write failure: fan1 max" "$(f1)" 4400
  rmdir "$F/fan2_output"; mv "$R/fan2_output" "$F/fan2_output"
  min_untouched "fan-curve step"
)
setup curve-hold FAN_CURVE_HOLD_S=30
(
  T2TK_SOURCE_ONLY=1 . "$REPO/bin/fan-curve.sh"
  init
  f1() { cat "$F/fan1_output"; }
  T2TK_NOW=100 step 75000 >/dev/null; eq "hold: rise at once" "$(f1)" 4400
  T2TK_NOW=102 step 60000 >/dev/null; eq "hold: no fall at the start of a drop" "$(f1)" 4400
  T2TK_NOW=120 step 60000 >/dev/null; eq "hold: no fall before FAN_CURVE_HOLD_S" "$(f1)" 4400
  T2TK_NOW=124 step 75000 >/dev/null; eq "hold: spike keeps max" "$(f1)" 4400
  T2TK_NOW=150 step 60000 >/dev/null; eq "hold: spike restarts the hold" "$(f1)" 4400
  T2TK_NOW=179 step 60000 >/dev/null; eq "hold: no fall 29 s into the new drop" "$(f1)" 4400
  T2TK_NOW=180 step 60000 >/dev/null; eq "hold: falls once the drop has lasted" "$(f1)" 4300
  T2TK_NOW=182 step 60000 >/dev/null; eq "hold: keeps falling each interval" "$(f1)" 4200
  T2TK_NOW=184 step "" >/dev/null; eq "hold: failsafe to max mid-fall" "$(f1)" 4400
  T2TK_NOW=186 step 60000 >/dev/null; eq "hold: no fall right after failsafe" "$(f1)" 4400
  T2TK_NOW=216 step 60000 >/dev/null; eq "hold: falls after failsafe once held" "$(f1)" 4300
)
setup curve-hold-bad FAN_CURVE_HOLD_S=-1
"$REPO/bin/fan-curve.sh" >/dev/null 2>&1; eq "FAN_CURVE_HOLD_S=-1 rejected" $? 1
setup curve-bad FAN_CURVE_LOW_C=70 FAN_CURVE_HIGH_C=50
out=$("$REPO/bin/fan-curve.sh" 2>&1); eq "HIGH <= LOW rc" $? 1
has "HIGH <= LOW message" "$out" "FAN_CURVE_HIGH_C must be above"
for v in abc 0 0.0 -1 1.2.3; do
  setup curve-int "FAN_CURVE_INTERVAL=$v"
  "$REPO/bin/fan-curve.sh" >/dev/null 2>&1; eq "FAN_CURVE_INTERVAL=$v rejected" $? 1
done
setup curve-nodrv; rm -rf "$F"
out=$("$REPO/bin/fan-curve.sh" 2>&1); eq "no driver rc" $? 3
has "no driver message" "$out" "fan control not found"

echo "== fan-curve.sh daemon"
setup daemon FAN_CURVE_INTERVAL=0.1
"$REPO/bin/fan-curve.sh" > "$R/out" 2>&1 & pid=$!
wait_for "$F/fan1_manual" 1; eq "daemon takes manual control" "$(cat "$F/fan1_manual")" 1
wait_for "$F/fan1_output" 2375; eq "daemon follows the curve at 55 C" "$(cat "$F/fan1_output")" 2375
rm "$R/sys/class/hwmon/hwmon3/temp2_input"
wait_for "$F/fan1_output" 4400; eq "daemon failsafe on lost sensor" "$(cat "$F/fan1_output")" 4400
kill -TERM "$pid"; wait "$pid"; eq "SIGTERM rc" $? 0
eq "SIGTERM: fan1 to firmware" "$(cat "$F/fan1_manual")" 0
eq "SIGTERM: fan2 to firmware" "$(cat "$F/fan2_manual")" 0
has "SIGTERM logged" "$(cat "$R/out")" "returned to firmware control"
min_untouched "fan-curve daemon"
setup daemon-frac FAN_CURVE_INTERVAL=.05
"$REPO/bin/fan-curve.sh" >/dev/null 2>&1 & pid=$!
wait_for "$F/fan1_output" 2375; eq "FAN_CURVE_INTERVAL=.05 accepted" "$(cat "$F/fan1_output")" 2375
kill -TERM "$pid"; wait "$pid"

echo "== macsmc_hwmon backend"
setup_macsmc Y mfull
eq "discovery skips other hwmon fans" "$(. "$REPO/lib/common.sh"; fan_dir)" "$F"
eq "backend" "$(. "$REPO/lib/common.sh"; fan_backend "$F")" macsmc
out=$("$REPO/bin/fan-full.sh" apply); eq "apply rc" $? 0
eq "apply fan1 at max" "$(cat "$F/fan1_target")" 4400
eq "apply fan2 at max" "$(cat "$F/fan2_target")" 5000
has "apply reports target" "$out" "fan1: manual, target 4400 RPM"
"$REPO/bin/fan-full.sh" restore >/dev/null; eq "restore rc" $? 0
eq "restore fan1 writes 0" "$(cat "$F/fan1_target")" 0
eq "restore fan2 writes 0" "$(cat "$F/fan2_target")" 0
min_untouched "macsmc fan-full"
setup_macsmc Y mfull-clamp FAN_RPM=9000
"$REPO/bin/fan-full.sh" apply >/dev/null; eq "FAN_RPM above max: fan1 clamped" "$(cat "$F/fan1_target")" 4400
setup_macsmc Y mfull-clamp-low FAN_RPM=500
"$REPO/bin/fan-full.sh" apply >/dev/null; eq "FAN_RPM below min: fan1 clamped" "$(cat "$F/fan1_target")" 1700
eq "FAN_RPM below min: fan2 clamped" "$(cat "$F/fan2_target")" 1000
setup_macsmc Y mfull-dir "FAN_DIR=$TMP/mfull-dir/sys/class/hwmon/hwmon5"
"$REPO/bin/fan-full.sh" apply >/dev/null; eq "FAN_DIR selects macsmc_hwmon" "$(cat "$F/fan1_target")" 4400
setup_macsmc N mfull-off
out=$("$REPO/bin/fan-full.sh" apply 2>&1); eq "fan_control off: apply rc" $? 1
has "fan_control off: message" "$out" "/etc/modprobe.d/t2-fan-control.conf"
eq "fan_control off: fan1 not written" "$(cat "$F/fan1_target")" 1800
eq "fan_control off: fan2 not written" "$(cat "$F/fan2_target")" 1100
out=$("$REPO/bin/fan-full.sh" restore); eq "fan_control off: restore rc" $? 0
has "fan_control off: restore message" "$out" "nothing to restore"
eq "fan_control off: restore writes nothing" "$(cat "$F/fan1_target")" 1800
# After resume the SMC can leave manual mode while the driver's manual flag
# stays set; only 0 then the target re-enters it, whatever the readback. The
# echo wrapper logs each write.
setup_macsmc Y mfull-resume
(
  . "$REPO/lib/common.sh"
  echo() { builtin echo "$@" | tee -a "$R/writes"; }
  fan_set "$F" fan1 4400; tr '\n' ' ' < "$R/writes" > "$R/first"
  : > "$R/writes"; fan_set "$F" fan1 4400; tr '\n' ' ' < "$R/writes" > "$R/again"
  builtin echo 1800 > "$F/fan1_target"; : > "$R/writes"; fan_set "$F" fan1 4400
  tr '\n' ' ' < "$R/writes" > "$R/resumed"
)
eq "macsmc fan_set: first apply writes 0, target" "$(cat "$R/first")" "0 4400 "
eq "macsmc fan_set: unchanged target writes 0, target" "$(cat "$R/again")" "0 4400 "
eq "macsmc fan_set: after takeover writes 0, target" "$(cat "$R/resumed")" "0 4400 "
eq "macsmc fan_set: after takeover target" "$(cat "$F/fan1_target")" 4400

setup_macsmc Y mcurve FAN_CURVE_HOLD_S=0
(
  T2TK_SOURCE_ONLY=1 . "$REPO/bin/fan-curve.sh"
  init
  f1() { cat "$F/fan1_target"; }
  # the first write happens even when the firmware target already matches
  echo 1700 > "$F/fan1_target"; touch -d 2000-01-01 "$F/fan1_target"
  step 40000 >/dev/null; w=yes; [ "$(date -r "$F/fan1_target" +%F)" = 2000-01-01 ] && w=no
  eq "step: first write always happens" "$w" yes
  eq "step below low: fan1 min" "$(f1)" 1700
  eq "step below low: fan2 min" "$(cat "$F/fan2_target")" 1000
  step 60000 >/dev/null; eq "step midpoint: fan1" "$(f1)" 3050
  step 75000 >/dev/null; eq "step above high: rises at once" "$(f1)" 4400
  step 60000 >/dev/null; eq "step falls one step" "$(f1)" 4300
  for _ in $(seq 20); do step 60000 >/dev/null; done
  eq "step fall stops at hysteresis point" "$(f1)" 3455
  step 61000 >/dev/null; eq "step inside hysteresis band: holds" "$(f1)" 3455
  echo 2000 > "$F/fan1_target"; step 61000 > "$R/out"; out=$(cat "$R/out")
  eq "target overwritten: reasserted" "$(f1)" 3455
  has "target overwritten: logged" "$out" "fan1: target changed outside the kit"
  step 61000 > "$R/out"; out=$(cat "$R/out")
  hasnt "target matches again: no log" "$out" "target changed"
  mv "$F/fan2_target" "$R/fan2_target"; mkdir "$F/fan2_target"
  step 40000 > "$R/out" 2>&1; out=$(cat "$R/out")
  has "write failure: failsafe" "$out" "write to"
  eq "write failure: fan1 max" "$(f1)" 4400
  rmdir "$F/fan2_target"; mv "$R/fan2_target" "$F/fan2_target"
  min_untouched "macsmc fan-curve step"
)
setup_macsmc N mcurve-off
out=$("$REPO/bin/fan-curve.sh" 2>&1); eq "fan_control off: fan-curve rc" $? 3
has "fan_control off: fan-curve message" "$out" "macsmc_hwmon fan_control is off"
eq "fan_control off: fan-curve writes nothing" "$(cat "$F/fan1_target")" 1800
setup_macsmc Y mdaemon FAN_CURVE_INTERVAL=0.1
"$REPO/bin/fan-curve.sh" > "$R/out" 2>&1 & pid=$!
wait_for "$F/fan1_target" 2375; eq "daemon follows the curve at 55 C" "$(cat "$F/fan1_target")" 2375
kill -TERM "$pid"; wait "$pid"; eq "SIGTERM rc" $? 0
eq "SIGTERM: fan1 target 0" "$(cat "$F/fan1_target")" 0
eq "SIGTERM: fan2 target 0" "$(cat "$F/fan2_target")" 0
min_untouched "macsmc fan-curve daemon"
setup_macsmc Y mmonitor LOG_INTERVAL=1 "LOG=$TMP/mmonitor/t2.log"
"$REPO/bin/thermal-monitor.sh" & pid=$!
for _ in $(seq 40); do [ -s "$R/t2.log" ] && break; sleep 0.1; done
kill "$pid"; wait "$pid" 2>/dev/null
has "monitor fan speed" "$(head -1 "$R/t2.log" 2>/dev/null)" "fan=1800"

echo "== thermal-monitor.sh"
setup monitor LOG_INTERVAL=1 "LOG=$TMP/monitor/t2.log"
"$REPO/bin/thermal-monitor.sh" & pid=$!
for _ in $(seq 40); do [ -s "$R/t2.log" ] && break; sleep 0.1; done
kill "$pid"; wait "$pid" 2>/dev/null
line=$(head -1 "$R/t2.log" 2>/dev/null)
has "PL1 field" "$line" "PL1=100W"
has "power field" "$line" "avgW=0"
has "package throttle" "$line" "pkg=7 pkg_ms=1234"
has "one counter per core" "$line" "cores=[10 11 ]"
has "package temperature, not Core 0" "$line" "temp=+55.0"
has "fan speed" "$line" "fan=1800"

echo "== install.sh --dry-run"
setup install
mkdir -p "$R/bin" "$R/units"
cat > "$R/bin/systemctl" <<'EOF'
#!/bin/sh
[ "$1 $2" = "list-unit-files --no-legend" ] && [ "$3" = thermald.service ] && echo "thermald.service enabled enabled"
exit 0
EOF
chmod 755 "$R/bin/systemctl"
# T2TK_DEFAULT_LIBDIR keeps the tests off a real install at the default path.
inst() { PATH=$R/bin:$PATH T2TK_DEFAULT_LIBDIR=$R/default-lib T2TK_UNITDIR=$R/units T2TK_MODPROBEDIR=$R/modprobe T2TK_CONF=$R/etc-conf "$REPO/install.sh" --dry-run "$@" 2>&1; }
out=$(inst); eq "default rc" $? 0
has "default: power cap" "$out" "systemd/t2-power-cap.service"
has "default: full fan" "$out" "systemd/t2-fan-full.service"
has "default: resume unit" "$out" "systemd/t2-fan-full-resume.service"
has "default: resume unit enabled" "$out" "+ systemctl enable t2-fan-full-resume.service"
hasnt "default: resume unit not started" "$out" "reload-or-restart t2-fan-full-resume"
has "default: monitor" "$out" "systemd/t2-thermal-monitor.service"
has "default: masks thermald" "$out" "+ systemctl mask thermald.service"
has "default: installs settings" "$out" "/etc-conf"
has "default: prefix" "$out" "s|@LIBDIR@|$R/default-lib|g"
has "default: fan_control option" "$out" "+ echo options macsmc_hwmon fan_control=1 > $R/modprobe/t2-fan-control.conf"
has "default: taint notice" "$out" "taint flag U"
has "default: records the option" "$out" "+ echo modprobe-fan-control >> $R/default-lib/.t2-thermal-kit"
has "default script directory" "$(cat "$REPO/install.sh")" 'T2TK_DEFAULT_LIBDIR:-/usr/local/lib/t2-thermal-kit'
# Several installed units: head in a pipeline once sent SIGPIPE to the loop and
# set -e exited 141 on every rerun and uninstall.
mkdir -p "$R/lib-multi"; touch "$R/lib-multi/.t2-thermal-kit"
for u in t2-power-cap:power-cap t2-fan-full:fan-full t2-thermal-monitor:thermal-monitor; do
  printf '[Service]\nExecStart=%s/bin/%s.sh apply\n' "$R/lib-multi" "${u#*:}" > "$R/units/${u%%:*}.service"
done
out=$(inst --fan-mode=curve); eq "3 units installed: rerun rc" $? 0
has "3 units installed: rerun keeps libdir" "$out" "s|@LIBDIR@|$R/lib-multi|g"
out=$(inst --uninstall); eq "3 units installed: uninstall rc" $? 0
has "3 units installed: uninstall libdir" "$out" "+ rm -rf $R/lib-multi"
rm -rf "$R/units"/* "$R/lib-multi"
touch "$R/units/t2-fan-full.service" "$R/units/t2-fan-full-resume.service"
out=$(inst --fan-mode=curve)
has "curve: curve unit" "$out" "systemd/t2-fan-curve.service"
has "curve: removes resume unit" "$out" "+ systemctl disable --now t2-fan-full-resume.service"
hasnt "curve: no resume unit" "$out" "t2-fan-full-resume.service >"
has "curve: stops full-speed unit" "$out" "+ systemctl disable --now t2-fan-full.service"
first=$(grep -n -e "disable --now t2-fan-full" -e "t2-fan-curve.service >" <<<"$out" | head -1)
has "curve: old fan unit stops first" "$first" "disable --now t2-fan-full"
out=$(inst --no-fan)
hasnt "no-fan: no curve unit" "$out" "t2-fan-curve.service >"
hasnt "no-fan: no full unit" "$out" "t2-fan-full.service >"
out=$(inst --fan-mode=none --prefix=/opt/t2tk)
has "prefix option" "$out" "s|@LIBDIR@|/opt/t2tk|g"
# thermald masked by the installer: the marker records it.
mkdir -p "$R/kit"; echo thermald-masked > "$R/kit/.t2-thermal-kit"
printf '[Service]\nExecStart=%s/bin/power-cap.sh apply\n' "$R/kit" > "$R/units/t2-power-cap.service"
ln -s /dev/null "$R/units/thermald.service"
out=$(inst --no-cap)
has "no-cap: removes power cap" "$out" "+ systemctl disable --now t2-power-cap.service"
has "no-cap: restores thermald" "$out" "+ systemctl unmask thermald.service"
hasnt "no-cap: no mask" "$out" "systemctl mask thermald"
out=$(inst --uninstall)
has "uninstall: removes units" "$out" "rm -f $R/units/t2-power-cap.service"
has "uninstall: removes kit dir" "$out" "+ rm -rf $R/kit"
has "uninstall: restores thermald" "$out" "+ systemctl enable --now thermald.service"
rm -rf "$R/kit" "$R/units"/*
has "uninstall: keeps settings" "$out" "were kept"
for p in / // /usr /opt/ /opt/../tmp; do
  inst --uninstall "--prefix=$p" >/dev/null; eq "uninstall --prefix=$p refused" $? 2
done
mkdir -p "$R/lib-old/bin"; touch "$R/lib-old/.t2-thermal-kit"
printf '[Service]\nExecStart=%s/bin/thermal-monitor.sh\n' "$R/lib-old" > "$R/units/t2-thermal-monitor.service"
out=$(inst --uninstall)
has "uninstall: libdir from installed unit" "$out" "+ rm -rf $R/lib-old"
out=$(inst --uninstall --prefix=/opt/elsewhere)
has "uninstall: installed unit wins over --prefix" "$out" "+ rm -rf $R/lib-old"
out=$(inst --fan-mode=none)
has "rerun: keeps installed libdir" "$out" "s|@LIBDIR@|$R/lib-old|g"
rm "$R/lib-old/.t2-thermal-kit"
out=$(inst --uninstall)
has "uninstall: no marker, no rm" "$out" "Not removing $R/lib-old"
hasnt "uninstall: no marker, no rm -rf" "$out" "rm -rf"
rm "$R/units/t2-thermal-monitor.service"
mkdir -p "$R/full"; touch "$R/full/other"
out=$(inst "--prefix=$R/full"); eq "install into a foreign non-empty dir rc" $? 2
has "install into a foreign dir: message" "$out" "has no .t2-thermal-kit"
out=$(inst); has "install writes the marker" "$out" "+ touch $R/default-lib/.t2-thermal-kit"
has "power cap reloads, not restarts" "$out" "+ systemctl reload-or-restart t2-power-cap.service"
# thermald masked by an admin before install: the kit leaves it masked.
rm -rf "$R/units"/* "$R/kit"; ln -s /dev/null "$R/units/thermald.service"
out=$(inst --uninstall)
has "not installed: uninstall is a no-op" "$out" "t2-thermal-kit is not installed"
hasnt "not installed: thermald untouched" "$out" "thermald"
hasnt "not installed: no daemon-reload" "$out" "daemon-reload"
out=$(inst "--prefix=$R/kit")
has "pre-masked thermald: reported" "$out" "thermald was already masked"
hasnt "pre-masked thermald: not masked again" "$out" "systemctl mask"
hasnt "pre-masked thermald: not recorded" "$out" "thermald-masked"
mkdir -p "$R/kit"; touch "$R/kit/.t2-thermal-kit"
printf '[Service]\nExecStart=%s/bin/power-cap.sh apply\n' "$R/kit" > "$R/units/t2-power-cap.service"
out=$(inst --uninstall)
hasnt "pre-masked thermald: uninstall leaves it masked" "$out" "unmask"
out=$(inst --no-cap)
hasnt "pre-masked thermald: --no-cap leaves it masked" "$out" "unmask"
rm -rf "$R/units"/* "$R/kit"
out=$(inst "--prefix=$R/kit")
has "install masks thermald and records it" "$out" "+ echo thermald-masked >> $R/kit/.t2-thermal-kit"
# fan_control option: written for a fan mode, removed only when recorded.
rm -rf "$R/units"/* "$R/kit"; mkdir -p "$R/kit"; touch "$R/kit/.t2-thermal-kit"
printf '[Service]\nExecStart=%s/bin/thermal-monitor.sh\n' "$R/kit" > "$R/units/t2-thermal-monitor.service"
out=$(inst --fan-mode=none)
hasnt "none, not recorded: option kept" "$out" "t2-fan-control.conf"
out=$(inst --uninstall)
hasnt "uninstall, not recorded: option kept" "$out" "t2-fan-control.conf"
echo modprobe-fan-control > "$R/kit/.t2-thermal-kit"
out=$(inst --fan-mode=none)
has "none, recorded: removes the option" "$out" "+ rm -f $R/modprobe/t2-fan-control.conf"
has "none, recorded: drops the record" "$out" "/^modprobe-fan-control\$/d"
hasnt "none, no macsmc_hwmon: no runtime parameter note" "$out" "stays set until reboot"
mkdir -p "$R/sys/module/macsmc_hwmon/parameters"; echo Y > "$R/sys/module/macsmc_hwmon/parameters/fan_control"
out=$(inst --uninstall)
has "uninstall, recorded: removes the option" "$out" "+ rm -f $R/modprobe/t2-fan-control.conf"
has "uninstall, macsmc_hwmon loaded: runtime parameter note" "$out" "stays set until reboot"
rm -rf "$R/sys/module"
out=$(inst --fan-mode=curve)
has "curve: writes the option" "$out" "fan_control=1 > $R/modprobe/t2-fan-control.conf"
hasnt "curve, recorded: not recorded twice" "$out" "echo modprobe-fan-control >>"
hasnt "no macsmc_hwmon: parameter untouched" "$out" "echo Y >"
P=$R/sys/module/macsmc_hwmon/parameters; mkdir -p "$P"; echo N > "$P/fan_control"
out=$(inst --fan-mode=full)
has "fan_control N: set at runtime" "$out" "+ echo Y > $P/fan_control"
eq "dry run: parameter unchanged" "$(cat "$P/fan_control")" N
echo Y > "$P/fan_control"
out=$(inst --fan-mode=full)
hasnt "fan_control Y: not written" "$out" "echo Y >"
rm -rf "$R/sys/module" "$R/units"/* "$R/kit"
inst --fan-mode=bogus >/dev/null; eq "bad fan mode rc" $? 2
# --help prints a fixed line range of the header: the last option must be in it.
has "help shows the last option" "$("$REPO/install.sh" --help)" "--dry-run"
hasnt "help stops before the code" "$("$REPO/install.sh" --help)" "set -euo"
inst --prefix=relative >/dev/null; eq "relative prefix rc" $? 2

echo "== systemd units"
if command -v systemd-analyze >/dev/null; then
  mkdir -p "$TMP/units"
  for u in "$REPO"/systemd/*.service; do sed "s|@LIBDIR@|$REPO|g" "$u" > "$TMP/units/${u##*/}"; done
  out=$(systemd-analyze verify "$TMP"/units/*.service 2>&1 | grep -v -e thermald -e "^$")
  eq "systemd-analyze verify" "$out" ""
else
  echo "[SKIP] systemd-analyze not installed"
fi

PASS=$(grep -c PASS "$RESULTS"); FAIL=$(grep -c FAIL "$RESULTS")
echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
