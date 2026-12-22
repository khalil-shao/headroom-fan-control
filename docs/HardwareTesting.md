# Test Headroom on your Mac · 机型适配实测指南

[English](#english) · [中文](#中文) · [GitHub Issue](https://github.com/khalil-shao/headroom-fan-control/issues/new?template=hardware.md)

## English

Headroom 2.3 targets fan-equipped Apple Silicon Macs running macOS 14 or later, including Mac mini. **You can contribute with just step 1.** A failed check or a missing sensor is worth reporting too.

### 1. Read the sensors

[Download and extract the release](../README.md#download) or [build from source](../README.md#build-and-test). In Terminal, open the folder containing `build/` and run as a normal user:

~~~sh
./build/fancurved sensors
~~~

Save the full output. Check the model, chip, CPU temperature, fan count and each fan’s RPM range. A single fan appears as `Fan 1`. Zero RPM can be normal at idle. A missing GPU reading limits GPU-based testing.

- **Read-only pass** — the last line starts with `Read-only checks passed.` This checks whether Headroom can read the hardware. Fan response and handoff still need separate tests.
- **Error or implausible readings** — stop here and report the output in step 4. Include the expected fan count if you know it.

### 2. Optional — install the matching service

Return all fans to automatic control in any other fan utility and quit it. If you already have the matching Headroom service, select **System Auto**, check that each fan shows **System** and skip installation. For an older service or existing FanCurve files, follow [service replacement instructions](Service.md#compatibility--兼容性).

For a fresh install, review [install-service.sh](../install-service.sh). It installs a privileged background service that writes fan targets. Run each command separately and stop on any error.

~~~sh
./build/fancurved preflight
sudo ./install-service.sh
open build/Headroom.app
~~~

In **Fan Status**, check that the service is updating and every fan shows **System**. If the service is offline, report the installation result and skip curve testing.

### 3. Verify control and return to macOS

1. Choose **Balanced** and **Smart**, then click **Apply Curve**. Use the Mac normally. Balanced starts at 44°C after the configured delay. If it stays cool, mark control as **Untested**. You can finish without a stress test.
2. In **Fan Status**, compare each fan’s actual RPM with its own target. Look for **Fan control → Passed**. A brief return to system control during the first check is expected. Headroom waits for the hotspot to cool before testing handoff. [Verification details](Service.md#hardware-verification--硬件验证)
3. Choose **Copy Hardware Report** and save the text while the curve is active. If an error appears, save the error report before resetting the mode. Stop the test on failure.
4. Select **System Auto**. Confirm **Handoff → Passed** and **System** on every fan. Copy a second report. If control never started, report handoff as **Untested** even if the fans already show **System**.

If the service goes offline or any fan stays manual, quit Headroom from the menu bar and run `./build/fancurved sensors` again. Closing the window keeps Headroom running. If you cannot confirm `auto` on every fan, record the last readings and leave the service installed while investigating. [Removal instructions](Service.md#removal--卸载)

### 4. Share the result

[Open a hardware issue](https://github.com/khalil-shao/headroom-fan-control/issues/new?template=hardware.md). Example title: `[Hardware] Mac mini M4 · macOS 15.4 · read-only`. Paste step 1 output or the saved reports, labelled by stage. Include the release or commit, service source and any exact error. Mark skipped steps **Untested**. Review screenshots and text for personal names and paths before posting.

## 中文

Headroom 2.3 适用于运行 macOS 14 及以上版本、带风扇的 Apple Silicon Mac，包括 Mac mini。**只做第 1 步就能贡献实测结果。** 检测失败、读不到传感器也欢迎反馈。

### 1. 只读检测

[下载并解压发布包](../README.zh-CN.md#下载)，或[从源码构建](../README.zh-CN.md#构建与测试)。在终端进入能看到 `build/` 的目录，用普通用户权限运行：

~~~sh
./build/fancurved sensors
~~~

保存完整输出，核对机型、芯片、CPU 温度、风扇数量和每只风扇的转速范围。单风扇机型只会列出 `Fan 1`。空闲时转速可能为 0。若缺少 GPU 温度，请注明，跳过依赖 GPU 温度的测试。

- **只读通过** — 末行以 `Read-only checks passed.` 开头。此时已确认能读取硬件，实际调速和系统接管还需要单独验证。
- **报错或读数明显异常** — 在这里停止，直接按第 4 步提交输出。如果知道实际风扇数量，也请写上。

### 2. 可选安装配套服务

先在其他调速软件里把所有风扇恢复为系统自动，再退出这些软件。已装配套服务的用户可直接选「系统自动」，确认各风扇均显示「系统」后跳过安装。若装过旧版服务或已有 FanCurve 文件，请先看[服务更换说明](Service.md#compatibility--兼容性)。

首次安装请先查看[安装脚本](../install-service.sh)。它会安装一个以管理员权限设置风扇目标转速的后台服务。逐条执行以下命令，任一步报错就停止并保存输出。

~~~sh
./build/fancurved preflight
sudo ./install-service.sh
open build/Headroom.app
~~~

打开「风扇状态」，确认服务更新时间在刷新，每只风扇都显示「系统」。若显示「服务离线」，请直接反馈安装结果，跳过曲线测试。

### 3. 验证调速和交还系统

1. 选择「均衡」曲线和「智能」温度来源，点击「应用曲线」。照常使用电脑即可。均衡曲线从 44°C 开始调速，还要等设定的启动延迟结束。如果电脑一直很凉，调速填「未测」即可，无需跑压力测试。
2. 在「风扇状态」中，将每只风扇的实际转速和它自己的目标转速对照，查看「调速验证」是否显示「已通过」。首次验证期间短暂切回系统属于正常现象，热点温度降到允许范围后才会自动测试交还。[验证细节](Service.md#hardware-verification--硬件验证)
3. 趁曲线正在调速，点「复制兼容性报告」，把文字保存下来。若出现「控制异常」，停止测试，先复制故障报告，再切回系统自动，以免重置后丢失报错。
4. 选择「系统自动」，确认「系统接管」显示「已通过」，且每只风扇都显示「系统」。再复制一份报告。如果曲线一直没启动，即使风扇显示「系统」，接管也填「未测」。

如果服务离线或仍有风扇显示「手动」，从菜单栏退出 Headroom，再运行 `./build/fancurved sensors`。仅关闭窗口时应用仍在运行。若无法确认每只风扇都显示 `auto`，请保留最后的读数，暂缓卸载服务，先反馈排查。[卸载说明](Service.md#removal--卸载)

### 4. 提交结果

[新建 GitHub 兼容性反馈](https://github.com/khalil-shao/headroom-fan-control/issues/new?template=hardware.md)。标题示例为 `[Hardware] Mac mini M4 · macOS 15.4 · 仅只读检测`。贴上第 1 步的输出或保存的报告，标明各自的测试阶段。补充版本号或提交号、服务来源和报错原文。跳过的项目保留「未测」。发布前检查文字和截图，遮住私人名称和账户路径。
