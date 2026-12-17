# Service and data · 后台服务与数据

[English guide](../README.md) · [中文说明](../README.zh-CN.md)

Headroom reads sensors as the logged-in user. A root launch daemon checks for configuration changes every two seconds, applies a shared target through AppleSMC and publishes its status. The installing user owns the configuration directory. The service can keep applying the last curve after logout.

Headroom 以当前用户身份读取传感器。后台服务每两秒检查配置是否变化，通过 AppleSMC 调整两只风扇的共同目标转速并写入状态。配置目录归安装服务的用户所有。注销后，后台仍可能继续使用已应用的曲线。

## Compatibility · 兼容性

The service and file paths are shared with FanCurve. The tested service comes from [the Smart branch](https://github.com/khalil-shao/FanCurve/commit/d582eb6908d7d9478658cc37b58ca53044f721ad). Older builds may reject the `smart` source. Check the installed version before applying changes. Run only one controller at a time.

Headroom 与 FanCurve 共用服务和配置。实机使用的是上面链接的 Smart 版本。旧版可能无法识别 `smart` 温度来源，请先核对服务版本。同时只运行一个风扇控制器。

| Component · 组件 | Location · 位置 |
| --- | --- |
| Service · 服务 | `/Library/PrivilegedHelperTools/fancurved` |
| Launch daemon · 启动项 | `/Library/LaunchDaemons/local.fancurve.daemon.plist` |
| Curve · 曲线 | `/Library/Application Support/FanCurve/config.json` |
| Service status · 状态 | `/Library/Application Support/FanCurve/status.json` |
| Local history · 历史记录 | `~/Library/Application Support/Breeze/history.sqlite` |
| Preferences and saved curves · 偏好与曲线库 | `local.breeze.fans` |

The Breeze names preserve data from earlier versions. Use **Fan Status** to compare the service update time, target speed, actual speeds and control modes. If the service is offline, the app cannot confirm a handoff. The following checks only read state.

旧版的 Breeze 路径用于沿用历史数据。请在「风扇状态」核对服务更新时间、目标转速、实际转速和控制模式。服务离线时，界面无法确认是否已经交还控制权。以下命令只读取状态。

```sh
launchctl print system/local.fancurve.daemon
./build/fancurved sensors
```

## Removal · 卸载

Choose **System Auto** and wait until both fans show **System** in Fan Status. Disable **Open at Login** if enabled. Quit Headroom and move the app to the Trash. If the service predates Headroom or is shared, leave it installed and use its original maintenance instructions.

先选择「系统自动」，等「风扇状态」中两只风扇均显示「系统」。如已启用「登录时启动」，先关闭它。退出 Headroom，将应用移入废纸篓。若服务来自原有安装或仍与其他应用共用，请保留服务，按原项目说明维护。

**Only for a dedicated service installed with this repository.** Stop it first. Continue only after a successful stop and a sensor check showing `auto` for both fans.

**仅适用于由本仓库安装、供 Headroom 独用的服务。** 先停止服务。确认停止成功且下方检查中两只风扇均显示 `auto` 后，再继续卸载。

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
