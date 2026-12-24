# Service and data · 后台服务与数据

[English guide](../README.md) · [中文说明](../README.zh-CN.md)

Headroom reads sensors as the logged-in user. A root launch daemon checks for configuration changes every two seconds, maps the curve percentage to each fan’s RPM range through AppleSMC and publishes its status. The installing user owns the configuration directory. The service requires a live Headroom session to run the saved curve.

Headroom 以当前用户身份读取传感器。后台服务每两秒检查配置是否变化，通过 AppleSMC 按各风扇的转速范围分别计算目标并写入状态。配置目录归安装服务的用户所有。服务只在 Headroom 应用运行且有响应时执行已保存的曲线。

## Returning control to macOS · 退出与系统接管

The menu bar app holds a file lock and refreshes its timestamp. On quit, crash or forced termination the lock is released. The service checks every two seconds. A missing lock or a heartbeat older than 15 seconds triggers a handoff, including when the app is suspended. The service checks each fan’s mode and retries if needed. Once released, it waits for a new session. Opening the app again or resuming the heartbeat restores the saved mode and its startup delay. Closing the window keeps the app running.

菜单栏应用在运行时持有文件锁，并定期更新时间戳。正常退出、崩溃或强制结束时，系统会释放文件锁。后台每两秒检查一次，发现锁已释放或超过 15 秒没有更新时，尝试交还 macOS，核对各风扇模式并在失败时重试。交还成功后，服务等待应用重新连接。重新打开应用或恢复响应后，会恢复上次已应用的模式和启动延迟。只关闭窗口时应用仍在运行。

## Hardware verification · 硬件验证

Run `./build/fancurved sensors` as a normal user for a read-only report. The installer runs `./build/fancurved preflight`, which also requires automatic control. Both checks need a CPU temperature, plausible fan limits and RPM readings, and supported mode and target formats for every fan. GPU control requires an available GPU reading.

普通用户可执行 `./build/fancurved sensors` 查看只读报告。安装脚本执行的 `./build/fancurved preflight` 还要求风扇处于系统自动模式。两项检查均要求 CPU 温度可用，所有风扇的转速、范围和控制接口可用。使用 GPU 温度调速时还需能读取 GPU 温度。

On each two-second tick the service checks the previous request. Two consecutive matches verify control. Two consecutive mode or target mismatches (over 50 RPM), six consecutive speed misses, or a write failure trigger a return to macOS. For spin-up, measured RPM may match any of the three most recent targets within 200 RPM or 10%, whichever is greater. The first handoff test waits for the hotspot to fall below both 85°C and the critical threshold minus 5°C. A pending handoff is retried. Select System Auto and wait for confirmation before retrying a failed curve.

服务每两秒核对上一轮指令，连续两轮符合要求即通过调速验证。模式或目标异常连续两轮（目标误差超过 50 RPM）、实际转速连续六轮偏差过大或写入失败时，服务尝试交还系统。考虑风扇加减速延迟，实际转速可匹配最近三轮目标中的任意一个，允许偏差取 200 RPM 和目标值 10% 中较大者。首次接管测试会等到热点低于 85°C 且低于紧急阈值至少 5°C 时执行。交还过程未完成时服务会重试。调速失败后，选择「系统自动」并等待确认后再试。

Before sleep the service requests automatic control and discards previous samples. During a detected maintenance wake it leaves control with macOS. After full wake or confirmed handoff, ordinary control waits four seconds before the configured startup delay. Critical cooling bypasses both delays. A speed mismatch permits one automatic retry per curve session after a confirmed handoff. A second stall, rejected command or failed write requires a reset through System Auto.

睡眠前服务会尝试交还系统并清空旧采样，检测到后台唤醒时由 macOS 控制。正常唤醒或确认交还后，普通调速先等 4 秒，再按配置执行启动延迟。紧急全速会跳过这两段等待。每次启用曲线期间，非紧急状态下首次转速持续异常允许在确认交还后自动重试一次。再次异常、指令被拒或写入失败时，需切换到「系统自动」重置。

## Compatibility · 兼容性

If you installed the DMG in Applications, use `/Applications/Headroom.app/Contents/Helpers/fancurved sensors` for the `./build/fancurved sensors` checks below. Keep the app in Applications until you finish the checks.

通过 DMG 安装到「应用程序」的用户，请将下文的 `./build/fancurved sensors` 换成 `/Applications/Headroom.app/Contents/Helpers/fancurved sensors`。完成检测后再移除旧版应用。

Headroom uses the same file locations and launchd label as FanCurve. Use the Headroom service, app and curves together. For an upgrade, first select System Auto in the old app and verify that every fan has returned to automatic control. Back up your configuration, quit the old app and remove its service using its own removal instructions. Move the old configuration directory to a backup before running the fresh installer.

Headroom 沿用 FanCurve 的文件位置与服务名。应用、服务和曲线需要配套使用。升级时，在旧应用选择系统自动，核对所有风扇都已交还系统。备份配置后退出旧应用，按原项目说明卸载旧服务，移走旧配置目录后再运行安装脚本。

For each fan, the target is `min + (max − min) × percent / 100`, rounded to the nearest RPM. A point with `"percent": null` requests system control. The first numeric point defines the start temperature. After activation, the controller ramps toward minimum speed in the 3°C cooldown band and returns control to macOS below it. Temperature smoothing defaults to 9 s (editable 1–12 s, rising time constant is 1/3 of cooling) and start delay defaults to 10 s (editable 0–20 s, evaluated on the 2 s daemon tick). Existing configurations with legacy values up to 20 s smoothing or 60 s start delay remain active until that slider is adjusted and applied. Critical temperature immediately requests every fan’s maximum. Invalid readings or a failed write trigger a handoff to macOS.

每只风扇的目标转速为 `最低转速 +（最高转速 − 最低转速）× 百分比 / 100`，四舍五入到整数 RPM。曲线中的 `"percent": null` 表示系统自动。首个数值点决定启动温度。启动后降温时，在启动温度以下 3°C 范围内逐步降至最低转速，低于该范围时交还 macOS。温度平滑默认 9 秒（界面可调 1–12 秒，升温时间常数为降温的 1/3），启动延迟默认 10 秒（界面可调 0–20 秒，按后台 2 秒采样周期判定）。已有配置中旧版遗留的较大数值（平滑 ≤ 20 秒、延迟 ≤ 60 秒）会继续保留并生效，直到在界面中调整对应滑块并应用。达到紧急温度会立即请求各风扇全速。读数异常或写入失败时，服务会尝试交还系统控制。

After the first curve target, the service limits changes according to the raw CPU/GPU hotspot. The fan with the widest RPM range sets the pace for the shared percentage. Full Speed requests 100% once the startup delay expires. Critical cooling always takes priority. Handoff clears the previous target.

接管后，服务从第二次调速开始，根据 CPU 和 GPU 中最高的原始温度限制目标转速的变化。多只风扇共用一个调速比例，按转速范围最宽的风扇计算变化上限。「全速」预设在启动延迟结束后直接请求 100%。紧急全速始终优先。交还系统时清除上次目标。

| Hotspot · 热点 | Rise · 每秒最多升速 | Fall · 每秒最多降速 |
| --- | ---: | ---: |
| < 80°C | 60 RPM | 50 RPM |
| 80°C ≤ T < 85°C | 90 RPM | 50 RPM |
| 85°C ≤ T < 90°C | 120 RPM | 70 RPM |
| ≥ 90°C | Unlimited · 无限制 | 100 RPM |

| Component · 组件 | Location · 位置 |
| --- | --- |
| Service · 服务 | `/Library/PrivilegedHelperTools/fancurved` |
| Launch daemon · 启动项 | `/Library/LaunchDaemons/local.fancurve.daemon.plist` |
| Curve · 曲线 | `/Library/Application Support/FanCurve/config.json` |
| Service status · 状态 | `/Library/Application Support/FanCurve/status.json` |
| App session · 应用运行状态 | `/Library/Application Support/FanCurve/Headroom.session` |
| Local history · 历史记录 | `~/Library/Application Support/Breeze/history.sqlite` |
| Preferences and saved curves · 偏好与曲线库 | `local.breeze.fans` |

The Breeze names preserve data from earlier versions. Use **Fan Status** to compare the service update time, target speed, actual speeds and control modes. If the service is offline, the app cannot confirm a handoff. The following checks only read state.

旧版的 Breeze 路径用于沿用历史数据。请在「风扇状态」核对服务更新时间、目标转速、实际转速和控制模式。服务离线时，界面无法确认是否已经交还控制权。以下命令只读取状态。

```sh
launchctl print system/local.fancurve.daemon
./build/fancurved sensors
```

## Removal · 卸载

Choose **System Auto** and wait until all fans show **System** in Fan Status. Disable **Open at Login** if enabled. Quit Headroom. If the service predates Headroom or is shared, leave it installed and use its original maintenance instructions.

先选择「系统自动」，等「风扇状态」中所有风扇均显示「系统」。如已启用「登录时启动」，先关闭它。退出 Headroom。若服务来自原有安装或仍与其他应用共用，请保留服务，按原项目说明维护。

**Only for a dedicated service installed with this repository.** Stop it first. Continue only after a successful stop and a sensor check showing `auto` for all fans.

**仅适用于由本仓库安装、供 Headroom 独用的服务。** 先停止服务。确认停止成功且下方检查中所有风扇均显示 `auto` 后，再继续卸载。

```sh
sudo launchctl bootout system/local.fancurve.daemon
./build/fancurved sensors
```

Remove the two installed files. The last command moves the shared configuration to a uniquely named backup so a fresh installation can proceed. History and preferences stay in place.

以下命令移除两个服务文件，并将配置目录改名备份，方便以后重新安装。历史记录和个人偏好仍保存在本机。

```sh
sudo rm /Library/LaunchDaemons/local.fancurve.daemon.plist /Library/PrivilegedHelperTools/fancurved
sudo mv -n "/Library/Application Support/FanCurve" "/Library/Application Support/FanCurve.backup-$(date +%Y%m%d-%H%M%S)"
```

For an upgrade, replace the app in Applications, open the new version, install its bundled service and reapply your curve. For removal, move Headroom to the Trash.

升级时，替换「应用程序」中的 Headroom，打开新版应用，安装自带的服务并重新应用曲线。若要卸载，将 Headroom 移入废纸篓。
