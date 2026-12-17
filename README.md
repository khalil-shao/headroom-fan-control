# Headroom

[简体中文](README.zh-CN.md)

A menu bar fan controller for the dual-fan M1 Pro MacBook Pro. Draw a temperature-to-RPM curve, compare it with the active curve, and choose how quickly the fans respond. Built with Swift and AppKit.

<img src="docs/dashboard-en.png" width="648" alt="Headroom showing a Balanced curve and Smart temperature control with sample readings">

## Hardware and status

**Experimental source release.** The build targets Apple Silicon and macOS 14 or later. The service installer accepts **MacBookPro18,3** only. Run `sysctl -n hw.model` to check your model.

The interface has been used on an M1 Pro with a Smart-enabled FanCurve service. The bundled service has been built and tested with simulated readings and read-only sensor queries. Fresh installation and hardware writes with this build still need verification. Local builds use ad hoc signing.

## Build and test

Use Xcode or the Command Line Tools with Swift and the macOS SDK. Run from the repository root in a logged-in macOS session.

```sh
./build.sh check
./build.sh
```

The tests use simulated sensors, isolated preferences and temporary files. The build produces `build/Headroom.app` and `build/fancurved`. Both commands run as your normal user.

## First run

1. Run `./build/fancurved sensors` to inspect temperatures and fan limits. Check that both fans report plausible minimum and maximum speeds. Quit other fan controllers.
2. For a **fresh installation**, review [the installer](install-service.sh) and run `sudo ./install-service.sh`. This installs a root launch daemon for fan writes and starts in **System Auto**. The installer stops if it detects existing FanCurve files or a running service.
3. If you already use a [compatible service](docs/Service.md), keep it and skip the installer. Check compatibility before sharing an older configuration.
4. Open `build/Headroom.app`. Click **Fan Status** to check the service and both fans. Preview **Balanced** with **Smart**, then click **Apply Curve** when ready.

**Quitting the app leaves the service running.** Select **System Auto** and verify both fans show **System** before switching controllers or uninstalling. [Service paths and removal](docs/Service.md)

## Controls

- Click the menu bar icon to edit. Right-click to apply Quiet, Balanced, Performance, Full Speed or a saved curve immediately.
- Drag points, double-click to add one, or use arrow keys for fine adjustments. Press Return for numeric input. Undo and redo with ⌘Z and ⇧⌘Z. The dashed line is the active curve.
- Smart follows the CPU average during light work and blends in the hottest CPU or GPU reading as the gap grows. It blends RPM targets, so the orange dot may sit off the line. A raw hotspot at the critical threshold bypasses smoothing and startup delay.
- Both fans share one target. Full Speed uses the lower of the two hardware maxima. The spin-up delay still applies when starting from idle.
- Use the menu beside the curve to save, import or export points as JSON. Smoothing, delay, temperature source and the critical threshold are shared across curves.
- In Settings, switch between English and Simplified Chinese, choose power-source rules or pause local history. Power rules act on a power change in curve mode while the app is open.

History is stored locally. The default interval is 10 seconds, with periodic pruning after seven days. Filter by time and curve before exporting CSV.

## Contributing and credits

See the [contributing guide](CONTRIBUTING.md) for tests and hardware reports.

Headroom uses the [MIT License](LICENSE). The sensor interface, configuration, fan controller and daemon adapt Thijs De Clerck’s [FanCurve](https://github.com/GeneralWaffels/FanCurve), including the [Smart temperature changes](https://github.com/khalil-shao/FanCurve/commit/d582eb6908d7d9478658cc37b58ca53044f721ad). FanCurve credits [Stats](https://github.com/exelban/stats) for the Apple Silicon fan control sequence. Keep the [FanCurve MIT notice](FanCurve-LICENSE.txt) with distributions.
