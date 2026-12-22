# Headroom

[English](README.md)

Headroom 是一款开源的 Apple Silicon Mac 菜单栏风扇调速工具。

## 为什么选择 Headroom？

**让风扇对真正的高温保持敏感，对短暂的温度波动保持克制。**

- **曲线调速默认选「智能」。** 平时主要看 CPU 均温，CPU 或 GPU 局部升温时，就更关注最热的位置。
- **轻量简单，专注风扇调速。** 想从「安静」切到「强冷」，右键点菜单栏图标就能选。
- **按自己的习惯调。** 拖动曲线微调转速，再用最近 7 天的本机记录对比效果。
- **退出后交还系统。** 即使应用崩溃或失去响应，后台服务也会尝试把风扇交还 macOS，并逐只检查是否接管成功。

<img src="docs/dashboard-zh.png" width="648" alt="Headroom 使用模拟数据展示均衡曲线、智能调速、温度平滑和启动延迟">

## 适用机型与验证范围

**实验版本，适用于 Apple Silicon 和 macOS 14 及以上版本。** Headroom 2.3 按硬件能力判断能否安装服务。带风扇的 Apple Silicon Mac 都可以尝试只读检测。无法调速时，可打开应用查看可用的温度与转速读数。

| 机型 | 风扇调速 | 交还 macOS |
| --- | --- | --- |
| MacBookPro18,3 · M1 Pro · macOS 27.2.1 · 双风扇 | 实机通过 | 实机通过 |
| 其他带风扇的 Apple Silicon MacBook Pro、Mac mini、Mac Studio 与 iMac | 开放检测，待实测 | 待实测 |
| 无风扇机型 | 仅监控 | 系统管理散热 |
| Intel Mac | 当前仅提供 arm64 构建 | — |

单风扇、三风扇的目标转速计算已通过模拟测试。全新安装流程仍待实机验证。欢迎在「风扇状态 → 复制兼容性报告」中复制结果，检查内容后粘贴到 [GitHub 兼容性反馈](https://github.com/khalil-shao/headroom-fan-control/issues/new?template=hardware.md)。

想帮忙验证自己的 Mac？请看[机型适配实测指南](docs/HardwareTesting.md#中文)。只做只读检测也能贡献结果，普通用户权限即可。

## 下载

**下载 [Headroom-2.3.1-macOS-arm64.dmg](https://github.com/khalil-shao/headroom-fan-control/releases/download/v2.3.1/Headroom-2.3.1-macOS-arm64.dmg)**

### 安装与首次打开

1. 把 **Headroom** 拖进 **Applications（应用程序）**，然后从「应用程序」打开它。

   **如果看到「未打开“Headroom”」**，请点「完成」。Headroom 使用临时签名，未经 Apple 公证。确认应用来自本项目的 GitHub Releases 且你信任该版本后，按以下步骤打开：

   1. 打开「系统设置」→「隐私与安全性」，向下滚动到「安全性」。
   2. 找到 Headroom 的拦截提示，点击 **「仍要打开」**。
   3. 按提示使用触控 ID 或输入密码，再点「打开」。

2. 在支持调速的 Mac 上，先退出其他风扇控制软件，再点「安装服务」并授权。初始模式为「系统自动」。只看温度和转速可选「仅监控」，以后右键点击菜单栏图标，选择「安装风扇服务…」即可补装。

已有后台服务会保留。要升级服务并使用 2.3.1 的睡眠唤醒修复，请按[服务更换说明](docs/Service.md)操作。

## 构建与测试

Headroom 使用 Swift 和 AppKit 开发。安装带 Swift 和 macOS SDK 的 Xcode 或命令行工具。在已登录桌面的 Mac 上，从仓库根目录执行以下命令。

```sh
./build.sh check
./build.sh
```

测试使用模拟读数、独立偏好设置与临时文件。构建产物为 `build/Headroom.app` 和 `build/fancurved`。这两个命令均可用普通用户权限执行。

构建后执行 `./Tools/package.sh` 可在 `build/` 下生成 DMG。

## 从源码构建后第一次使用

1. 在适配机型上运行 `./build/fancurved sensors` 只读检查传感器。确认各风扇均有合理的最低、最高转速。退出其他风扇调速应用。
2. **首次安装服务**时，先查看[安装脚本](install-service.sh)，再运行 `sudo ./install-service.sh`。后台通过管理员权限写入风扇控制器，初始模式为「系统自动」。遇到已有的 FanCurve 服务或配置时，脚本会停止。
3. Headroom 2.3 需要配套的后台服务来验证调速和系统接管。从 FanCurve 或旧版 Headroom 服务升级时，请先查看[服务更换说明](docs/Service.md)。
4. 打开 `build/Headroom.app`，点「风扇状态」核对服务与各风扇。首次安装已预选「均衡」曲线和「智能」温度来源。预览后点「应用曲线」开始调速。

首次按曲线调速时，服务会核对每只风扇的控制模式、目标转速和实际转速。温度允许时，系统会短暂接管一次以验证交还流程。调速验证失败后，服务会尝试交还系统，暂停手动调速。请先查看「风扇状态」，再选「系统自动」重置故障后重试。[验证细节](docs/Service.md)

**退出 Headroom 会将风扇交还 macOS。** 关掉窗口后，菜单栏应用会继续调速。重新打开应用时恢复上次应用的模式。 更换控制器或卸载时，先切回「系统自动」，在「风扇状态」里确认各风扇均显示「系统」。[服务路径与卸载说明](docs/Service.md)

## 调速与记录

- 左键点菜单栏图标打开编辑器。右键菜单可直接应用安静、均衡、强冷、极速冷、全速或自定义曲线。
- 拖动节点调速，悬停查看读数，双击空白处加点。右键点节点可微调或移除。选中节点后，左右键调温度，上下键调转速，回车精确输入。用 ⌘Z 和 ⇧⌘Z 撤销、重做。灰色虚线显示已应用曲线。
- 智能模式在轻负载时主要参考 CPU 平均温度，局部温差增大时逐步提高 CPU 或 GPU 热点的权重。它对两个调速比例加权，所以橙点可能偏离曲线。原始热点达到紧急阈值时，风扇跳过平滑和启动延迟，直接请求全速。
- 输入调速百分比或风扇 1 的 RPM，两个数值会联动。图表纵轴以风扇 1 为准，悬停可以查看每只风扇的目标。0% 代表各自最低运行转速，100% 代表各自最高转速。输入 0 RPM 可在首个运行点以下交给系统控制。「全速」预设从空闲启动时仍遵循启动延迟。
- 曲线名旁的「…」可以另存、更新、重命名、删除或导入导出 JSON。JSON 保存名称和控制点，温度来源、平滑、延迟和紧急温度为共用设置。
- 按 ⌘, 打开设置，可切换简体中文和 English，配置登录启动、菜单栏读数、采样间隔、节点步长和电源切换规则。应用运行并处于曲线控制时，电源变化才会触发切档，手动切档优先到下次电源变化。

开启记录时，应用每秒读取一次，默认每 5 秒汇总保存到本机，保留最近 7 天。蓝线是 CPU 均温，橙线是区间内的芯片热点峰值，右轴显示风扇均速。悬停可查看温度均值与范围、每只风扇的均速和峰值。CSV 还包含各风扇的目标均速和采样次数。切换曲线或控制状态、暂停记录及退出应用时会提前保存已有样本。退出后记录暂停。

## 参与开发与致谢

[贡献指南](CONTRIBUTING.md)介绍了如何测试和反馈机型适配情况。

Headroom 使用 [MIT 许可证](LICENSE)。传感器、调速逻辑、配置和后台服务改编自 Thijs De Clerck 的 [FanCurve](https://github.com/GeneralWaffels/FanCurve)，包含[智能温度策略](https://github.com/khalil-shao/FanCurve/commit/d582eb6908d7d9478658cc37b58ca53044f721ad)。FanCurve 的 Apple Silicon 风扇控制流程参考了 [Stats](https://github.com/exelban/stats)。分发时请一并保留 [FanCurve 的原始 MIT 声明](FanCurve-LICENSE.txt)。
