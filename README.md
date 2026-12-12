# t2-thermal-kit

Thermal control for Intel Macs with the Apple T2 chip running Linux as a server
or hypervisor: a CPU package power cap, fan control (fixed speed or a
temperature curve) and a temperature log, as systemd services configured from
one settings file.

| Service | Function | Needs |
|---|---|---|
| `t2-power-cap` | Sets the CPU package power limits PL1 (sustained) and PL2 (short-term) through intel-rapl, and restores the firmware values on stop. Disables and masks `thermald`. | `intel_rapl` |
| `t2-fan-full` | Every fan in manual mode at a fixed speed, `max` by default. Firmware control on stop. | applesmc driver with T2 support |
| `t2-fan-curve` | Fan speed from the CPU package temperature, every 2 s. Firmware control on stop. | applesmc driver with T2 support |
| `t2-thermal-monitor` | Every 5 minutes, logs load, power limit, average package power, throttle counters, CPU package temperature and fan speed to `/var/log/t2-thermal-kit.log`. | `intel_rapl`, `coretemp` |

`thermald --adaptive` rewrites the RAPL limits, so `t2-power-cap` declares
`Conflicts=thermald.service` and the installer masks `thermald` while the cap is
installed. The installer records the mask in its marker file and unmasks only
a `thermald` it masked itself: one already masked stays masked.

## Hardware

Verified read-only on the Mac mini 2018 (`Macmini8,1`, i7-8700B, one fan,
1700-4400 RPM) under Proxmox VE with
[applesmc-t2-dkms v0.1.0](https://github.com/ajdailey/applesmc-t2-dkms/releases/tag/v0.1.0):

- Fan, fan limit, package temperature and RAPL discovery.
- The curve values computed from the real fan limits.
- `systemd-analyze verify` on the rendered units.
- `install.sh --dry-run`.

Live fan control and a real install are not yet run on hardware; their
behavior is tested against a fake sysfs tree (`tests/run.sh`). Other Intel T2
models are untested. The scripts read fan count and limits from sysfs and
hard-code no model.

## Fan driver

The fan services need an applesmc driver with T2 support; the power cap and the
monitor do not. Supported drivers:

- [applesmc-t2-dkms](https://github.com/ajdailey/applesmc-t2-dkms), recommended:
  the t2linux AppleSMC patches as a DKMS module for stock kernels before 7.3.
  Fans appear under `/sys/bus/acpi/devices/APP0001:00/`, with the attributes
  described in its
  [stable fan interface](https://github.com/ajdailey/applesmc-t2-dkms/blob/v0.1.0/docs/INTERFACE.md#stable-fan-interface).
- The `applesmc` driver of a t2linux kernel, with fans under
  `/sys/devices/platform/applesmc.768/`.

Set `FAN_DIR` for any other location. Both fan services write `fanN_manual`
and `fanN_output`; read access alone is not enough. Neither writes `fanN_min`.
The driver exposes it writable, but the Mac mini 2018 rejects the write with
`EIO`, and its effect on other models is unverified.

[T2FanRD](https://github.com/GnomedDev/T2FanRD) is an alternative fan daemon.
Do not run it together with `t2-fan-full` or `t2-fan-curve`: both write the
same attributes. Install with `--fan-mode=none` to use the power cap and the
monitor alongside it.

## Install

As root, from a checkout:

```
./install.sh --dry-run            # print the commands, change nothing
./install.sh                      # power cap, full fan speed, monitor
./install.sh --fan-mode=curve     # fan curve instead of full speed
./install.sh --fan-mode=none      # no fan control (alias --no-fan)
./install.sh --no-cap             # no power cap
```

The installer:

- Copies the scripts to `/usr/local/lib/t2-thermal-kit` and marks the directory
  with a `.t2-thermal-kit` file. `--prefix=DIR` chooses another directory: at
  least two levels deep, and empty or already marked.
- Writes the units to `/etc/systemd/system`.
- Creates `/etc/default/t2-thermal-kit` from `t2-thermal-kit.conf` if it does
  not exist.

A rerun with other options converges on the new selection and keeps the
installed script directory unless `--prefix` is given:

- Units left out of the selection are stopped and removed first.
- `t2-power-cap` and `t2-fan-full` reload, reapplying their settings without
  passing through the firmware values. The other units restart.
- `t2-fan-full` and `t2-fan-curve` conflict, so only one runs.

## Settings

`/etc/default/t2-thermal-kit`; `t2-thermal-kit.conf` documents every setting
and its default. A setting missing from the file takes the default, so a file
from an older version keeps working. Restart the affected service after an
edit, for example `systemctl restart t2-fan-curve`.

| Setting | Default | Used by |
|---|---|---|
| `PL1_W`, `PL2_W` | 65, 65 | power cap |
| `PL1_RESTORE_W`, `PL2_RESTORE_W` | 100, 125 | power cap, on stop |
| `FAN_RPM` | `max` | fixed fan speed, clamped to each fan's min and max |
| `FAN_CURVE_LOW_C`, `FAN_CURVE_HIGH_C` | 50, 70 | fan curve |
| `FAN_CURVE_HYST_C` | 3 | fan curve |
| `FAN_CURVE_STEP_DOWN_RPM`, `FAN_CURVE_INTERVAL` | 100, 2 | fan curve |
| `FAN_WAIT_S`, `FAN_DIR` | 30, empty (search) | fan services |
| `LOG`, `LOG_INTERVAL` | `/var/log/t2-thermal-kit.log`, 300 | monitor |

## Fan curve

`t2-fan-curve` reads the coretemp `Package id 0` temperature every
`FAN_CURVE_INTERVAL` seconds and sets each fan between its own `fanN_min` and
`fanN_max`:

- At or below `FAN_CURVE_LOW_C`: minimum. At or above `FAN_CURVE_HIGH_C`:
  maximum. Linear between.
- Speed rises to the curve at once. It falls only after the temperature drops
  `FAN_CURVE_HYST_C` below the point that set the current speed, by at most
  `FAN_CURVE_STEP_DOWN_RPM` per interval.
- An unreadable temperature or a failed sysfs write sets every fan to maximum
  until both work again.
- On stop, including a crash of the daemon, the fans return to firmware
  control (`ExecStopPost`). systemd restarts the daemon after 5 s.
- A kernel panic or power loss runs no stop action, and the SMC keeps the last
  manual target. Unloading the driver also returns every fan to firmware
  control.

The CPU throttles itself at its own thermal limit whatever the fan does.

## Uninstall

```
./install.sh --uninstall
```

With nothing installed, it changes nothing. Otherwise it stops and removes every
unit, which restores firmware fan control and the `*_RESTORE_W` power limits,
and unmasks and starts `thermald` if the installer masked it. The script directory comes from the installed units and is deleted only if
it holds the `.t2-thermal-kit` marker. The settings file and the log stay.

To stop one service: `systemctl disable --now t2-fan-curve` (or another unit).
Stopping a service restores what it changed.

## Log format

```
2026-12-11 21:00:00 load=0.42 PL1=65W avgW=12 pkg=0 pkg_ms=0 cores=[0 0 0 0 0 0 ] temp=+48.0°C fan=1700
```

`avgW` is the average package power since the previous line. `pkg` and
`pkg_ms` are the package throttle count and total time; `cores` lists one
throttle count per physical core. A field whose sysfs source is missing logs
`-`.

## Testing

```
shellcheck install.sh bin/*.sh lib/common.sh tests/run.sh
tests/run.sh
```

`tests/run.sh` needs no root and no Apple hardware. It builds a fake sysfs tree
in a temporary directory (`T2TK_SYSFS` prefixes every sysfs path,
`T2TK_CONF` names the settings file), runs `install.sh --dry-run` against a stub
`systemctl`, and checks the units with `systemd-analyze verify` when available.
CI runs both commands on every push and pull request.

## License

MIT; see `LICENSE`.
