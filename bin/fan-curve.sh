#!/usr/bin/env bash
# Usage: fan-curve.sh
# Daemon: every FAN_CURVE_INTERVAL seconds, sets every fan from the CPU package
# temperature. Fan minimum at or below FAN_CURVE_LOW_C, fan maximum at or above
# FAN_CURVE_HIGH_C, linear between.
#
# - Speed rises to the curve at once. It falls only once the temperature is
#   FAN_CURVE_HYST_C below the point that set the current speed and has stayed
#   there FAN_CURVE_HOLD_S seconds, by at most FAN_CURVE_STEP_DOWN_RPM per
#   interval.
# - Failsafe: an unreadable temperature or a failed sysfs write sets every fan
#   to its maximum until a reading and the writes succeed again; speed then
#   falls as after any drop, FAN_CURVE_HOLD_S first.
# - On exit (SIGTERM, SIGINT or an error) every fan returns to firmware control.
# - macsmc_hwmon: when fanN_target reads back other than the target last set,
#   the SMC has left manual mode; the fan gets 0, then the target again.
#
# Exit status: 0 on SIGTERM or SIGINT, 1 on bad settings, 3 when no fan driver
# appears within FAN_WAIT_S or macsmc_hwmon fan_control is off. The unit does
# not restart on 3.
#
# Sourced with T2TK_SOURCE_ONLY=1, it defines its functions and returns; the
# tests drive step() that way.
set -uo pipefail
# shellcheck source=SCRIPTDIR/../lib/common.sh
. "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../lib/common.sh"

declare -A FMIN FMAX CUR REASSERT FALL_SINCE
FANS=() D='' BACKEND='' FAILSAFE=0

log() { echo "fan-curve: $*"; }

# Curve position for temperature $1 (millidegrees C), in permille.
curve() {
  local t=$1 lo=$((FAN_CURVE_LOW_C * 1000)) hi=$((FAN_CURVE_HIGH_C * 1000))
  if [ "$t" -le "$lo" ]; then echo 0
  elif [ "$t" -ge "$hi" ]; then echo 1000
  else echo $(( (t - lo) * 1000 / (hi - lo) ))
  fi
}

# Puts fan $1 under manual control at $2 RPM. Writes only what differs from
# sysfs.
set_fan() {
  local n=$1 rpm=$2
  if [ "$BACKEND" = macsmc ]; then
    if [ "${CUR[$n]:-}" != "$rpm" ]; then
      echo "$rpm" > "$D/${n}_target" || return 1
    elif [ "$(cat "$D/${n}_target" 2>/dev/null)" != "$rpm" ]; then
      # The driver writes the mode key only after a 0 clears its manual flag.
      [ -n "${REASSERT[$n]:-}" ] || log "$n: target changed outside the kit; re-entering manual control"
      REASSERT[$n]=1
      { echo 0 > "$D/${n}_target" && echo "$rpm" > "$D/${n}_target"; } || return 1
    else
      unset "REASSERT[$n]"
    fi
  else
    if [ "$(cat "$D/${n}_manual" 2>/dev/null)" != 1 ]; then
      echo 1 > "$D/${n}_manual" || return 1
    fi
    if [ "${CUR[$n]:-}" != "$rpm" ] || [ "$(cat "$D/${n}_output" 2>/dev/null)" != "$rpm" ]; then
      echo "$rpm" > "$D/${n}_output" || return 1
    fi
  fi
  CUR[$n]=$rpm
}

failsafe() {
  local n
  [ "$FAILSAFE" = 1 ] || log "failsafe: $1; all fans to maximum"
  FAILSAFE=1
  for n in "${FANS[@]}"; do unset "CUR[$n]" "FALL_SINCE[$n]"; set_fan "$n" "${FMAX[$n]}"; done
}

# One control cycle. $1 is the package temperature in millidegrees C, or empty
# when it could not be read.
step() {
  local t=$1 up down n span want_up want_down cur new now=${T2TK_NOW:-$SECONDS}
  if ! [[ $t =~ ^[0-9]+$ ]]; then failsafe "CPU package temperature unreadable"; return; fi
  up=$(curve "$t"); down=$(curve $((t + FAN_CURVE_HYST_C * 1000)))
  for n in "${FANS[@]}"; do
    span=$(( FMAX[$n] - FMIN[$n] ))
    want_up=$(( FMIN[$n] + span * up / 1000 ))
    want_down=$(( FMIN[$n] + span * down / 1000 ))
    cur=${CUR[$n]:-}
    if [ -z "$cur" ] || [ "$want_up" -gt "$cur" ]; then new=$want_up; unset "FALL_SINCE[$n]"
    elif [ "$want_down" -lt "$cur" ]; then
      # Short temperature spikes would otherwise swing the fan between the
      # curve and maximum: fall only once the drop has lasted FAN_CURVE_HOLD_S.
      : "${FALL_SINCE[$n]:=$now}"
      if [ $(( now - FALL_SINCE[$n] )) -ge "$FAN_CURVE_HOLD_S" ]; then
        new=$(( cur - FAN_CURVE_STEP_DOWN_RPM )); [ "$new" -lt "$want_down" ] && new=$want_down
      else new=$cur
      fi
    else new=$cur; unset "FALL_SINCE[$n]"
    fi
    set_fan "$n" "$new" || { failsafe "write to $D/$n failed"; return; }
  done
  [ "$FAILSAFE" = 1 ] && log "temperature readable and fans writable again; following the curve"
  FAILSAFE=0
}

read_temp() {
  local f
  f=$(pkg_temp_file) && cat "$f" 2>/dev/null
}

release() {
  local n
  for n in "${FANS[@]}"; do fan_release "$D" "$n" 2>/dev/null; done
  [ "${#FANS[@]}" -gt 0 ] && log "fans returned to firmware control"
}

# Finds the fans and reads their limits. Returns 1 on bad settings, 3 on a
# missing driver or macsmc_hwmon fan_control off.
init() {
  local n v
  for v in FAN_CURVE_LOW_C FAN_CURVE_HIGH_C FAN_CURVE_HYST_C FAN_CURVE_STEP_DOWN_RPM FAN_CURVE_HOLD_S; do
    [[ ${!v} =~ ^[0-9]+$ ]] || { echo "$v must be a non-negative integer, got '${!v}'" >&2; return 1; }
  done
  [ "$FAN_CURVE_HIGH_C" -gt "$FAN_CURVE_LOW_C" ] || { echo "FAN_CURVE_HIGH_C must be above FAN_CURVE_LOW_C" >&2; return 1; }
  [ "$FAN_CURVE_STEP_DOWN_RPM" -gt 0 ] || { echo "FAN_CURVE_STEP_DOWN_RPM must be above 0" >&2; return 1; }
  # A sleep that fails at once would spin the loop against the SMC.
  if ! [[ $FAN_CURVE_INTERVAL =~ ^[0-9]*\.?[0-9]+$ ]] || [[ $FAN_CURVE_INTERVAL =~ ^0*\.?0*$ ]]; then
    echo "FAN_CURVE_INTERVAL must be a number of seconds above 0, got '$FAN_CURVE_INTERVAL'" >&2; return 1
  fi
  D=$(wait_fan_dir) || return 3
  fan_writable "$D" || return 3
  BACKEND=$(fan_backend "$D")
  mapfile -t FANS < <(fan_names "$D")
  for n in "${FANS[@]}"; do
    FMIN[$n]=$(cat "$D/${n}_min") && FMAX[$n]=$(cat "$D/${n}_max") || return 1
    if ! [[ ${FMIN[$n]}${FMAX[$n]} =~ ^[0-9]+$ ]] || [ "${FMAX[$n]}" -le "${FMIN[$n]}" ]; then
      echo "$n: unusable limits min='${FMIN[$n]}' max='${FMAX[$n]}'" >&2; return 1
    fi
  done
}

[ "${T2TK_SOURCE_ONLY:-0}" = 1 ] && return 0

trap release EXIT
trap 'exit 0' TERM INT
init || exit
log "${#FANS[@]} fan(s) in $D; curve ${FAN_CURVE_LOW_C}-${FAN_CURVE_HIGH_C} C, hysteresis ${FAN_CURVE_HYST_C} C, hold ${FAN_CURVE_HOLD_S} s, step down ${FAN_CURVE_STEP_DOWN_RPM} RPM every ${FAN_CURVE_INTERVAL} s"
while :; do
  step "$(read_temp)"
  sleep "$FAN_CURVE_INTERVAL" & wait $!
done
