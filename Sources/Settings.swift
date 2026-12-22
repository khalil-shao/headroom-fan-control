import AppKit
import IOKit.ps
import ServiceManagement

enum PowerKind: String {
    case plugged, battery

    var label: String { self == .plugged ? tr("外接电源") : tr("电池供电") }

    static func read() -> PowerKind? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return nil }
        switch type as String {
        case "AC Power": return .plugged
        case "Battery Power": return .battery
        default: return nil
        }
    }
}

struct PowerRules {
    var previous: PowerKind?
    var pending: PowerKind?
    private var lastRead = -TimeInterval.infinity

    mutating func shouldRead(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard uptime - lastRead > 4 else { return false }
        lastRead = uptime
        return true
    }

    // Only a change of power source triggers a rule. A manual choice wins until the next transition.
    mutating func changed(to source: PowerKind?, ready: Bool) -> PowerKind? {
        guard let source else { return nil }
        if let previous, previous != source { pending = source }
        previous = source
        guard ready else { return nil }
        defer { pending = nil }
        return pending
    }
}

extension Panel {
    @objc func openSettings() {
        NSApp.activate(ignoringOtherApps:true)
        settings.show()
    }
    @objc func openDiagnostics() {
        NSApp.activate(ignoringOtherApps:true)
        diagnostics.show()
    }

    func detectPower(_ source: PowerKind?, online: Bool) {
        let ready = online && canApply(loaded?.source ?? .smart) && !dirty && !(window.firstResponder is NSTextView) && NSApp.modalWindow == nil
        guard let newSource = powerRules.changed(to:source, ready:ready),
              let name = preferences.string(forKey:newSource.rawValue),
              let points = profiles[name], var draft = loaded, draft.enabled else { return }
        if draft.points == points { return }
        draft.points = points
        editingName = name
        commit(draft)
    }

    var historySeconds: Int {
        let seconds = preferences.integer(forKey: "historySeconds")
        if Preferences.sampleIntervals.contains(seconds) { return seconds }
        let legacyIntervals = [10, 5, 30, 60]
        if let index = preferences.object(forKey: "intervalIndex") as? Int, legacyIntervals.indices.contains(index) {
            return legacyIntervals[index]
        }
        return 5
    }

    func scheduleRefresh() {
        timer?.invalidate()
        let options = Preferences.refreshIntervals
        let seconds = options[preferences.integerOption("refreshIndex", among: options)]
        let tick = recording ? 1 : seconds
        var elapsed = 0
        let clock = Timer(timeInterval: Double(tick), repeats: true) { [weak self] _ in
            guard let self else { return }
            elapsed += tick
            let updateUI = elapsed >= seconds
            if updateUI { elapsed = 0 }
            self.refresh(sampleHistory: self.recording, updateUI: updateUI)
        }
        clock.fireDate = Date().addingTimeInterval(Double(tick))
        clock.tolerance = 0.1
        RunLoop.main.add(clock, forMode: .common)
        timer = clock
    }
}

extension UserDefaults {
    func integerOption<T>(_ key:String, among options:[T]) -> Int {
        let index = integer(forKey:key)
        return options.indices.contains(index) ? index : 0
    }
}

class AuxiliaryWindow: NSObject {
    unowned let owner: Panel
    let window: BreezeWindow

    init(panel: Panel, title: String, height: CGFloat, autosaveName: String) {
        owner = panel
        window = BreezeWindow(contentRect: NSRect(x: 0, y: 0, width: 490, height: height),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.title = title
        window.titlebarAppearsTransparent = true
        window.center()
        #if !CHECK
        window.setFrameAutosaveName(autosaveName)
        #endif
    }

    func place(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        let page = window.contentView!
        view.frame = NSRect(x: x, y: page.bounds.height - y - height, width: width, height: height)
        page.addSubview(view)
    }

    func divider(_ y: CGFloat) {
        let box = NSBox()
        box.boxType = .separator
        place(box, 26, y, 438, 1)
    }

    func label(_ text: String, _ y: CGFloat, bold: Bool = false) {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: bold ? 14 : 13, weight: bold ? .semibold : .regular)
        place(field, 26, y, 218, 23)
    }
}

final class Preferences: AuxiliaryWindow, NSWindowDelegate {
    static var displayOptions: [String] {
        [tr("热点温度"), tr("风扇均速"), tr("温度和转速"), tr("仅图标"), tr("调速温度"), tr("各风扇转速")]
    }
    static let refreshIntervals = [2,1,5]
    static let sampleIntervals = [5,10,30,60]
    static let dragSteps = [50,10,100,200]
    private let language = NSPopUpButton()
    private let login = NSSwitch()
    private let record = NSSwitch()
    private let display = NSPopUpButton()
    private let refresh = NSPopUpButton()
    private let interval = NSPopUpButton()
    private let drag = NSPopUpButton()
    private let plugged = NSPopUpButton()
    private let battery = NSPopUpButton()
    private var defaults: UserDefaults { owner.preferences }

    init(panel: Panel) {
        super.init(panel: panel, title: tr("Headroom 设置"), height: 506, autosaveName: "BreezeSettings")
        window.delegate = self
        layoutControls()
    }

    func layoutControls() {
        window.title = tr("Headroom 设置")
        window.contentView?.subviews.forEach { $0.removeFromSuperview() }
        label(tr("常规"), 14, bold: true)
        row(tr("登录时启动"), login, 44)
        login.action = #selector(changeLogin)
        login.target = self
        row(tr("菜单栏显示"), display, 84)
        popup(display, Self.displayOptions)
        row(tr("实时读数刷新"), refresh, 124)
        popup(refresh, Self.refreshIntervals.map { tr("%d 秒", $0) })
        row(tr("保存本机运行记录"), record, 164)
        record.target = self
        record.action = #selector(changeRecording)
        row(tr("记录间隔"), interval, 204)
        popup(interval, Self.sampleIntervals.map { tr("%d 秒", $0) })

        row(tr("语言"), language, 244)
        popup(language, AppLanguage.allCases.map(\.label))
        divider(290)
        label(tr("调速偏好"), 309, bold: true)
        row(tr("拖动节点的转速步长"), drag, 339)
        popup(drag, Self.dragSteps.map { "\($0) RPM" })
        row(tr("接入电源时"), plugged, 379)
        row(tr("改用电池时"), battery, 419)
        let help = NSTextField(labelWithString: tr("使用曲线控制时，切换电源会应用对应的曲线。"))
        help.font = .systemFont(ofSize: 12)
        help.textColor = .secondaryLabelColor
        place(help, 26, 465, 438, 22)
        sync()
    }

    private func row(_ title: String, _ control: NSControl, _ y: CGFloat) {
        label(title, y + 6)
        control.setAccessibilityLabel(title)
        if control is NSSwitch { place(control, 416, y, 44, 28) }
        else { place(control, 244, y, 220, 29) }
    }

    private func popup(_ button:NSPopUpButton, _ values:[String]) {
        button.removeAllItems()
        button.addItems(withTitles:values)
        button.target = self
        button.action = #selector(change(_:))
    }

    func show() {
        sync()
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        sync()
    }

    func sync() {
        language.selectItem(at: AppLanguage.allCases.firstIndex(of: AppLanguage.current) ?? 0)
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        record.state = owner.recording ? .on : .off
        interval.isEnabled = owner.recording
        display.selectItem(at:defaults.integerOption("displayMode",among:Self.displayOptions))
        refresh.selectItem(at:defaults.integerOption("refreshIndex",among:Self.refreshIntervals))
        interval.selectItem(at: Self.sampleIntervals.firstIndex(of: owner.historySeconds) ?? 0)
        drag.selectItem(at:defaults.integerOption("dragIndex",among:Self.dragSteps))
        for (button,source) in [(plugged,PowerKind.plugged),(battery,PowerKind.battery)] {
            popup(button,[tr("沿用当前")] + owner.names.map(Library.label))
            if let key = defaults.string(forKey:source.rawValue), let i = owner.names.firstIndex(of:key) {
                button.selectItem(at:i+1)
            }
        }
    }

    @objc private func changeLogin() { owner.loginSwitch(); sync() }
    @objc private func changeRecording() { owner.toggleHistory() }

    @objc private func change(_ sender:NSPopUpButton) {
        let i = sender.indexOfSelectedItem
        guard i >= 0 else { return }
        switch sender {
        case language:
            owner.setLanguage(AppLanguage.allCases[i])
            return
        case display:
            owner.displayMode = i
            defaults.set(i,forKey:"displayMode")
        case refresh:
            defaults.set(i,forKey:"refreshIndex")
            owner.scheduleRefresh()
        case interval:
            owner.flushHistory()
            defaults.set(Self.sampleIntervals[i], forKey: "historySeconds")
        case drag:
            defaults.set(i,forKey:"dragIndex")
            owner.graph.rpmStep = Double(Self.dragSteps[i])
        default:
            let powerKind: PowerKind = sender === plugged ? .plugged : .battery
            defaults.set(i == 0 ? nil : owner.names[i-1],forKey:powerKind.rawValue)
            owner.powerRules.pending = nil
        }
        owner.refresh()
    }

}

final class FanStatusWindow: AuxiliaryWindow {
    private let service = NSTextField(labelWithString: "")
    private let state = NSTextField(labelWithString: "")
    private let target = NSTextField(labelWithString: "")
    private let readings = NSTextField(labelWithString: "")
    private let verification = NSTextField(labelWithString: "")
    private let fans: [NSTextField]

    init(panel: Panel) {
        fans = (0..<max(1, panel.fans.count)).map { _ in NSTextField(labelWithString: "") }
        super.init(panel: panel, title: tr("风扇状态"), height: 329 + 34 * CGFloat(fans.count), autosaveName: "HeadroomCompatibility\(fans.count)")
        layoutControls()
    }

    func layoutControls() {
        window.title = tr("风扇状态")
        window.contentView?.subviews.forEach { $0.removeFromSuperview() }
        label(tr("风扇服务"), 14, bold: true)
        place(service, 26, 45, 440, 23)
        place(state, 26, 75, 440, 23)
        place(target, 26, 105, 440, 23)
        place(verification, 26, 135, 440, 23)
        divider(176)
        label(tr("实时读数"), 194, bold: true)
        place(readings, 26, 226, 440, 23)
        for (index, field) in fans.enumerated() {
            place(field, 26, 264 + 34 * CGFloat(index), 440, 23)
        }
        for field in [service, state, target, verification, readings] + fans {
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            field.lineBreakMode = .byTruncatingTail
        }
        let copy = NSButton(title: tr("复制兼容性报告"), target: self, action: #selector(copyStatus))
        copy.bezelStyle = .rounded
        place(copy, 287, 274 + 34 * CGFloat(fans.count), 180, 32)
        sync()
    }

    func show() {
        owner.refresh()
        sync()
        window.makeKeyAndOrderFront(nil)
    }

    func sync() {
        let age = abs(owner.lastCheck.timeIntervalSinceNow)
        let status = age < 12 ? owner.serviceStatus : nil
        service.stringValue = status == nil ? tr("●  离线    请检查后台服务") :
            tr("●  在线    %d 秒前更新    ·    %@", Int(age), owner.stateLabel.stringValue)
        service.textColor = status != nil && status?.mode != "error" ? accent : .systemOrange
        if let issue = owner.hardwareIssue { state.stringValue = tr("仅监控 · %@", tr(issue.rawValue)) }
        else if status?.mode == "error" { state.stringValue = status?.message ?? tr("风扇服务异常") }
        else {
            let mode = owner.loaded?.source.label ?? "—"
            state.stringValue = tr("温度来源  %@     ·     调速比例  %@", mode, status?.percent.map { String(format: "%.2f%%", $0) } ?? "—")
        }
        state.toolTip = state.stringValue
        let result = status?.verification ?? ControlVerification()
        verification.stringValue = tr("调速验证  %@     ·     系统接管  %@", result.control.label, result.handoff.label)
        verification.textColor = result.blocked ? .systemOrange : .labelColor
        func degrees(_ value: Double?) -> String { value.map { String(format: "%.1f °C", $0) } ?? "—" }
        let speeds = status?.targets ?? []
        let rpm = speeds.isEmpty ? "—" : speeds.map { String(format: "%.0f", $0) }.joined(separator: " / ") + " RPM"
        target.stringValue = tr("调速温度  %@     ·     目标转速  %@", degrees(status?.smoothedTemp), rpm)
        let snapshot = owner.snapshot
        readings.stringValue = tr("CPU 平均  %@     CPU 最高  %@     GPU 最高  %@", degrees(snapshot?.cpuAvg),
                                  degrees(snapshot?.cpuMax), degrees(snapshot?.gpuMax))
        for (index, field) in fans.enumerated() {
            guard owner.fans.indices.contains(index) else {
                field.stringValue = tr("风扇读数不可用")
                continue
            }
            let fan = owner.fans[index]
            field.stringValue = String(format: tr("风扇 %d    %.0f RPM    目标 %.0f    范围 %.0f – %.0f    "),
                                       index + 1, fan.actual, fan.target, fan.min, fan.max) + (fan.manual ? tr("手动") : tr("系统"))
        }
    }

    var report: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let status = abs(owner.lastCheck.timeIntervalSinceNow) < 12 ? owner.serviceStatus : nil
        let checks = status?.verification ?? ControlVerification()
        var lines = [
            "Headroom \(version)",
            "Model: \(Hardware.model)",
            "Chip: \(Hardware.chip)",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Fans: \(owner.fans.count)",
            "CPU sensors: \(owner.snapshot?.cpuTemps.count ?? 0)",
            "GPU sensors: \(owner.snapshot?.gpuTemps.count ?? 0)",
            "Read-only check: \(owner.hardwareIssue.map { AppLanguage.english.text($0.rawValue) } ?? "passed")",
            "Service: \(status?.mode ?? "offline")",
            "Fan control: \(checks.control.rawValue)",
            "System handoff: \(checks.handoff.rawValue)"
        ]
        for fan in owner.fans {
            let mode = fan.manual ? "manual" : "auto"
            lines.append(String(format: "Fan %d: %.0f–%.0f RPM, actual %.0f, target %.0f, %@",
                                fan.id + 1, fan.min, fan.max, fan.actual, fan.target, mode))
        }
        if let failure = checks.failure {
            lines.append("Failure: " + failure)
        } else if status?.mode == "error", let message = status?.message {
            lines.append("Service error: " + message)
        }
        return lines.joined(separator: "\n")
    }

    @objc private func copyStatus() {
        let text = report
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
