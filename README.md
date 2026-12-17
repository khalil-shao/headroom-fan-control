# Headroom

[简体中文](README.zh-CN.md)

A menu bar fan controller for Apple Silicon Macs. Draw a temperature-to-speed curve, compare it with the active curve, and choose how quickly the fans respond. Built with Swift and AppKit.

<img src="docs/dashboard-en.png" width="648" alt="Headroom showing a Balanced curve and Smart temperature control with sample readings">

## Hardware and status

**Experimental release.** The build targets Apple Silicon and macOS 14 or later. The service installer accepts **MacBookPro18,3** only. Run `sysctl -n hw.model` to check your model.

Headroom 2.0 has driven two fans with different RPM targets on a MacBookPro18,3 running macOS 27.2.1. Single- and three-fan configurations have been tested in simulation. A clean installation and additional models await hardware testing.

## Download

Download `Headroom-2.2.0-macOS-arm64.zip` from [Releases](https://github.com/khalil-shao/headroom-fan-control/releases/tag/v2.2.0). Extract the archive and open its folder in Terminal. The app and matching service are in `build/`. Follow [First run](#first-run) below. The binaries use ad hoc signatures and have no Apple notarization. macOS may block them. You can also build from source.

## Build and test

Use Xcode or the Command Line Tools with Swift and the macOS SDK. Run from the repository root in a logged-in macOS session.

```sh
./build.sh check
./build.sh
```

The tests use simulated sensors, isolated preferences and temporary files. The build produces `build/Headroom.app` and `build/fancurved`. Both commands run as your normal user.

## First run

1. Run `./build/fancurved sensors` to inspect temperatures and fan limits. Check that all fans report plausible minimum and maximum speeds. Quit other fan controllers.
2. For a **fresh installation**, review [the installer](install-service.sh) and run `sudo ./install-service.sh`. This installs a root launch daemon for fan writes and starts in **System Auto**. The installer stops if it detects existing FanCurve files or a running service.
3. Headroom 2.2 requires its matching service for automatic handoff on exit. If upgrading from FanCurve or an earlier Headroom service, see [service replacement](docs/Service.md) before installation.
4. Open `build/Headroom.app`. Click **Fan Status** to check the service and each fan. Preview **Balanced** with **Smart**, then click **Apply Curve** when ready.

**Quit Headroom to return the fans to macOS.** Closing the window keeps Headroom active in the menu bar. Opening the app again resumes the last applied mode. Select **System Auto** and verify all fans show **System** before switching controllers or uninstalling. [Service paths and removal](docs/Service.md)

## Controls

- Click the menu bar icon to edit. Right-click to apply Quiet, Balanced, Performance, Full Speed or a saved curve immediately.
- Drag points, double-click to add one, or use arrow keys for fine adjustments. Press Return for numeric input. Undo and redo with ⌘Z and ⇧⌘Z. The dashed line is the active curve.
- Smart follows the CPU average during light work and blends in the hottest CPU or GPU reading as the gap grows. It blends speed percentages, so the orange dot may sit off the line. A raw hotspot at the critical threshold bypasses smoothing and startup delay.
- Edit the percentage or the equivalent Fan 1 RPM. The chart uses Fan 1 RPM. Hover over the curve to see each fan’s speed. At 0% each fan runs at its minimum, at 100% each reaches its own maximum. Enter 0 RPM for automatic control below the first running point. Starting from idle respects the delay, including the Full Speed preset.
- Use the menu beside the curve to save, import or export points as JSON. Smoothing, delay, temperature source and the critical threshold are shared across curves.
- In Settings, switch between English and Simplified Chinese, choose power-source rules or pause local history. Power rules act on a power change in curve mode while the app is open.

While recording, Headroom samples once a second and saves a local summary every five seconds by default. The chart shows mean CPU temperature, peak hotspot temperature and average fan speed. Hover to see temperature ranges and per-fan averages and peaks. CSV also includes mean target RPM and sample counts. Curve or mode changes, pauses and normal app exits close a partial interval. History covers the last seven days. Recording stops when the app quits.

## Contributing and credits

See the [contributing guide](CONTRIBUTING.md) for tests and hardware reports.

Headroom uses the [MIT License](LICENSE). The sensor interface, configuration, fan controller and daemon adapt Thijs De Clerck’s [FanCurve](https://github.com/GeneralWaffels/FanCurve), including the [Smart temperature changes](https://github.com/khalil-shao/FanCurve/commit/d582eb6908d7d9478658cc37b58ca53044f721ad). FanCurve credits [Stats](https://github.com/exelban/stats) for the Apple Silicon fan control sequence. Keep the [FanCurve MIT notice](FanCurve-LICENSE.txt) with distributions.
