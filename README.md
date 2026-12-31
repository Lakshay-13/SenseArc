<p align="center">
  <img src="docs/sensearc-icon.png" alt="" width="100">
</p>

<h1 align="center">SenseArc</h1>

<p align="center">
  <strong>Drive space, fan speeds, temperatures and system power on your Mac desktop.</strong><br>
  <a href="https://github.com/Lakshay-13/SenseArc/releases/latest/download/SenseArc.dmg">Download for macOS</a>
  · <a href="#install">Install</a>
  · <a href="#sensor-readings">Sensor readings</a>
  · <a href="#fan-control">Fan control</a>
  · <a href="#build-from-source">Build from source</a>
</p>

<p align="center">
  <img src="docs/sensearc-desktop.png" width="560" alt="SenseArc showing Macintosh HD usage, two fan speeds, four temperatures and system power in watts."><br>
  <em>The CPU bar shows the average. The dot marks the hottest sensor. Power shows what the whole Mac is drawing.</em>
</p>

Before you start a backup, see which drive has room. When the fans spin up, glance at the temperatures beside them. SenseArc lives behind your windows and resizes as drives connect or disconnect.

**macOS 14 or later** · Apple silicon and Intel · Native SwiftUI and AppKit · [Apache 2.0](LICENSE)

## Install

1. [Download SenseArc.dmg](https://github.com/Lakshay-13/SenseArc/releases/latest/download/SenseArc.dmg), open it and drag **SenseArc** to **Applications**.
2. Open **SenseArc** from Applications. Look for the waveform in the menu bar and the panel on your desktop. SenseArc runs as a menu bar app, so you won’t find it in the macOS widget gallery.
3. Click the sliders on the panel to choose what appears. Monitoring works without installing the fan helper.

The download is ad hoc signed and **isn’t notarized by Apple**. macOS may prevent it from opening. Review [Apple’s guidance on opening downloaded apps](https://support.apple.com/en-us/102445) or [build it yourself](#build-from-source). The [release page](https://github.com/Lakshay-13/SenseArc/releases/latest) includes a SHA-256 checksum.

**Upgrading from DiskArc?** Quit DiskArc first. SenseArc uses the same preferences, so the layout, colors and drive choices carry over. If macOS still lists DiskArc under **System Settings → General → Login Items**, remove that old entry and enable **Open at Login** from the SenseArc menu. Remove the old app once you’ve verified your setup.

## Make it yours

| To… | Use… |
| --- | --- |
| Move the widget | Drag its title or a drive gauge. **Move to Top Right** leaves space for a column of desktop icons. |
| See only temperatures and fans | In **Appearance**, turn off **Show drives**. Turn it back on to restore your drive selection. |
| Hide one drive | In **Appearance → Choose drives**, clear **Show**. The drive stays mounted and its space drops out of the total. |
| Exclude a backup drive from the total | Leave **Show** checked and clear **Total**. The drive keeps its own gauge. |
| Change the gauges | Choose Bar, Ring or Arc. Show or hide percentages alongside the used and free amounts. |
| Match your desktop | Follow the macOS accent, choose a color sampled from the wallpaper or enter a hex value. |
| Hide the panel or change startup | Use **Hide Desktop Widget**, **Show Desktop Widget** or **Open at Login** in the menu bar. |

With one drive, the sensors sit beside the gauge. With more drives, they move below the grid. Four drives form two rows of two. Five or six use three columns. Larger collections scroll when space runs out.

**Combined storage** appears when at least two drives are visible. Volumes sharing an APFS container count its space only once. Drives with a unique partition or volume UUID retain their settings across reconnects. Otherwise, the selection lasts for that connection.

## Sensor readings

Turn on **Appearance → Fans, temperatures and power** to see both fan speeds, CPU, GPU, battery and internal SSD temperatures, and total system power. A dash means the Mac didn’t provide a usable reading.

**Power** shows the Mac’s current draw in watts. Its bar uses the widget accent and fills at 150 W. The number continues above that value. Power is display-only, so an unavailable reading won’t interrupt fan control.

Fan blades animate at 1/50 of the measured speed. With **Reduce Motion** on, the blades and sparkle stay still while the readings continue to update.

The widget reads sensors locally every three seconds while visible. Storage refreshes on drive events and every 20 seconds. Opening fan settings or running a fan session uses separate readings. SenseArc doesn’t upload readings or wallpaper images.

### Reading the CPU bar

- The **number and fill** show the average across active CPU sensors at the latest refresh.
- The **sparkling dot** marks the hottest CPU sensor at that moment. Its color shifts from green through amber to red as the temperature rises. A small glint turns inside the dot while the color stays steady between readings.
- The **gap** between the fill and the dot shows how far the hottest reading is above average. Hover over the CPU row to see both values in degrees.

Each active CPU probe counts once. GPU, battery and SSD readings stay separate. With fewer than two valid CPU probes, the widget and [fan curve](#shape-the-fan-curve) fall back to the CPU die reading and the dot disappears.

<details>
<summary>What the temperature and power bars measure</summary>

Sensor availability depends on the Mac and macOS version. On the M3 Max, SenseArc reads the following values.

| Label | Reading |
| --- | --- |
| CPU | Average and highest of the active `ftP` and `ftE` probes, with `TCMb` as the fallback |
| GPU | Mean of the active `Tg` sensors |
| Battery | Battery sensor `TB0T` |
| SSD | Internal NAND temperature from `TH0x`, falling back to the hottest available `NAND CH` sensor |
| Power | Whole-system power from `PSTR`, rounded to the nearest watt |

Battery and SSD use the same 20–80°C scale and the same colors for each displayed degree. CPU and GPU use 20–100°C. These scales are visual guides. The SSD reading always refers to the internal drive.

The fan helper still checks the power management IC temperature internally. That sensor is separate from the Power row.

The app uses undocumented hardware interfaces. See the [SMC protocol notes](https://github.com/omar16100/fanpro/blob/main/docs/smc_reference.md), [iSMC sensor list](https://github.com/dkorunic/iSMC/blob/master/smc/sensors.go) and [Stats sensor mappings](https://github.com/exelban/stats/blob/master/Modules/Sensors/values.swift).

</details>

## Fan control

**macOS controls the fans by default.** Manual control is optional and requires a compatible two-fan Apple silicon Mac. A fan session temporarily replaces the system’s speed targets. Use one fan controller at a time.

1. Open `/Applications/SenseArc.app` and select **Fan Control…** in the menu bar.
2. Choose **Install Fan Helper…** and approve the macOS prompt. Installation leaves the fans on automatic. The helper accepts commands from the approved app build and account. Sessions on that build need no further password prompts.
3. Choose a mode, then turn on the **Fan control** switch at the top. With the switch on, selecting another mode automatically applies it after SenseArc releases both fans to macOS and checks the new settings. This can take a few seconds.
4. Turn the switch off to return both fans to macOS. You can also choose **Return Fans to macOS** from the menu bar. Check for **macOS automatic**.

| Mode | Fan 1 | Fan 2 | Duration |
| --- | --- | --- | --- |
| Boost | 5,300 RPM | 5,724 RPM | No timer |
| Manual | One slider from 1,350 to 5,000 RPM | 1,458–5,400 RPM | Up to 15 minutes |
| Curve | 0 for automatic, or 1,350–5,000 RPM | Automatic, or 1,458–5,400 RPM | No timer |

**Fan 2 follows Fan 1 at 1.08× whenever SenseArc sets the speeds.** For example, setting Fan 1 to 2,500 RPM gives Fan 2 a target of 2,700 RPM. SenseArc rounds down to whole RPM. This matches the automatic targets observed on a 16-inch M3 Max MacBook Pro. Other Macs may use different ratios under macOS control.

Manual and Curve adjust Fan 1 in 50 RPM steps above 1,350. Older saved points from 1,000 to 1,300 RPM move up to 1,350 RPM and keep their temperatures. SenseArc raises the pair together to respect both hardware minimums and the system targets at startup. If either fan cannot reach its target within its reported limits, SenseArc declines the pair.

The panel shows each fan’s measured speed above its target. With control off, the targets preview your settings. While control is on, changes to the Manual slider or curve points apply live. Editing Manual leaves its 15-minute deadline unchanged.

**SenseArc has no temperature or thermal pressure cutoff.** Manual and Boost keep their targets as temperatures rise. Above the last curve point, Curve holds that point’s speed. A low setting may provide too little cooling under load. Turn off **Fan control** to restore automatic cooling.

Closing settings or hiding the widget keeps a session running. After an unexpected stop, SenseArc releases the fans and shows **Retry pending** with the next check time. Every five minutes it checks the helper, sensors, fan modes and speed limits again. A retry waits another five minutes if either fan fails a check or is currently short of its speed target under the rule below.

**Speed checks are per fan.** A valid reading above target or above 3,000 RPM does not end control. At or below 3,000 RPM, a fan must stay more than 100 RPM below its target for six continuous seconds to trigger a handoff. Each fan’s timer resets when it recovers. Hardware limits, target confirmation, sensor validation and firmware takeover checks apply at every speed.

Switch off **Fan control**, choose **Return Fans to macOS** or quit SenseArc to cancel retries. Sleep releases the fans and pauses retries until five minutes after wake. Manual keeps its original 15-minute deadline, including time spent waiting. SenseArc starts with control off at login.

### Fan fault log

Choose **Open Fan Log…** from the menu bar or the **…** menu in Fan control. SenseArc creates `~/Library/Logs/SenseArc/Fans.log` only on a fault. Entries include the UTC time, reason, active and selected modes, and next retry when scheduled. When available, the helper includes heartbeat timing, the last temperatures and each fan’s measured and target RPM. A blocked retry records the failed check. Normal sampling, successful starts, mode changes and routine stops add no entries. The log rotates at 256 KiB and keeps one previous file locally.

### Shape the fan curve

Select **Curve** and drag a point left or right to change its temperature, or up or down to set its speed. The controls below the graph adjust the selected point by 1°C or 50 RPM. Use **+** and **−** to add or remove points. **Reset curve** restores the six defaults.

**Set a point to 0 RPM to let macOS manage both fans when the Mac is cool.** Work from the leftmost point. For example, set the 40°C and 50°C points to zero for automatic cooling through 50°C. The graph and stepper jump directly between 0 and 1,350 RPM. macOS decides whether the fans actually stop.

During **Curve idle**, the switch stays on and the panel shows the system targets. SenseArc checks every two seconds and can resume 3°C above the last zero point (53°C in this example), once macOS makes both fans available and the speed checks pass. If macOS parks the fans, Curve waits without logging a fault or starting the five-minute retry timer. With every point at zero, both fans stay on automatic.

The orange marker and the fan helper use the higher of two readings, the [CPU average](#reading-the-cpu-bar) and the GPU average. For example, if the CPU averages 75°C, the hottest CPU sensor reads 93°C and the GPU averages 65°C, Curve uses **75°C**. If the GPU rises to 80°C, Curve uses **80°C**.

While Curve is active, the helper checks temperatures about every 0.4 seconds. It rounds Fan 1’s speed to the nearest 50 RPM, applies the starting minimum for the pair and calculates Fan 2’s speed. Increases and edits apply immediately. To avoid repeated speed changes during brief temperature dips, Curve waits for two seconds of lower readings before reducing speed. The graph refreshes about once a second and the desktop widget about every three seconds, so their readings can briefly differ. Closing the graph leaves Curve running at the same rate.

The graph supports two to eight points from 40°C to 90°C. SenseArc interpolates between points and holds the nearest endpoint outside the curve. Speed can stay level or increase as temperature rises. Your curve saves automatically.

<details>
<summary>Safeguards, automatic recovery and helper removal</summary>

- SenseArc checks both fans before claiming either one. It refuses a target outside a fan’s reported range or below its system target. When switching from Boost, the measured speed can take time to fall even after macOS has lowered its target. Above 3,000 RPM this temporary speed does not set the starting minimum.
- The helper ends the session if the system takes over, a fan fails to follow its target, or a required sensor reading becomes unavailable or invalid.
- The helper checks for delayed changes for at least three seconds after release. A watchdog can restore automatic mode if the controller stops responding. If a fan stays in manual mode, quit other controllers and choose **Restore Automatic Control…**. This releases both manual fans. Restart the Mac if you can’t verify automatic mode.
- The system helper is installed in `/Library/PrivilegedHelperTools` and registered with launchd. It does not store your password. An update that changes the app signature requires **Reconnect Fan Helper…**.
- Before uninstalling, end any session and verify **macOS automatic**. Open the **…** menu in Fan control, select **Remove Fan Helper…** and approve the prompt. Then quit SenseArc and move the app to the Trash.

</details>

## Build from source

Use Xcode 26 or later. The Xcode project and scheme keep their original name, `StorageWidget`.

```sh
git clone https://github.com/Lakshay-13/SenseArc.git
cd SenseArc
xcodebuild -project StorageWidget.xcodeproj -scheme StorageWidget \
  -configuration Release -derivedDataPath .build build
open .build/Build/Products/Release/SenseArc.app
```

The build folder is enough to try the widget. Move the app to `/Applications` to use the fan helper or enable startup at login.

```sh
xcodebuild -project StorageWidget.xcodeproj -scheme StorageWidget \
  -derivedDataPath .build test
./scripts/package-dmg.sh
```

The tests simulate fan writes and login registration. They also check drive discovery, capacity accounting, saved preferences, sensor decoding, widget placement, signatures and the helper protocol. The packaging script creates `.build/release/SenseArc.dmg` and its checksum from the Release build.
