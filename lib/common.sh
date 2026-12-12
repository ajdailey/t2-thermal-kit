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
: "${FAN_CURVE_STEP_DOWN_RPM:=100}" "${FAN_CURVE_INTERVAL:=2}"
: "${LOG:=/var/log/t2-thermal-kit.log}" "${LOG_INTERVAL:=300}"

RAPL=$SYS/class/powercap/intel-rapl:0

# Prints the directory holding fanN_{manual,output,min,max,input}, or fails.
# applesmc-t2-dkms binds to the ACPI device APP0001; the t2linux applesmc
# exposes the same attributes under the platform device.
fan_dir() {
  local d
  for d in ${FAN_DIR:-"$SYS"/bus/acpi/devices/APP0001:* "$SYS"/devices/platform/applesmc.768}; do
    if compgen -G "$d/fan*_manual" >/dev/null; then echo "$d"; return 0; fi
  done
  return 1
}

# fan_dir, retried once a second for up to FAN_WAIT_S seconds: the driver can
# load after the unit starts.
wait_fan_dir() {
  local i=0
  until fan_dir; do
    [ "$i" -ge "$FAN_WAIT_S" ] && { echo "Apple SMC fan control not found (is the applesmc driver loaded?)" >&2; return 1; }
    sleep 1; i=$((i + 1))
  done
}

# Prints the fan names (fan1 fan2 ...) in directory $1.
fan_names() {
  local m
  for m in "$1"/fan*_manual; do m=${m##*/}; echo "${m%_manual}"; done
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
