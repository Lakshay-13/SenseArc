# DiskArc

DiskArc is a native macOS desktop widget that shows how much space is used and free on your internal and external drives. It puts the numbers side by side, so you can see which drive has room before starting a backup or moving a large file.

![DiskArc showing three drives in Arc view with used and free storage percentages](docs/diskarc-desktop.png)

## At a glance

- **Adaptive layout.** The panel resizes as drives connect or disconnect. Up to three drives fit in one row, four form a `2 × 2` grid, and five or six use a `3 × 2` grid. Larger setups add rows and scroll when needed.
- **Three gauge styles.** Choose a bar, a full ring, or an open arc. Turn on percentages to show the share used and free beside each capacity reading.
- **Combined storage.** Show total, used, and free space across drives with readable capacity. With only one drive connected, DiskArc hides the total and shrinks the widget. When a second drive connects, DiskArc restores your previous setting. Use **Appearance → Drives in Total** to choose which drives count. Every connected drive still has its own gauge. Shared APFS containers count once in the total when any selected drive contributes them.
- **Accent colors.** Follow the macOS accent, pick a swatch from the current wallpaper, or set an exact color with a hex value. The widget mark follows the selected accent.
- **Fans and temperatures.** See the actual RPM of up to two fans and color-coded temperature bars for the CPU, GPU, power management IC (PMIC), battery, and internal SSD.

## Use DiskArc

1. Open **DiskArc.app**. Its desktop panel sits behind regular windows. Drag the title or a drive gauge to place it on either display. DiskArc remembers the distance to the nearest edges as the widget resizes.
2. Click the sliders in the widget or choose **Appearance** from the DiskArc menu bar icon to change the layout, readings, or colors.
3. Use **Hide Desktop Widget** in the menu bar to hide the panel, **Show Desktop Widget** to bring it back, or **Quit DiskArc** to close the app.

Choose **Move to Top Right** from the DiskArc menu to return the widget to the primary display with room for a column of drive icons on its right. If you drag the widget to a secondary display, it returns there when you reconnect that display.

### Open at login

Open DiskArc once from `/Applications` or `~/Applications`. It registers with macOS to start when you sign in, including after a restart. A checkmark beside **Open at Login** in the DiskArc menu means it’s enabled. Click it to turn automatic startup off or back on. DiskArc also respects changes you make in System Settings.

If macOS needs your approval, choose **Manage Login Items in System Settings** from the DiskArc menu. If you previously hid the panel, choose **Show Desktop Widget** to make it visible again.

### Fans and temperatures

Enable **Appearance → Show fans and temperatures**. With one drive, the readings sit beside the drive gauge. With multiple drives they appear below the storage readings. DiskArc samples locally every three seconds and pauses when you hide the widget or turn off the option.

Each fan icon spins at one fiftieth of its measured speed so you can see the blades. A stopped fan reads **0 RPM**. The icons stay still when macOS Reduce Motion is enabled. DiskArc only reads sensors and never adjusts the fans.

Temperatures stay in the same order as readings change. With multiple drives, CPU and GPU appear on the top row beside the fans, with PMIC, Battery, and SSD below.

**SSD** shows the temperature of the Mac’s internal NAND flash, even when external drives are connected. DiskArc reads `TH0x` on Apple silicon and falls back to the hottest available `NAND CH` sensor when that reading is unavailable.

On the M3 Max, the CPU reading comes from the controller’s `TCMb` value, the GPU shows the average of active `Tg` sensors, and the battery uses `TB0T`. PMIC shows the hottest available sensor with a `PMU tdie` label. Bar colors use a 15–50°C scale for the battery, 20–80°C for the SSD, and 20–100°C for the other sensors. These scales are visual guides only. The numeric readings can extend beyond them.

Sensor support varies by Mac and macOS version. A dash means no usable reading was available. The implementation uses undocumented interfaces described in the [SMC protocol notes](https://github.com/omar16100/fanpro/blob/main/docs/smc_reference.md), [iSMC sensor list](https://github.com/dkorunic/iSMC/blob/master/smc/sensors.go), and [Stats sensor mappings](https://github.com/exelban/stats/blob/master/Modules/Sensors/values.swift).

### Storage and appearance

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

The tests check login item registration, drive discovery, dragging, placement across displays, grid sizing, combined capacity, sensor decoding, fan speeds, temperature scales, saved preferences, and color modes. Login tests use a simulated service. The wallpaper test uses the current desktop image when available.

## License

[Apache License 2.0](LICENSE)
