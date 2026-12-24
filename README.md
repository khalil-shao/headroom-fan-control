# Headroom

[简体中文](README.zh-CN.md)

Headroom is an open-source menu bar fan controller for Apple Silicon Macs.

## Why choose Headroom?

**Fans that respond to real heat and stay steady through brief temperature spikes.**

- **Smart by default.** In Curve Mode, Headroom gives CPU and GPU hot spots more weight as they rise above the CPU average, so you don’t have to pick a sensor.
- **Lightweight and focused on fan control.** Right-click the menu bar icon to switch from Quiet to Performance.
- **Tune it to your liking.** Drag points on the curve, then compare temperatures and fan speeds across seven days of local history.
- **Hand control back to macOS.** When Headroom quits, crashes or stops responding, the service tries to return control to macOS and checks each fan to confirm the handoff.

<img src="docs/dashboard-en.png" width="648" alt="Headroom showing a Balanced curve and Smart temperature control with sample readings">

## Hardware and status

**Experimental release for Apple Silicon and macOS 14+.** Headroom checks hardware capabilities at installation. Any fan-equipped Apple Silicon Mac can try the read-only check. Open the app to monitor available sensors even if fan control is unavailable.

| Mac | Fan control | Return to macOS |
| --- | --- | --- |
| MacBookPro18,3 · M1 Pro · macOS 27.2.1 · two fans | Verified on hardware | Verified on hardware |
| Other fan-equipped Apple Silicon MacBook Pro, Mac mini, Mac Studio and iMac models | Eligible for detection, awaiting hardware reports | Awaiting hardware reports |
| Fanless Macs | Monitoring only | macOS manages cooling |
| Intel Macs | Outside the arm64 build | — |

Single- and three-fan calculations have passed simulation. A clean install on a new Mac still needs testing. To share results, open **Fan Status → Copy Hardware Report**, review the text and paste it into a [hardware report](https://github.com/khalil-shao/headroom-fan-control/issues/new?template=hardware.md).

Want to test your Mac? Follow the [hardware testing guide](docs/HardwareTesting.md). The read-only check needs no administrator access.

## Download

**[Download the latest Headroom DMG](https://github.com/khalil-shao/headroom-fan-control/releases/latest)**

### Installation and first launch

1. Drag **Headroom** into **Applications**, then open it from there.

   **If macOS says “Headroom” was not opened**, click **Done**. Headroom is ad hoc signed and has no Apple notarization. If you downloaded it from this project's GitHub Releases and trust the build, follow these steps.

   1. Open **System Settings → Privacy & Security** and scroll down to **Security**.
   2. Find the message about Headroom and click **Open Anyway**.
   3. Use Touch ID or enter your password if prompted, then click **Open**.

2. On supported Macs, quit other fan controllers and choose **Install Service** to authorize fan control. The service starts in **System Auto**. Choose **Monitoring only** to skip installation. To install later, right-click the menu bar icon and choose **Install Fan Service…**.

Updating the app keeps the existing background service. To enable smoother fan speed changes in 0.2.4, follow the [service replacement guide](docs/Service.md) and install the bundled service.

## Build and test

Headroom is built with Swift and AppKit. Use Xcode or the Command Line Tools with Swift and the macOS SDK. Run from the repository root in a logged-in macOS session.

```sh
./build.sh check
./build.sh
```

The tests use simulated sensors, isolated preferences and temporary files. The build produces `build/Headroom.app` and `build/fancurved`. Both commands run as your normal user.

Run `./Tools/package.sh` after building to create the DMG in `build/`.

## First run from source

1. Run `./build/fancurved sensors` to inspect temperatures and fan limits. Check that all fans report plausible minimum and maximum speeds. Quit other fan controllers.
2. For a **fresh installation**, review [the installer](install-service.sh) and run `sudo ./install-service.sh`. This installs a root launch daemon for fan writes and starts in **System Auto**. The installer stops if it detects existing FanCurve files or a running service.
3. Headroom requires the matching service to verify fan response and handoff. If upgrading from FanCurve or an earlier Headroom service, see [service replacement](docs/Service.md) before installation.
4. Open `build/Headroom.app`. Click **Fan Status** to check the service and each fan. A fresh install preselects the **Balanced** curve and **Smart** temperature source. Preview the curve, then click **Apply Curve** to start control.

When the curve first takes control, the service checks each fan’s mode, target and measured RPM. It briefly returns control to macOS to verify handoff when temperatures allow. A failed control check triggers a handoff and pauses manual writes. Check **Fan Status**, then select **System Auto** to reset the failure before trying again. [Verification details](docs/Service.md)

**Quit Headroom to return the fans to macOS.** Closing the window keeps Headroom active in the menu bar. Opening the app again resumes the last applied mode. Select **System Auto** and verify all fans show **System** before switching controllers or uninstalling. [Service paths and removal](docs/Service.md)

## Controls

- Click the menu bar icon to edit. Right-click to apply Quiet, Balanced, Performance, Turbo Cooling, Full Speed or a saved curve immediately.
- Drag points, double-click to add one, or use arrow keys for fine adjustments. Press Return for numeric input. Undo and redo with ⌘Z and ⇧⌘Z. The dashed line is the active curve.
- Smart follows the CPU average during light work and blends in the hottest CPU or GPU reading as the gap grows. It blends speed percentages, so the orange dot may sit off the line. A raw hotspot at the critical threshold bypasses smoothing and startup delay.
- Edit the percentage or the equivalent Fan 1 RPM. The chart uses Fan 1 RPM. Hover over the curve to see each fan’s speed. At 0% each fan runs at its minimum, at 100% each reaches its own maximum. Enter 0 RPM for automatic control below the first running point. Starting from idle respects the delay, including the Full Speed preset.
- Use the menu beside the curve to save, import or export points as JSON. Smoothing (1–12 s, default 9 s; rising time constant is one-third of cooling), start delay (0–20 s, default 10 s on a 2 s control tick), temperature source and the critical threshold are shared across curves. Existing configs with legacy values (up to 20 s smoothing / 60 s delay) remain active until that control is adjusted and applied.
- In Settings, switch between English and Simplified Chinese, choose power-source rules or pause local history. Power rules act on a power change in curve mode while the app is open.

While recording, Headroom samples once a second and saves a local summary every five seconds by default. The chart shows mean CPU temperature, peak hotspot temperature and average fan speed. Hover to see temperature ranges and per-fan averages and peaks. CSV also includes mean target RPM and sample counts. Curve or mode changes, pauses and normal app exits close a partial interval. History covers the last seven days. Recording stops when the app quits.

## Contributing and credits

See the [contributing guide](CONTRIBUTING.md) for tests and hardware reports.

Headroom uses the [MIT License](LICENSE). The sensor interface, configuration, fan controller and daemon adapt Thijs De Clerck’s [FanCurve](https://github.com/GeneralWaffels/FanCurve), including the [Smart temperature changes](https://github.com/khalil-shao/FanCurve/commit/d582eb6908d7d9478658cc37b58ca53044f721ad). FanCurve credits [Stats](https://github.com/exelban/stats) for the Apple Silicon fan control sequence. Keep the [FanCurve MIT notice](FanCurve-LICENSE.txt) with distributions.
