# DiskArc

DiskArc is a native macOS desktop widget for drive space, fan speeds and temperatures. Compare used and free space across internal and external drives, switch to a compact sensors-only view, or start a timed fan session on compatible Macs.

![DiskArc showing three drives in Arc view with used and free storage percentages](docs/diskarc-desktop.png)

## At a glance

- **Adaptive layout.** The panel resizes as drives connect or disconnect. Up to three drives fit in one row, four form a `2 × 2` grid, and five or six use a `3 × 2` grid. Larger setups add rows and scroll when needed.
- **Three gauge styles.** Choose a bar, a full ring, or an open arc. Turn on percentages to show the share used and free beside each capacity reading.
- **Combined storage.** Show total, used, and free space across drives with readable capacity. With fewer than two visible drives, DiskArc hides the total. When a second drive appears, DiskArc restores your previous setting. Use **Appearance → Choose drives** to choose which drives appear and which count toward the total. Shared APFS containers count once in the total when any selected drive contributes them.
- **Accent colors.** Follow the macOS accent, pick a swatch from the current wallpaper, or set an exact color with a hex value. The widget mark follows the selected accent.
- **Fans and temperatures.** See the actual RPM of up to two fans and color-coded temperature bars for the CPU, GPU, power management IC (PMIC), battery, and internal SSD.
- **Sensors only.** Turn off **Show drives** to keep the fans and temperatures in a single compact column. Re-enable it to restore the drive grid.

## Use DiskArc

1. Open **DiskArc.app**. Its desktop panel sits behind regular windows. Drag the title or a drive gauge to place it on either display. DiskArc remembers the distance to the nearest edges as the widget resizes.
2. Click the sliders in the widget or choose **Appearance** from the DiskArc menu bar icon to change the layout, readings, or colors.
3. Use **Hide Desktop Widget** in the menu bar to hide the panel, **Show Desktop Widget** to bring it back, or **Quit DiskArc** to close the app.

Choose **Move to Top Right** from the DiskArc menu to return the widget to the primary display with room for a column of drive icons on its right. If you drag the widget to a secondary display, it returns there when you reconnect that display.

### Open at login

Open DiskArc once from `/Applications` or `~/Applications`. It registers with macOS to start when you sign in, including after a restart. A checkmark beside **Open at Login** in the DiskArc menu means it’s enabled. Click it to turn automatic startup off or back on. DiskArc also respects changes you make in System Settings.

If macOS needs your approval, choose **Manage Login Items in System Settings** from the DiskArc menu. If you previously hid the panel, choose **Show Desktop Widget** to make it visible again.

### Fans and temperatures

Enable **Appearance → Fans and temperatures**. With one drive, the readings sit beside the drive gauge. With multiple drives they appear below the storage readings. The widget samples locally every three seconds and pauses when hidden. Fan control uses its own readings during a session or while its settings are visible.

Each fan icon spins at one fiftieth of its measured speed so you can see the blades. A stopped fan reads **0 RPM**. The icons stay still when macOS Reduce Motion is enabled. Monitoring alone never changes fan speeds.

Temperatures stay in the same order as readings change. With multiple drives, CPU and GPU appear on the top row beside the fans, with PMIC, Battery, and SSD below.

**SSD** shows the temperature of the Mac’s internal NAND flash, even when external drives are connected. DiskArc reads `TH0x` on Apple silicon and falls back to the hottest available `NAND CH` sensor when that reading is unavailable.

On the M3 Max, the CPU reading comes from the controller’s `TCMb` value, the GPU shows the average of active `Tg` sensors, and the battery uses `TB0T`. PMIC shows the hottest available sensor with a `PMU tdie` label. Bar colors use a 15–50°C scale for the battery, 20–80°C for the SSD, and 20–100°C for the other sensors. These scales are visual guides only. The numeric readings can extend beyond them.

Sensor support varies by Mac and macOS version. A dash means no usable reading was available. The implementation uses undocumented interfaces described in the [SMC protocol notes](https://github.com/omar16100/fanpro/blob/main/docs/smc_reference.md), [iSMC sensor list](https://github.com/dkorunic/iSMC/blob/master/smc/sensors.go), and [Stats sensor mappings](https://github.com/exelban/stats/blob/master/Modules/Sensors/values.swift).

### Optional fan control

DiskArc starts with fan control off. Choose **Fan Control…** in the menu bar or the **Fan control** tab in Appearance. Control requires the installed copy in `/Applications/DiskArc.app`, macOS administrator approval and a compatible two-fan Apple silicon Mac. Monitoring works independently of this feature. Each session runs a temporary helper and a watchdog. Neither runs at login. No administrator password is stored by DiskArc.

| Mode | Requested speed | Maximum duration |
| --- | --- | --- |
| Test | 2,900 RPM for both fans, with a 100 RPM margin | 10 seconds |
| Boost | 5,000 RPM for both fans | 5 minutes |
| Manual | 1,500–3,000 RPM per fan | 15 minutes |
| Curve | 1,800–3,000 RPM based on the warmer of CPU and GPU, with adjustable temperature endpoints | 15 minutes |

Choose **Return Fans to macOS** in the menu or settings to end a session early. Closing settings or hiding the widget leaves the session running. Quitting, sleep, a lost heartbeat or timeout ends control. The helper sends an explicit release for each fan it tried to control and checks for delayed changes for at least three seconds. Look for **macOS automatic** in the fan panel.

If a fan is still in manual mode after a session, use **Restore Automatic Control…**. This action requires administrator approval and releases both manual fans without setting a speed. It can also release another app’s manual settings, so quit other fan controllers first.

Boost is available only if both fans support 5,000 RPM. Each session requires approval. The five-minute timer applies to Boost itself. Manual and Curve stay capped at 3,000 RPM, and Test releases control if either fan reaches 3,000 RPM.

Fan settings are requests. Actual speeds fluctuate and macOS sets its own targets when it has control. A manual session temporarily replaces the system targets. DiskArc refuses settings below the current speeds, system targets or reported minimums at startup. The curve keeps that initial floor. DiskArc does not change firmware limits or enable the diagnostic override. Some Macs will reject requests.

The helper checks both fan modes, targets and measured speeds. It releases its fans if the system takes over, required telemetry is missing, thermal pressure rises above nominal or a temperature reaches a conservative cutoff (CPU 95°C, GPU 88°C, PMIC 90°C, battery 43°C, SSD 70°C). These are application policies. The helper reads back automatic mode after a session, and the watchdog attempts the same if the helper fails. If automatic control cannot be verified, check the fan panel and restart the Mac if necessary. Avoid running multiple fan controllers together.

### Storage and appearance

In **Choose drives**, **Show** controls the individual gauge and **Total** controls inclusion in combined storage. Hidden drives stay mounted and are omitted from the total until shown again. Their previous Total selections are retained. If all drives are hidden, DiskArc shows sensors until a drive becomes visible again.

DiskArc reads storage metadata locally. It refreshes on drive and volume events and every 20 seconds. Connected physical drives with unavailable capacity still appear. When a wallpaper lives in a protected folder, **Choose Wallpaper File** lets you select the image for color sampling.

DiskArc remembers selections for drives with a unique partition or volume UUID. Drives identified by their current connection can be excluded for that connection while DiskArc is running.

DiskArc uses SwiftUI and AppKit. Its own desktop panel lets it resize with the drive grid. [Apple’s WidgetKit sizing documentation](https://developer.apple.com/documentation/widgetkit/widgetfamily/)

## Build from source

Requires **macOS 14 or later** and **Xcode 26 or later**. Clone the repo and run the commands below, or open `StorageWidget.xcodeproj` in Xcode and run the `StorageWidget` scheme.

```sh
git clone https://github.com/Lakshay-13/DiskArc.git
cd DiskArc
xcodebuild -project StorageWidget.xcodeproj -scheme StorageWidget \
  -configuration Release -derivedDataPath .build build
open '.build/Build/Products/Release/DiskArc.app'
```

To enable **Open at Login**, quit the build, move `DiskArc.app` from `.build/Build/Products/Release/` to `/Applications` in Finder, and open it there. Running directly from the build folder leaves your login items alone.

## Tests

```sh
xcodebuild -project StorageWidget.xcodeproj -scheme StorageWidget \
  -derivedDataPath .build test
```

The tests use simulated fan writes to exercise limits, partial failures, handoff and loss of telemetry. They also check the local heartbeat connection, drive visibility, login item registration, drive discovery, dragging, placement across displays, grid sizing, combined capacity, sensor decoding, fan speeds, temperature scales, saved preferences, and color modes. Login tests use a simulated service. The wallpaper test uses the current desktop image when available.

## License

[Apache License 2.0](LICENSE)
