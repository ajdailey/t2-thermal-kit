# t2-thermal-kit

Thermal control for Intel Macs with the Apple T2 chip running Linux as a server
or hypervisor: a CPU package power cap, fan control (fixed speed or a
temperature curve) and a temperature log, as systemd services configured from
one settings file.

| Service | Function | Needs |
|---|---|---|
| `t2-power-cap` | Sets the CPU package power limits PL1 (sustained) and PL2 (short-term) through intel-rapl, and restores the firmware values on stop. | `intel_rapl` |
| `t2-fan-full` | Runs every fan in manual mode at a fixed speed, `max` by default. Firmware control on stop. `t2-fan-full-resume`, installed with it, reapplies the speed after suspend and resume. | [fan driver](#fan-driver) |
| `t2-fan-curve` | Sets fan speed from the CPU package temperature every 2 s. Firmware control on stop. | [fan driver](#fan-driver) |
| `t2-thermal-monitor` | Every 5 minutes, logs load, power limit, average package power, throttle counters, CPU package temperature and fan speed to `/var/log/t2-thermal-kit.log`. | `intel_rapl`, `coretemp` |

Installing the power cap stops and masks `thermald`, because
`thermald --adaptive` rewrites the power limits. Uninstalling unmasks
`thermald` only if the installer masked it; a `thermald` already masked stays
masked.

## Hardware

Run on the Mac mini 2018 (`Macmini8,1`, i7-8700B, one fan, 1700-4400 RPM)
under Proxmox VE, kernel 7.0, with
[applesmc-t2-dkms v0.1.0](https://github.com/ajdailey/applesmc-t2-dkms/releases/tag/v0.1.0):

- Install, upgrade over an earlier install, uninstall and reinstall:
  PL1/PL2 at 65 W and back to 100/125 W on uninstall; a `thermald` masked
  beforehand left masked; the modprobe file written and removed.
- `t2-fan-full`: fan in manual mode at 4400 RPM (read back about 4397).
- `t2-fan-curve` with no hold (`FAN_CURVE_HOLD_S=0`) under `stress-ng` load:
  4400 RPM at up to 92 C; after the load, 100 RPM down every 2 s; back to 4400
  at once on a rise. Under spiky virtual machine load the speed swung between
  about 3300 and 4400 RPM several times a minute. `FAN_CURVE_HOLD_S` damps
  this and is not yet run on hardware.
- `kill -9` of `t2-fan-curve`: the fan returned to firmware control within
  0.5 s, and systemd restarted the service after 5 s. In that window the
  firmware let the fan fall to about 2100 RPM at 80-88 C.
- Switching `--fan-mode` between `full` and `curve`.
- `systemd-analyze verify` on the installed units.

The same Mac mini under kernel 7.3.8-1-pve with applesmc-t2-dkms v0.2.0
(`macsmc_hwmon`):

- The installer's modprobe file set `fan_control=1` when the module first
  loaded.
- `t2-fan-full` drove the fan through `macsmc_hwmon`.

Not run on hardware under 7.3: `t2-fan-curve` and the installer setting
`fan_control` on an already-loaded module, both tested against a fake sysfs
tree (`tests/run.sh`), and fan control after suspend and resume. Other
Intel T2 models are untested. The scripts read fan count and limits from sysfs
and hard-code no model.

## Fan driver

`t2-fan-full` and `t2-fan-curve` need one of these drivers. The power cap and
the monitor run without one.

| Kernel | Driver | Fan directory | Written |
|---|---|---|---|
| Before 7.3 | [applesmc-t2-dkms](https://github.com/ajdailey/applesmc-t2-dkms) v0.1.0 or later, recommended | `/sys/bus/acpi/devices/APP0001:00/` | `fanN_manual`, `fanN_output` |
| Before 7.3 | `applesmc` of a t2linux kernel | `/sys/devices/platform/applesmc.768/` | `fanN_manual`, `fanN_output` |
| 7.3 and later | `macsmc_hwmon`, packaged by applesmc-t2-dkms v0.2.0 | hwmon directory whose `name` is `macsmc_hwmon` | `fanN_target` |

- On Linux 7.3 and later, `macsmc_hwmon` accepts fan writes only while its
  module parameter `fan_control` is `Y`. The installer sets it; see
  [Install](#install).
- Set `FAN_DIR` in the settings file for a fan directory not listed above.
- The kit never changes a fan's minimum speed (`fanN_min`).
- The driver interfaces are described in the applesmc-t2-dkms
  [stable fan interface](https://github.com/ajdailey/applesmc-t2-dkms/blob/v0.2.0/docs/INTERFACE.md#stable-fan-interface)
  (before 7.3) and
  [Linux 7.3 section](https://github.com/ajdailey/applesmc-t2-dkms/blob/v0.2.0/docs/INTERFACE.md#linux-73-and-later).

[T2FanRD](https://github.com/GnomedDev/T2FanRD) is an alternative fan daemon.
Do not run it together with `t2-fan-full` or `t2-fan-curve`: both write the
same fan settings. To use the power cap and the monitor with T2FanRD, install
with `--fan-mode=none`.

## Install

**Prerequisites**

- A root shell on the Mac.
- A copy of this repository: a clone or a release archive. Downloading it
  needs network access; the kit needs none at runtime.
- For fan control, a [fan driver](#fan-driver) installed.

**Note:** Fan modes `full` and `curve` write
`/etc/modprobe.d/t2-fan-control.conf` with
`options macsmc_hwmon fan_control=1`. On Linux 7.3 and later this sets kernel
taint flag `U`, and the installer prints a notice. If `macsmc_hwmon` is
already loaded with `fan_control` off, the installer also sets it to `Y` at
once, so no reboot is needed. On earlier kernels the file has no effect.

**Procedure**

1. From the repository copy, preview the changes:

   ```
   ./install.sh --dry-run
   ```

2. Install, choosing the fan mode:

   ```
   ./install.sh                      # power cap, full fan speed, monitor
   ./install.sh --fan-mode=curve     # fan speed from CPU temperature instead
   ./install.sh --fan-mode=none      # no fan control (--no-fan is the same)
   ./install.sh --no-cap             # add to any of the above: no power cap
   ```

The installer copies the scripts to `/usr/local/lib/t2-thermal-kit`, writes
the units to `/etc/systemd/system`, and creates `/etc/default/t2-thermal-kit`
from `t2-thermal-kit.conf` if that file does not exist. `--prefix=DIR`
installs the scripts to another directory; it must be at least two levels deep
and either empty or an earlier install location.

**Verification**

1. Check the services:

   ```
   systemctl status t2-power-cap t2-fan-full t2-fan-curve t2-thermal-monitor
   ```

   `t2-power-cap` and `t2-fan-full` show `active (exited)`; `t2-fan-curve` and
   `t2-thermal-monitor` show `active (running)`. A service left out of the
   selection shows as not found.

2. Check what they set:

   ```
   journalctl -b -u t2-power-cap -u t2-fan-full -u t2-fan-curve
   ```

   - `t2-power-cap`: `CPU power limits now PL1=65 W PL2=65 W`.
   - `t2-fan-full`: `fan1: manual, target 4400 RPM` on the Mac mini 2018.
   - `t2-fan-curve`: `fan-curve: 1 fan(s) in ...`, followed by the curve
     settings.

3. After 5 minutes, check that `/var/log/t2-thermal-kit.log` has a line.

### Change the selection

Run `install.sh` again with the new options. The installer:

- Stops and removes the units left out of the new selection.
- Reloads `t2-power-cap` and `t2-fan-full`, which applies their settings
  without stopping them, and restarts the other units.
- Keeps the installed script directory unless `--prefix` is given.

`t2-fan-full` and `t2-fan-curve` cannot run together.

### Upgrade

From a copy of the new version, run `install.sh` with the options of the
current install. The settings file is kept. A setting added in the new version
takes its default until it is added to the file.

## Settings

Settings are in `/etc/default/t2-thermal-kit`. `t2-thermal-kit.conf` in the
repository documents every setting and its default. A setting missing from the
file takes the default.

To change a setting, edit the file and restart the service that uses it, for
example:

```
systemctl restart t2-fan-curve
```

| Setting | Default | Used by |
|---|---|---|
| `PL1_W`, `PL2_W` | 65, 65 | `t2-power-cap` |
| `PL1_RESTORE_W`, `PL2_RESTORE_W` | 100, 125 | `t2-power-cap`, on stop |
| `FAN_RPM` | `max` | `t2-fan-full`, limited to each fan's minimum and maximum |
| `FAN_CURVE_LOW_C`, `FAN_CURVE_HIGH_C` | 50, 70 | `t2-fan-curve` |
| `FAN_CURVE_HYST_C`, `FAN_CURVE_HOLD_S` | 3, 30 | `t2-fan-curve` |
| `FAN_CURVE_STEP_DOWN_RPM`, `FAN_CURVE_INTERVAL` | 100, 2 | `t2-fan-curve` |
| `FAN_WAIT_S`, `FAN_DIR` | 30, empty (search) | `t2-fan-full`, `t2-fan-curve` |
| `LOG`, `LOG_INTERVAL` | `/var/log/t2-thermal-kit.log`, 300 | `t2-thermal-monitor` |

## Fan curve

`t2-fan-curve` reads the CPU package temperature (coretemp `Package id 0`)
every `FAN_CURVE_INTERVAL` seconds and sets each fan between its own minimum
and maximum speed:

- At or below `FAN_CURVE_LOW_C`: minimum. At or above `FAN_CURVE_HIGH_C`:
  maximum. Linear between.
- Speed rises to the curve at once. It falls only after the temperature drops
  `FAN_CURVE_HYST_C` below the point that set the current speed and stays
  there `FAN_CURVE_HOLD_S` seconds, and then by at most
  `FAN_CURVE_STEP_DOWN_RPM` per interval. The hold keeps short load spikes
  from swinging the fan between the curve and maximum; 0 disables it.
- If the temperature cannot be read or a fan write fails, every fan runs at
  maximum until both work again. The fall from maximum then waits
  `FAN_CURVE_HOLD_S` like any other.
- When the service stops, including a crash, the fans return to firmware
  control. systemd restarts the service after 5 s, except when no fan driver
  is found or `macsmc_hwmon` fan writes are off.
- A kernel panic or power loss leaves the last manual speed in effect.
  Unloading the fan driver returns every fan to firmware control.

The CPU throttles itself at its own thermal limit whatever the fan speed.

## Uninstall

From the repository copy, run:

```
./install.sh --uninstall
```

The installer:

- Stops and removes every unit, which restores firmware fan control and the
  `PL1_RESTORE_W` and `PL2_RESTORE_W` power limits.
- Unmasks and starts `thermald` if the installer masked it.
- Removes `/etc/modprobe.d/t2-fan-control.conf` if the installer wrote it. A
  `macsmc_hwmon` `fan_control` already set stays set until reboot or module
  reload. Reinstalling with `--fan-mode=none` removes the file the same way.
- Deletes the script directory, if it holds the installer's `.t2-thermal-kit`
  marker file.
- Keeps the settings file and the log.

With nothing installed, it prints `t2-thermal-kit is not installed` and
changes nothing.

To stop one service and restore what it changed, disable it, for example:

```
systemctl disable --now t2-fan-curve
```

## Troubleshooting

Read a service's messages with `journalctl -b -u <service>`.

| Message or symptom | Corrective action |
|---|---|
| `t2-power-cap` failed: `no writable intel-rapl:0 powercap zone` | Load the RAPL driver with `modprobe intel_rapl_msr`, then `systemctl start t2-power-cap`. |
| `t2-power-cap` failed: `power limits did not hold` | The firmware did not keep the written limits. Install with `--no-cap`. |
| `t2-fan-full` failed or `t2-fan-curve` stopped: `Apple SMC fan control not found` | Install and load a [fan driver](#fan-driver), then start the service. If the driver loads late at boot, raise `FAN_WAIT_S`. |
| `macsmc_hwmon fan_control is off` | Run `install.sh` again with fan mode `full` or `curve`, then start the service. |
| `t2-fan-curve` keeps restarting with a message naming a setting | Correct that setting in `/etc/default/t2-thermal-kit`, then `systemctl restart t2-fan-curve`. |
| `failsafe: ...; all fans to maximum` | The message gives the cause. For an unreadable temperature, load `coretemp`. The fans follow the curve again once the temperature reads and the writes succeed. |
| `target changed outside the kit` | The firmware took fan control back, for example after resume, or another program wrote the fan speed. `t2-fan-curve` sets the speed again. If the message repeats, stop the other fan program; see the note on T2FanRD under [Fan driver](#fan-driver). |
| A log field reads `-` | The source for that field is missing: load `coretemp` for `temp`, `intel_rapl_msr` for `PL1` and `avgW`, a fan driver for `fan`. |

## Log format

```
2026-12-11 21:00:00 load=0.42 PL1=65W avgW=12 pkg=0 pkg_ms=0 cores=[0 0 0 0 0 0 ] temp=+48.0°C fan=1700
```

- `avgW`: average package power since the previous line.
- `pkg`, `pkg_ms`: package throttle count and total throttle time.
- `cores`: one throttle count per physical core.
- `fan`: speed of the first fan, in RPM.
- A field whose source is missing reads `-`.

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
