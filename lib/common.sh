# shellcheck shell=bash
# shellcheck disable=SC2034  # settings are read by the sourcing script
# Shared settings and sysfs discovery, sourced by the scripts in bin/.
#
# T2TK_CONF overrides the settings file and T2TK_SYSFS prefixes every sysfs
# path; the tests use both to run against a fake sysfs tree.

T2TK_CONF=${T2TK_CONF:-/etc/default/t2-thermal-kit}
SYS=${T2TK_SYSFS:-}/sys
# shellcheck source=SCRIPTDIR/../t2-thermal-kit.conf
[ -r "$T2TK_CONF" ] && . "$T2TK_CONF"

: "${PL1_W:=65}" "${PL2_W:=65}" "${PL1_RESTORE_W:=100}" "${PL2_RESTORE_W:=125}"
: "${FAN_RPM:=max}" "${FAN_WAIT_S:=30}" "${FAN_DIR:=}"
: "${FAN_CURVE_LOW_C:=50}" "${FAN_CURVE_HIGH_C:=70}" "${FAN_CURVE_HYST_C:=3}"
: "${FAN_CURVE_STEP_DOWN_RPM:=100}" "${FAN_CURVE_INTERVAL:=2}" "${FAN_CURVE_HOLD_S:=30}"
: "${LOG:=/var/log/t2-thermal-kit.log}" "${LOG_INTERVAL:=300}"

RAPL=$SYS/class/powercap/intel-rapl:0

MACSMC_FAN_CONTROL=$SYS/module/macsmc_hwmon/parameters/fan_control

# Prints the fan backend of directory $1, or fails:
# - applesmc: fanN_manual and fanN_output (applesmc-t2-dkms and t2linux
#   applesmc, before Linux 7.3).
# - macsmc: fanN_target (macsmc_hwmon, Linux 7.3 and later). A target write
#   enters manual mode and 0 returns the fan to firmware control.
fan_backend() {
  if compgen -G "$1/fan*_manual" >/dev/null; then echo applesmc
  elif compgen -G "$1/fan*_target" >/dev/null; then echo macsmc
  else return 1
  fi
}

# Prints the fan directory, or fails. FAN_DIR overrides the search: the
# applesmc-t2-dkms ACPI device APP0001, the t2linux applesmc platform device,
# then the hwmon device named macsmc_hwmon. Other hwmon drivers also have
# fanN_target, so the name is checked.
fan_dir() {
  local d
  if [ -n "$FAN_DIR" ]; then
    # shellcheck disable=SC2086  # FAN_DIR may be a glob
    for d in $FAN_DIR; do fan_backend "$d" >/dev/null && { echo "$d"; return 0; }; done
    return 1
  fi
  for d in "$SYS"/bus/acpi/devices/APP0001:* "$SYS"/devices/platform/applesmc.768; do
    [ "$(fan_backend "$d")" = applesmc ] && { echo "$d"; return 0; }
  done
  for d in "$SYS"/class/hwmon/hwmon*; do
    [ "$(cat "$d/name" 2>/dev/null)" = macsmc_hwmon ] && [ "$(fan_backend "$d")" = macsmc ] && { echo "$d"; return 0; }
  done
  return 1
}

# fan_dir, retried once a second for up to FAN_WAIT_S seconds: the driver can
# load after the unit starts.
wait_fan_dir() {
  local i=0
  until fan_dir; do
    [ "$i" -ge "$FAN_WAIT_S" ] && { echo "Apple SMC fan control not found after ${FAN_WAIT_S} s; load applesmc (applesmc-t2-dkms) or macsmc_hwmon" >&2; return 1; }
    sleep 1; i=$((i + 1))
  done
}

# Fails with a message when directory $1 is macsmc_hwmon and its fan_control
# parameter is not Y: every fanN_target write then fails with EOPNOTSUPP,
# including 0.
fan_writable() {
  [ "$(fan_backend "$1")" = macsmc ] || return 0
  [ "$(cat "$MACSMC_FAN_CONTROL" 2>/dev/null)" = Y ] && return 0
  echo "macsmc_hwmon fan_control is off, so fan writes fail. Rerun install.sh, or put 'options macsmc_hwmon fan_control=1' in /etc/modprobe.d/t2-fan-control.conf and reload macsmc_hwmon or reboot." >&2
  return 1
}

# Prints the fan names (fan1 fan2 ...) in directory $1.
fan_names() {
  local m s=_manual
  [ "$(fan_backend "$1")" = macsmc ] && s=_target
  for m in "$1"/fan*"$s"; do m=${m##*/}; echo "${m%"$s"}"; done
}

# Prints the file holding the RPM target of fan $2 in directory $1.
fan_target_file() {
  if [ -e "$1/${2}_manual" ]; then echo "$1/${2}_output"; else echo "$1/${2}_target"; fi
}

# Puts fan $2 in directory $1 under manual control at $3 RPM. The caller
# clamps $3 to [fanN_min, fanN_max]: applesmc passes any value to the SMC.
fan_set() {
  if [ -e "$1/${2}_manual" ]; then
    echo 1 > "$1/${2}_manual" && echo "$3" > "$1/${2}_output"
  else
    # The driver writes the SMC mode key only after a 0 clears its manual
    # flag, and that flag can stay set after the SMC leaves manual mode
    # (resume, firmware takeover). The 0 first re-enters manual mode whatever
    # the readback shows; the fan is under firmware control between the writes.
    echo 0 > "$1/${2}_target" && echo "$3" > "$1/${2}_target"
  fi
}

# Returns fan $2 in directory $1 to firmware control.
fan_release() {
  if [ -e "$1/${2}_manual" ]; then echo 0 > "$1/${2}_manual"; else echo 0 > "$1/${2}_target"; fi
}

# Prints the coretemp hwmon directory, or fails.
coretemp_dir() {
  local h
  for h in "$SYS"/class/hwmon/hwmon*; do
    [ "$(cat "$h/name" 2>/dev/null)" = coretemp ] && { echo "$h"; return 0; }
  done
  return 1
}

# Prints the CPU package temperature input file: the coretemp channel labeled
# "Package id 0", else temp1_input. Fails without coretemp.
pkg_temp_file() {
  local h l
  h=$(coretemp_dir) || return 1
  for l in "$h"/temp*_label; do
    [ "$(cat "$l" 2>/dev/null)" = "Package id 0" ] && { echo "${l%_label}_input"; return 0; }
  done
  echo "$h/temp1_input"
}
