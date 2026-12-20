#!/usr/bin/env bash
# Install, reconfigure or remove the t2-thermal-kit services. Run as root from
# a copy of the repository; a rerun with other options switches to the new
# selection.
# Fan modes full and curve write /etc/modprobe.d/t2-fan-control.conf, which
# enables macsmc_hwmon fan writes on Linux 7.3 and later and sets kernel taint
# flag U; --fan-mode=none and --uninstall remove it.
#
#   ./install.sh                      power cap, fixed full fan speed, monitor
#   ./install.sh --fan-mode=curve     fan speed from CPU temperature instead
#   ./install.sh --fan-mode=none      no fan control (--no-fan is the same)
#   ./install.sh --no-cap             no power cap
#   ./install.sh --uninstall          remove everything, restore firmware fan
#                                     control and power limits, unmask thermald
#                                     if the installer masked it
#   --prefix=DIR                      scripts go to DIR (default: the installed
#                                     location, else /usr/local/lib/t2-thermal-kit)
#   --dry-run                         print the commands, change nothing
set -euo pipefail
SRC=$(dirname "$(readlink -f "$0")")
LIBDIR=''
UNITDIR=${T2TK_UNITDIR:-/etc/systemd/system}
CONF=${T2TK_CONF:-/etc/default/t2-thermal-kit}
MODPROBE_CONF=${T2TK_MODPROBEDIR:-/etc/modprobe.d}/t2-fan-control.conf
FAN_CONTROL=${T2TK_SYSFS:-}/sys/module/macsmc_hwmon/parameters/fan_control

FANMODE=full CAP=1 UNINSTALL=0 DRY=0
for a in "$@"; do
  case $a in
    --fan-mode=full|--fan-mode=curve|--fan-mode=none) FANMODE=${a#--fan-mode=} ;;
    --no-fan) FANMODE=none ;;
    --no-cap) CAP=0 ;;
    --uninstall) UNINSTALL=1 ;;
    --prefix=/*)
      LIBDIR=${a#--prefix=}; LIBDIR=${LIBDIR%"${LIBDIR##*[!/]}"}
      [ -n "$LIBDIR" ] || { echo "--prefix must be at least two levels deep: '/'" >&2; exit 2; } ;;
    --dry-run) DRY=1 ;;
    -h|--help) sed -n '2,18p' "$0" | cut -c3-; exit 0 ;;
    *) echo "unknown option: $a (see --help)" >&2; exit 2 ;;
  esac
done
[ "$DRY" = 1 ] || [ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }

run() { echo "+ $*"; [ "$DRY" = 1 ] || "$@"; }
die() { echo "$1" >&2; exit "${2:-1}"; }
installed() { [ -e "$UNITDIR/$1.service" ]; }
thermald_masked() { [ "$(readlink "$UNITDIR/thermald.service" 2>/dev/null)" = /dev/null ]; }
unit_exists() { [ -n "$(systemctl list-unit-files --no-legend "$1.service" 2>/dev/null)" ]; }

# Stopping a unit runs its ExecStop, which restores what the unit changed.
remove_unit() {
  installed "$1" || return 0
  run systemctl disable --now "$1.service"
  run rm -f "$UNITDIR/$1.service"
}

# The marker file also records state. "thermald-masked": the installer masked
# thermald, so only then do uninstall and --no-cap unmask it.
# "modprobe-fan-control": the installer wrote MODPROBE_CONF.
mark_has() { grep -qx "$1" "$LIBDIR/$MARKER" 2>/dev/null; }
mark_add() { echo "+ echo $1 >> $LIBDIR/$MARKER"; [ "$DRY" = 1 ] || echo "$1" >> "$LIBDIR/$MARKER"; }
mark_del() { run sed -i "/^$1\$/d" "$LIBDIR/$MARKER"; }

restore_thermald() {
  mark_has thermald-masked || return 0
  if thermald_masked; then
    run systemctl unmask thermald.service
    run systemctl enable --now thermald.service
  fi
  mark_del thermald-masked
}

# Linux 7.3 and later: macsmc_hwmon accepts fan writes only with fan_control
# set. The option has no effect on earlier kernels, so it is written on every
# install and covers a later kernel upgrade.
enable_fan_control() {
  echo "+ echo options macsmc_hwmon fan_control=1 > $MODPROBE_CONF"
  if [ "$DRY" = 0 ]; then
    printf '%s\n' "# t2-thermal-kit: allow macsmc_hwmon fan writes" "options macsmc_hwmon fan_control=1" > "$MODPROBE_CONF"
  fi
  mark_has modprobe-fan-control || mark_add modprobe-fan-control
  echo "Notice: on Linux 7.3 and later, $MODPROBE_CONF sets kernel taint flag U"
  if [ "$(cat "$FAN_CONTROL" 2>/dev/null)" = N ]; then
    echo "+ echo Y > $FAN_CONTROL"
    [ "$DRY" = 1 ] || echo Y > "$FAN_CONTROL"
    echo "macsmc_hwmon fan_control set to Y; no reboot needed. The kernel now carries taint flag U"
  fi
}

disable_fan_control() {
  mark_has modprobe-fan-control || return 0
  run rm -f "$MODPROBE_CONF"
  mark_del modprobe-fan-control
  [ -e "$FAN_CONTROL" ] && echo "macsmc_hwmon fan_control stays set until reboot or module reload"
  return 0
}

render_unit() {
  echo "+ sed s|@LIBDIR@|$LIBDIR|g systemd/$1.service > $UNITDIR/$1.service"
  [ "$DRY" = 1 ] && return
  sed "s|@LIBDIR@|$LIBDIR|g" "$SRC/systemd/$1.service" > "$UNITDIR/$1.service"
  chmod 644 "$UNITDIR/$1.service"
}

ALL=(t2-power-cap t2-fan-full t2-fan-full-resume t2-fan-curve t2-thermal-monitor)
# Enabled for the sleep targets, never started by the installer.
RESUME=t2-fan-full-resume
# Written to LIBDIR at install. Uninstall deletes only a directory holding it.
MARKER=.t2-thermal-kit

# Script directory named by the installed units' ExecStart, if any.
installed_libdir() {
  local u d
  for u in "${ALL[@]}"; do
    installed "$u" || continue
    d=$(sed -n 's|^ExecStart=-\{0,1\}\(/.*\)/bin/[a-z-]*\.sh.*|\1|p' "$UNITDIR/$u.service")
    if [ -n "$d" ]; then echo "${d%%$'\n'*}"; return 0; fi
  done
}

old=$(installed_libdir)
if [ -z "$LIBDIR" ]; then
  LIBDIR=${old:-${T2TK_DEFAULT_LIBDIR:-/usr/local/lib/t2-thermal-kit}}
elif [ "$UNINSTALL" = 1 ] && [ -n "$old" ] && [ "$old" != "$LIBDIR" ]; then
  echo "Installed units use $old; removing that instead of $LIBDIR"; LIBDIR=$old
fi
# At least two levels deep and no "..": rules out /, /usr, /opt and similar.
case $LIBDIR in
  /*/*) case /$LIBDIR/ in */../*|*/./*) die "--prefix must be a plain absolute path: $LIBDIR" 2 ;; esac ;;
  *) die "--prefix must be at least two levels deep: '${LIBDIR:-/}'" 2 ;;
esac

if [ "$UNINSTALL" = 1 ]; then
  n=0; for u in "${ALL[@]}"; do installed "$u" && n=$((n + 1)); done
  if [ "$n" = 0 ] && [ ! -e "$LIBDIR/$MARKER" ]; then
    echo "t2-thermal-kit is not installed"; exit 0
  fi
  for u in "${ALL[@]}"; do remove_unit "$u"; done
  run systemctl daemon-reload
  restore_thermald
  disable_fan_control
  if [ -e "$LIBDIR/$MARKER" ]; then
    run rm -rf "$LIBDIR"
  elif [ -e "$LIBDIR" ]; then
    echo "Not removing $LIBDIR: no $MARKER file in it" >&2
  fi
  echo "Removed. $CONF and the log were kept."
  exit 0
fi

want=(t2-thermal-monitor)
[ "$CAP" = 1 ] && want=(t2-power-cap "${want[@]}")
[ "$FANMODE" != none ] && want=("t2-fan-$FANMODE" "${want[@]}")
[ "$FANMODE" = full ] && want+=("$RESUME")

# Units dropped from the selection go first, so the old fan unit hands the
# fans back before the new one starts.
cap_removed=0
for u in "${ALL[@]}"; do
  case " ${want[*]} " in *" $u "*) continue ;; esac
  installed "$u" && [ "$u" = t2-power-cap ] && cap_removed=1
  remove_unit "$u"
done

if [ -e "$CONF" ]; then
  echo "Keeping existing $CONF"
else
  run install -m 644 "$SRC/t2-thermal-kit.conf" "$CONF"
fi
if [ -n "$(ls -A "$LIBDIR" 2>/dev/null)" ] && [ ! -e "$LIBDIR/$MARKER" ]; then
  die "$LIBDIR is not empty and has no $MARKER file; choose another --prefix" 2
fi
[ -n "$old" ] && [ "$old" != "$LIBDIR" ] && echo "Units moving from $old to $LIBDIR; remove $old by hand"
run install -d -m 755 "$LIBDIR/bin" "$LIBDIR/lib"
run touch "$LIBDIR/$MARKER"
run install -m 755 "$SRC"/bin/*.sh "$LIBDIR/bin/"
run install -m 644 "$SRC/lib/common.sh" "$LIBDIR/lib/"
for u in "${want[@]}"; do render_unit "$u"; done
run systemctl daemon-reload
if [ "$FANMODE" = none ]; then disable_fan_control; else enable_fan_control; fi

[ "$cap_removed" = 1 ] && restore_thermald
if [ "$CAP" = 1 ] && thermald_masked && ! mark_has thermald-masked; then
  echo "thermald was already masked; uninstall leaves it masked"
elif [ "$CAP" = 1 ] && ! thermald_masked && unit_exists thermald; then
  run systemctl disable --now thermald.service
  run systemctl mask thermald.service
  mark_add thermald-masked
fi
# A rerun picks up new scripts and settings. The fixed-setting units reload
# (ExecReload reapplies) instead of stopping, which would restore the firmware
# values first.
for u in "${want[@]}"; do
  run systemctl enable "$u.service"
  [ "$u" = "$RESUME" ] || run systemctl reload-or-restart "$u.service"
done

if [ "$DRY" = 0 ]; then
  echo
  status=(); for u in "${want[@]}"; do [ "$u" = "$RESUME" ] || status+=("$u.service"); done
  systemctl --no-pager --lines=3 status "${status[@]}" | grep -E "●|Active:|limits|manual|fan" || true
fi
