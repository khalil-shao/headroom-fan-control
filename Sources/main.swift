import AppKit

class BreezeWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with:event)
    }
    override func cancelOperation(_ sender:Any?) { performClose(sender) }
}

final class EditorWindow: BreezeWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == ",", let panel = delegate as? Panel {
            panel.openSettings()
            return true
        }
        guard let panel = delegate as? Panel, panel.tabs.selectedSegment == 0,
              !(firstResponder is NSTextView), event.charactersIgnoringModifiers?.lowercased() == "z"
        else { return super.performKeyEquivalent(with:event) }
        switch event.modifierFlags.intersection(.deviceIndependentFlagsMask) {
        case [.command]: panel.undoEdit()
        case [.command,.shift]: panel.redoEdit()
        default: return super.performKeyEquivalent(with:event)
        }
        return true
    }
}

// Each mouse drag is a single undoable adjustment. Keyboard steps are separate edits.
final class SecondsSlider: NSSlider {
    private var trackingDrag = false
    private var recordedDrag = false

    override func mouseDown(with event: NSEvent) {
        trackingDrag = true
        recordedDrag = false
        super.mouseDown(with: event)
        trackingDrag = false
    }

    func needsCheckpoint() -> Bool {
        guard trackingDrag else { return true }
        defer { recordedDrag = true }
        return !recordedDrag
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 125: doubleValue = max(minValue, doubleValue - 1)
        case 124, 126: doubleValue = min(maxValue, doubleValue + 1)
        default: super.keyDown(with: event); return
        }
        sendAction(action, to: target)
    }
}

final class Panel: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSWindowDelegate {
    static let dashboardFrame = NSRect(x: 0, y: 0, width: 648, height: 634)
    let window = EditorWindow(contentRect: Panel.dashboardFrame,
                          styleMask: [.titled,.closable,.miniaturizable,.resizable], backing: .buffered, defer: false)
    let graph = Graph()
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    #if CHECK
    let hardware: SampleHardware? = SampleHardware()
    let store = ConfigStore(file: SampleHardware.file)
    #else
    let hardware = try? Hardware()
    let store = ConfigStore()
    #endif
    var loaded: FanConfig?
    var profiles: Profiles = [:]
    var fans: [Fan] = []
    var timer: Timer?
    private let session = AppSession()
    private var heartbeatActivity: NSObjectProtocol?
    var installingService = false
    let info = NSTextField(labelWithString: "")
    let profile = NSPopUpButton()
    let source = NSPopUpButton()
    let mode = NSSegmentedControl()
    let temperature = NSTextField()
    let speed = NSTextField()
    let percentage = NSTextField()
    let delay = SecondsSlider()
    let smooth = SecondsSlider()
    let critical = NSStepper()
    let smoothValue = NSTextField(labelWithString: "")
    let delayValue = NSTextField(labelWithString: "")
    let criticalValue = NSTextField(labelWithString: "")
    let applyButton = NSButton()
    let undoButton = NSButton()
    let removeButton = NSButton()
    let stateLabel = NSTextField(labelWithString: "")
    var serviceStatus: DaemonStatus?
    var awaitingResponseSince: Date?
    var metrics = [
        Metric("CPU 平均","cpu","°C",.systemBlue),
        Metric("芯片热点","thermometer.medium","°C",.systemOrange)
    ]
    var editingName: String?
    var undoStack: [EditState] = []
    var redoStack: [EditState] = []
    let backButton = NSButton()
    let forwardButton = NSButton()
    let pointHelp = NSTextField(labelWithString:"")
    let tabs = NSSegmentedControl()
    var editorViews: [NSView] = []
    var historyViews: [NSView] = []
    let rangePicker = NSSegmentedControl()
    let historyProfile = NSPopUpButton()
    var historyFilter: String?
    let historyPlot = HistoryPlot()
    let detail = NSTextField(labelWithString:"")
    let pauseButton = NSButton()
    let exportButton = NSButton()
    #if CHECK
    let preferences = UserDefaults(suiteName: SampleHardware.preferencesID)!
    #else
    let preferences = UserDefaults.standard
    #endif
    lazy var settings = Preferences(panel:self)
    lazy var diagnostics = FanStatusWindow(panel:self)
    var powerRules = PowerRules()
    var snapshot: SensorSnapshot?
    lazy var displayMode = preferences.integerOption("displayMode",among:Preferences.displayOptions)
    lazy var recording = !preferences.bool(forKey:"pauseHistory")
    var readings: ReadingStore?
    var storageOK = true
    var historyWindow = ReadingWindow()
    var summary = ""
    var lastCheck = Date.distantPast
    var notice = ""
    var messageUntil = Date.distantPast
    var hardwareIssue: HardwareIssue?
    var validSensors: Bool { hardwareIssue == nil }
    func canApply(_ source: TempSource) -> Bool {
        guard validSensors, loaded != nil, abs(lastCheck.timeIntervalSinceNow) < 12,
              let status = serviceStatus, status.clientActive == true,
              let verification = status.verification, !verification.blocked,
              status.mode != "releasing" else { return false }
        return snapshot?.temperature(source) != nil
    }
    var dirty: Bool { loaded != graph.curve }

    let page = NSView(frame: Panel.dashboardFrame)

    func put(_ view: NSView, _ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        view.frame = NSRect(x: x, y: page.bounds.height-top-h, width: w,height: h)
        view.autoresizingMask = .minYMargin
        page.addSubview(view)
    }

    @discardableResult
    func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, size: CGFloat = 12,
               weight: NSFont.Weight = .regular, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let item = NSTextField(labelWithString: text)
        item.font = .systemFont(ofSize: size,weight: weight)
        item.textColor = color
        put(item,x,y,w,size+7)
        return item
    }

    func button(_ view: NSButton, _ title: String, _ action: Selector, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) {
        view.title = title
        view.bezelStyle = .rounded
        view.target = self
        view.action = action
        put(view,x,y,width,30)
    }

    func popup(_ view: NSPopUpButton, _ list: [String], _ action: Selector, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) {
        view.removeAllItems()
        view.addItems(withTitles: list)
        view.target = self
        view.action = action
        put(view,x,y,width,27)
    }

    func iconButton(_ view: NSButton, _ symbol: String, _ title: String, _ action: Selector, _ x: CGFloat, _ y: CGFloat) {
        button(view,"",action,x,y,36)
        view.image = NSImage(systemSymbolName:symbol,accessibilityDescription:title)
        view.imagePosition = .imageOnly
        view.toolTip = title
        view.setAccessibilityLabel(title)
    }

    func showEditor() {
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.initialFirstResponder = graph
        page.autoresizingMask = [.width, .height]
        window.contentView!.addSubview(page)
        fans = hardware?.fans() ?? []
        metrics += fans.map { Metric("风扇 %d", "fan.fill", "RPM", accent, index: $0.id + 1) }
        if fans.validFans { graph.fans = fans }
        layoutDashboard()
        window.contentMinSize = page.bounds.size
        window.contentMaxSize = NSSize(width: 648, height: CGFloat.greatestFiniteMagnitude)
        window.collectionBehavior.insert(.fullScreenNone)
        window.center()
        #if !CHECK
        window.setFrameAutosaveName("BreezeCompactDashboard")
        #endif
        #if CHECK
        profiles = Library.profiles(saved: [:])
        #else
        profiles = Library.load()
        #endif
        reload()
        refresh()
    }

    private func layoutDashboard() {
        window.title = tr("Headroom")
        statusItem.button?.image = NSImage(systemSymbolName: "fan.fill", accessibilityDescription: window.title)
        let dashboardSize = window.contentView!.bounds.size
        page.subviews.forEach { $0.removeFromSuperview() }
        page.setFrameSize(Panel.dashboardFrame.size)
        stateLabel.font = .systemFont(ofSize: 16,weight:.semibold)
        put(stateLabel,22,8,314,24)
        mode.segmentCount = 2
        mode.setLabel(tr("系统自动"),forSegment:0)
        mode.setLabel(tr("曲线控制"),forSegment:1)
        mode.trackingMode = .selectOne
        mode.target = self
        mode.action = #selector(toggleMode)
        put(mode,346,3,188,30)
        iconButton(NSButton(),"gearshape",tr("设置"),#selector(openSettings),548,3)
        iconButton(NSButton(),"ellipsis.circle",tr("快捷切换与设置"),#selector(showMenu(_:)),591,3)
        let width = (616 / CGFloat(min(4, metrics.count))) - 12
        let strip = NSView(frame: NSRect(x: 0, y: 0, width: (width + 12) * CGFloat(metrics.count) - 12, height: 88))
        if metrics.count > 4 {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasHorizontalScroller = true
            scroll.scrollerStyle = .overlay
            scroll.documentView = strip
            put(scroll, 22, 46, 604, 88)
        }
        for (i, metric) in metrics.enumerated() {
            metric.setAccessibilityLabel(metric.label)
            let offset = CGFloat(i) * (width + 12)
            if metrics.count > 4 {
                metric.frame = NSRect(x: offset, y: 0, width: width, height: 88)
                strip.addSubview(metric)
            } else {
                put(metric, 22 + offset, 46, width, 88)
            }
        }
        tabs.segmentCount = 2
        tabs.setLabel(tr("风扇曲线"),forSegment:0)
        tabs.setLabel(tr("运行记录"),forSegment:1)
        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(changeTab)
        put(tabs,20,149,192,30)
        button(NSButton(),tr("风扇状态…"),#selector(openDiagnostics),514,149,114)

        let first = page.subviews.count
        label(tr("曲线"),22,205,40)
        popup(profile,[],#selector(changeProfile),61,198,150)
        profile.toolTip = tr("选择预览曲线")
        iconButton(NSButton(),"ellipsis",tr("曲线管理"),#selector(manage(_:)),215,196)
        label(tr("温度来源"),268,205,66)
        popup(source,TempSource.allCases.map(\.label),#selector(changeSource),333,198,148)
        iconButton(backButton,"arrow.uturn.backward",tr("撤销"),#selector(undoEdit),549,196)
        iconButton(forwardButton,"arrow.uturn.forward",tr("重做"),#selector(redoEdit),589,196)
        put(graph,22,237,604,214)
        graph.rpmStep = Double(Preferences.dragSteps[preferences.integerOption("dragIndex",among:Preferences.dragSteps)])
        graph.panel = self
        graph.changed = { [weak self] in self?.sync() }
        graph.willEdit = { [weak self] in self?.checkpoint() }
        graph.autoresizingMask = .height
        let footerStart = page.subviews.count
        label(tr("拖动节点调速，双击空白处加点。橙点表示当前调速温度和目标转速。"), 22, 454, 604, size: 11)
        label(tr("控制点"),22,483,52)
        for (field, x, width) in [(temperature, 74.0, 52.0), (speed, 160, 65), (percentage, 315, 64)] {
            field.alignment = .center
            field.bezelStyle = .roundedBezel
            field.font = .monospacedDigitSystemFont(ofSize:14,weight:.medium)
            field.delegate = self
            put(field, x, 477, width, 26)
        }
        label("°C",132,483,26)
        label(tr("风扇 1 RPM"), 230, 483, 82)
        label("%", 384, 483, 17)
        percentage.setAccessibilityLabel(tr("调速比例"))
        iconButton(NSButton(),"plus",tr("新增控制点"),#selector(addPoint),405,474)
        iconButton(removeButton,"minus",tr("移除控制点"),#selector(removePoint),446,474)
        pointHelp.alignment = .right
        pointHelp.font = .systemFont(ofSize:12)
        pointHelp.textColor = .secondaryLabelColor
        put(pointHelp,487,483,137,21)
        for (i, option) in [(smooth, smoothValue, tr("温度平滑")), (delay, delayValue, tr("启动延迟"))].enumerated() {
            let (slider, value, title) = option
            let range = slider === smooth ? FanConfig.smoothingRange : FanConfig.spinUpDelayRange
            let x = 22 + CGFloat(i) * 224
            label(title, x, 512, 135)
            put(value, x + 138, 511, 56, 21)
            slider.minValue = range.lowerBound
            slider.maxValue = range.upperBound
            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(changeOptions(_:))
            slider.setAccessibilityLabel(title)
            put(slider, x, 530, 194, 24)
        }
        label(tr("紧急全速"), 474, 512, 120)
        put(criticalValue, 474, 532, 80, 22)
        critical.minValue = 80
        critical.maxValue = 100
        critical.increment = 1
        critical.valueWraps = false
        critical.target = self
        critical.action = #selector(changeOptions(_:))
        critical.setAccessibilityLabel(tr("紧急全速温度（°C）"))
        put(critical, 596, 524, 28, 32)
        for field in [smoothValue, delayValue, criticalValue] {
            field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            field.alignment = field === criticalValue ? .left : .right
        }
        smooth.toolTip = tr("平滑时间越长，转速变化越缓。升温响应比降温快。")
        delay.toolTip = tr("持续超过启动温度多久后开始接管。")
        critical.toolTip = tr("所有曲线模式下，CPU 或 GPU 的原始热点达到此值时立即全速。")
        let separator = NSBox()
        separator.boxType = .separator
        put(separator,22,564,604,1)
        info.font = .systemFont(ofSize: 12)
        info.textColor = .secondaryLabelColor
        info.maximumNumberOfLines = 2
        info.lineBreakMode = .byCharWrapping
        put(info,22,590,384,39)
        button(undoButton,tr("还原"),#selector(reload),432,581,77)
        button(applyButton,tr("应用曲线"),#selector(apply),514,581,114)
        applyButton.keyEquivalent = "\r"
        applyButton.bezelColor = NSColor(srgbRed:0,green:0.49,blue:0.48,alpha:1)
        for view in page.subviews.dropFirst(footerStart) { view.autoresizingMask = .maxYMargin }
        editorViews = Array(page.subviews.dropFirst(first))
        let second = page.subviews.count
        setupHistory()
        historyViews = Array(page.subviews.dropFirst(second))
        historyViews.forEach { $0.isHidden = true }
        page.setFrameSize(dashboardSize)
    }

    func setLanguage(_ language: AppLanguage) {
        guard language != AppLanguage.current else { return }
        window.makeFirstResponder(nil)
        let tab = tabs.selectedSegment
        let range = rangePicker.selectedSegment
        preferences.set(language.rawValue, forKey: AppLanguage.key)
        AppLanguage.current = language
        messageUntil = .distantPast
        installMenus()
        layoutDashboard()
        tabs.selectedSegment = tab
        rangePicker.selectedSegment = range
        sync()
        changeTab()
        settings.layoutControls()
        diagnostics.layoutControls()
        refresh()
    }

    @objc func reload() {
        do {
            let config = try store.read()
            loaded = config
            awaitingResponseSince = nil
            graph.curve = config
            resetEdits()
            graph.selected = config.points.firstIndex(where: { $0.temp >= 65 }) ?? 0
            notice = ""
            messageUntil = .distantPast
        } catch {
            loaded = nil
            graph.curve.points = profiles["smart-balanced"] ?? []
            if FileManager.default.fileExists(atPath: store.file.path) {
                message(error.localizedDescription)
            }
        }
        sync()
    }

    func message(_ text: String) {
        notice = text
        messageUntil = Date().addingTimeInterval(6)
        info.stringValue = text
    }

    func sync() {
        let c = graph.curve
        guard !c.points.isEmpty else { return }
        graph.selected = min(graph.selected, c.points.count-1)
        let i = graph.selected
        temperature.stringValue = String(Int(c.points[i].temp))
        speed.stringValue = graph.primary == nil ? "—" : String(Int(graph.rpm(c.points[i])))
        percentage.stringValue = c.points[i].percent.map { String(format: "%.2f", $0) } ?? tr("自动")
        percentage.isEnabled = i != c.points.count-1
        speed.isEnabled = percentage.isEnabled && graph.primary != nil
        speed.toolTip = speed.isEnabled ? tr("输入 0 交还系统控制") : tr("高温端点使用各风扇最高转速")
        removeButton.isEnabled = c.points.count > 2 && percentage.isEnabled
        source.selectItem(withTitle: c.source.label)
        syncSecondsOption(smooth, smoothValue, value: c.smoothing, range: FanConfig.smoothingRange,
                          baseTip: tr("平滑时间越长，转速变化越缓。升温响应比降温快。"))
        syncSecondsOption(delay, delayValue, value: c.spinUpDelay, range: FanConfig.spinUpDelayRange,
                          baseTip: tr("持续超过启动温度多久后开始接管。"))
        critical.doubleValue = c.criticalTemp
        criticalValue.stringValue = "\(Int(c.criticalTemp)) °C"
        profile.removeAllItems()
        let match = editingName.flatMap { profiles[$0] == c.points ? $0 : nil } ?? matching(c)
        if editingName == nil { editingName = match }
        let names = self.names
        for name in names {
            let item = NSMenuItem(title: Library.label(name),action:nil,keyEquivalent:"")
            item.representedObject = name
            profile.menu?.addItem(item)
        }
        if let match, let index = names.firstIndex(of: match) { profile.selectItem(at:index) }
        else {
            profile.addItem(withTitle:customName.map { $0 + tr(" · 已修改") } ?? tr("自定义"))
            profile.selectItem(at:names.count)
            profile.lastItem?.isEnabled = false
        }
        graph.reference = loaded?.points == c.points ? nil : loaded
        pointHelp.stringValue = graph.reference == nil ? "" : tr("虚线为已应用曲线")
        percentage.toolTip = graph.readout(c.points[i].percent)
        backButton.isEnabled = !undoStack.isEmpty
        forwardButton.isEnabled = !redoStack.isEmpty
        mode.selectedSegment = loaded?.enabled == true ? 1 : 0
        graph.needsDisplay = true
        updateActions()
    }

    func updateActions() {
        let online = abs(lastCheck.timeIntervalSinceNow) < 12
        undoButton.isEnabled = dirty || loaded == nil
        let ready = canApply(graph.curve.source)
        applyButton.isEnabled = ready && (dirty || loaded?.enabled == false)
        mode.setEnabled(ready, forSegment: 1)
        mode.setEnabled(loaded != nil,forSegment:0)
        if messageUntil > Date() { info.stringValue = notice }
        else if let issue = hardwareIssue { info.stringValue = tr("仅监控 · %@", tr(issue.rawValue)) }
        else if loaded == nil { info.stringValue = tr("仅监控 · 请安装配套服务或检查配置") }
        else if !online { info.stringValue = tr("风扇服务离线，请检查 fancurved") }
        else if serviceStatus?.verification == nil { info.stringValue = tr("仅监控 · 请更新至配套服务") }
        else if serviceStatus?.verification?.blocked == true {
            info.stringValue = tr("调速验证失败，请查看风扇状态并切回系统自动")
        }
        else if serviceStatus?.mode == "releasing" { info.stringValue = tr("正在将风扇交还系统，请稍候") }
        else if serviceStatus?.clientActive != true { info.stringValue = tr("正在等待风扇服务确认应用会话") }
        else if snapshot?.temperature(graph.curve.source) == nil { info.stringValue = tr(HardwareIssue.source.rawValue) }
        else if serviceStatus?.mode == "error" { info.stringValue = tr("风扇控制异常，请查看「风扇状态」") }
        else if let start = awaitingResponseSince, Date().timeIntervalSince(start) >= 6 {
            info.stringValue = tr("风扇服务未响应，请查看「风扇状态」")
        }
        else if dirty { info.stringValue = tr("正在预览，应用后生效") }
        else { info.stringValue = "" }
    }

    func checkResponse(_ status: DaemonStatus?) {
        guard let start = awaitingResponseSince, let status, status.updated > start,
              status.mode != "error", status.mode != "releasing", let loaded else { return }
        if loaded.enabled {
            // Low temperatures and the spin-up delay can both legitimately report auto.
            guard status.mode != "auto" || status.message != "curve disabled" else { return }
        } else {
            guard status.mode == "auto", validSensors, !fans.contains(where: \.manual) else { return }
        }
        awaitingResponseSince = nil
    }

    func refresh(sampleHistory: Bool = false, updateUI: Bool = true) {
        let current = try? store.read()
        if let config = current, config != loaded {
            if loaded != nil && dirty { message(tr("配置已在别处更新，请先点「还原」")) }
            else { reload() }
        }
        if current == nil && loaded != nil {
            message(tr("当前配置无法读取"))
            loaded = nil
        }
        #if CHECK
        let status = hardware?.status
        #else
        session.renew()
        let status = Paths.loadStatus()
        #endif
        serviceStatus = status
        lastCheck = status?.updated ?? .distantPast
        let snap = hardware?.sensorSnapshot()
        snapshot = snap
        fans = hardware?.fans() ?? []
        hardwareIssue = HardwareIssue.check(fans: fans, snapshot: snap, controls: hardware?.canControl == true)
        let online = abs(lastCheck.timeIntervalSinceNow) < 12
        if sampleHistory {
            if validSensors, let avg = snap?.cpuAvg, let hot = snap?.hottest {
                let sample = Reading(time: Date().timeIntervalSince1970, average: avg, hotspot: hot,
                                     speeds: fans.map(\.actual), targets: online ? status?.targets ?? [] : [],
                                     mode: online ? status?.mode ?? "unknown" : "offline", profile: activeProfileKey)
                if let row = historyWindow.add(sample, seconds: historySeconds) {
                    saveHistory(row)
                }
            } else {
                flushHistory()
            }
        }
        guard updateUI else { return }
        checkResponse(status)
        if validSensors {
            let limitsChanged = !graph.fans.elementsEqual(fans) { $0.min == $1.min && $0.max == $1.max }
            graph.fans = fans
            if limitsChanged { sync() }
        }
        metrics[0].show(snap?.cpuAvg)
        metrics[1].show(snap?.hottest)
        for (index, metric) in metrics.dropFirst(2).enumerated() {
            if fans.indices.contains(index), fans[index].actual.isFinite {
                metric.show(fans[index].actual)
                metric.toolTip = String(format:tr("范围 %.0f – %.0f RPM"),fans[index].min,fans[index].max)
            } else { metric.show(nil) }
        }
        let heat = snap?.hottest.map { String(format:"%.0f°",$0) } ?? "—"
        let rpm = validSensors ? String(format:"%.0f", fans.reduce(0) { $0 + $1.actual } / Double(fans.count)) : "—"
        let selectedTemp = online ? status?.smoothedTemp.map { String(format:" %.0f°",$0) } : nil
        let split = validSensors ? " " + fans.speeds + " RPM" : " —"
        let displays = [" "+heat, " "+rpm+" RPM", " "+heat+"  "+rpm+" RPM", "", selectedTemp ?? " —",split]
        let title = displays.indices.contains(displayMode) ? displays[displayMode] : displays[0]
        if statusItem.button?.title != title { statusItem.button?.title = title }
        statusItem.button?.toolTip = tr("Headroom · %@ · 热点 %@ · %@ RPM · 右键切换", activeName, heat, rpm)
        graph.live = online ? status?.smoothedTemp : nil
        graph.target = online ? status?.targets.first : nil
        graph.needsDisplay = true
        switch online ? status?.mode : nil {
        case "verifying": stateLabel.stringValue = tr("正在验证风扇响应")
        case "releasing": stateLabel.stringValue = tr("正在交还系统调速")
        case "critical": stateLabel.stringValue = tr("高温全速")
        case "curve": stateLabel.stringValue = tr("%@  ·  %@调速", activeName, loaded?.source.label ?? "")
        case "auto":
            if status?.message?.hasPrefix("waiting") == true { stateLabel.stringValue = tr("等待启动") }
            else { stateLabel.stringValue = tr("系统自动") }
        case "error": stateLabel.stringValue = tr("控制异常")
        default: stateLabel.stringValue = tr("服务离线")
        }
        if !validSensors || loaded == nil || (online && status?.verification == nil) {
            stateLabel.stringValue = tr("仅监控")
        }
        for (index, option) in TempSource.allCases.enumerated() {
            source.item(at: index)?.isEnabled = snap?.temperature(option) != nil
        }
        updateActions()
        #if !CHECK
        if powerRules.shouldRead() {
            detectPower(PowerKind.read(), online:online)
        }
        if diagnostics.window.isVisible { diagnostics.sync() }
        #endif
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        let i = graph.selected
        guard graph.curve.points.indices.contains(i) else { return }
        let point = graph.curve.points[i]
        let sender = obj.object as? NSTextField
        func invalid() {
            message(tr("请输入有效的温度和转速"))
            sync()
        }
        var t = point.temp
        var percent = point.percent
        var adjusted = false
        if sender === temperature {
            let input = temperature.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value = Double(input), value.isFinite else { return invalid() }
            t = value
        } else if sender === percentage {
            let input = percentage.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if input == "自动" || input.lowercased() == "auto" {
                percent = nil
            } else if let value = Double(input), value.isFinite, value >= 0 {
                if input != point.percent.map({ String(format: "%.2f", $0) }) { percent = value }
            } else { return invalid() }
        } else {
            guard let primary = graph.primary else { return sync() }
            let input = speed.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value = Double(input), value.isFinite, value >= 0 else { return invalid() }
            if value != graph.rpm(point) {
                percent = primary.percent(at: value)
                adjusted = graph.rpm(CurvePoint(temp: t, percent: percent)) != value
            }
        }
        var draft = graph.curve
        draft.move(i, to: t, percent: percent)
        if draft != graph.curve { checkpoint(); graph.curve = draft }
        if adjusted || draft.points[i].temp != t || draft.points[i].percent != percent {
            message(tr("已按相邻点和风扇范围调整"))
        }
        sync()
    }

    @objc func changeSource() {
        checkpoint()
        graph.curve.source = TempSource.allCases[source.indexOfSelectedItem]
        sync()
    }
    @objc func changeProfile() {
        guard let key = profile.selectedItem?.representedObject as? String, let points = profiles[key] else { return }
        checkpoint()
        editingName = key
        graph.curve.points = points
        graph.selected = points.firstIndex { $0.temp >= 65 } ?? 0
        sync()
    }
    private static func formattedSeconds(_ value: Double) -> String {
        if value.rounded() == value { return String(Int(value)) }
        let trimmed = String(format: "%.3f", value)
            .replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        return Double(trimmed) == value ? trimmed : String(value)
    }

    private func syncSecondsOption(_ slider: SecondsSlider, _ label: NSTextField, value: Double,
                                   range: ClosedRange<Double>, baseTip: String) {
        let text = Self.formattedSeconds(value)
        let legacy = !range.contains(value)
        slider.doubleValue = min(range.upperBound, max(range.lowerBound, value))
        label.stringValue = tr("%@ 秒", text)
        label.textColor = legacy ? .systemOrange : .labelColor
        let tip = legacy
            ? tr("当前保留旧版配置（%@ 秒）。调整滑块后将限制在 %d–%d 秒。",
                 text, Int(range.lowerBound), Int(range.upperBound))
            : baseTip
        slider.toolTip = tip
        label.toolTip = tip
        slider.setAccessibilityValue(legacy
            ? tr("%@ 秒（旧版配置，超出 %d 秒上限）", text, Int(range.upperBound))
            : label.stringValue)
    }

    @objc func changeOptions(_ sender: NSControl) {
        var draft = graph.curve
        let value: Double
        if let slider = sender as? NSSlider {
            value = min(slider.maxValue, max(slider.minValue, slider.doubleValue.rounded()))
        } else if let stepper = sender as? NSStepper {
            value = min(stepper.maxValue, max(stepper.minValue, stepper.doubleValue.rounded()))
        } else {
            value = sender.doubleValue.rounded()
        }
        sender.doubleValue = value
        if sender === smooth { draft.smoothing = value }
        else if sender === delay { draft.spinUpDelay = value }
        else { draft.criticalTemp = value }
        guard draft != graph.curve else { return }
        if (sender as? SecondsSlider)?.needsCheckpoint() ?? true { checkpoint() }
        graph.curve = draft
        sync()
    }
    @objc func addPoint() {
        window.makeFirstResponder(nil)
        let points = graph.curve.points
        let gaps = points.indices.compactMap { i -> (Int, Double)? in
            let start = i == 0 ? 29.0 : points[i-1].temp
            return points[i].temp - start >= 2 ? (i, (points[i].temp+start)/2) : nil
        }
        var draft = graph.curve
        guard let gap = gaps.min(by: { abs($0.0-graph.selected-1) < abs($1.0-graph.selected-1) }),
              let i = draft.insert(at: gap.1) else { NSSound.beep(); return }
        checkpoint()
        graph.curve = draft
        graph.selected = i
        sync()
    }
    @objc func removePoint() {
        window.makeFirstResponder(nil)
        guard graph.selected < graph.curve.points.count-1, graph.curve.points.count > 2 else { return }
        checkpoint()
        graph.curve.points.remove(at:graph.selected)
        sync()
    }
    @objc func toggleMode() {
        if mode.selectedSegment == 1 { apply() }
        else if var c = loaded {
            window.makeFirstResponder(nil)
            c.enabled = false
            commit(c, keepPreview:dirty)
        }
    }

    @objc func apply() {
        window.makeFirstResponder(nil)
        var c = graph.curve
        c.enabled = true
        guard canApply(c.source) else { sync(); return }
        commit(c)
    }

    func commit(_ config: FanConfig, keepPreview:Bool = false) {
        guard let previous = loaded, !config.enabled || canApply(config.source) else { sync(); return }
        powerRules.pending = nil
        do {
            try store.commit(config,replacing:previous)
            loaded = config
            if keepPreview {
                graph.curve.enabled = config.enabled
                for i in undoStack.indices { undoStack[i].curve.enabled = config.enabled }
                for i in redoStack.indices { redoStack[i].curve.enabled = config.enabled }
            } else {
                graph.curve = config
                let key = editingName.flatMap { profiles[$0] == config.points ? $0 : nil } ?? matching(config)
                resetEdits()
                editingName = key
            }
            messageUntil = .distantPast
            awaitingResponseSince = Date()
            sync()
        } catch { message(error.localizedDescription); sync() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        window.makeFirstResponder(nil)
        guard dirty, loaded != nil else { return .terminateNow }
        reveal()
        let ask = NSAlert()
        ask.messageText = tr("正在预览的调整还没应用")
        ask.informativeText = tr("退出会放弃预览，并将风扇交还 macOS。")
        ask.addButton(withTitle:tr("继续编辑"))
        ask.addButton(withTitle:tr("放弃并退出"))
        return ask.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        session.end()
        if let heartbeatActivity { ProcessInfo.processInfo.endActivity(heartbeatActivity) }
        flushHistory()
    }

    @objc func exitUI() { NSApp.terminate(nil) }
    @objc func reveal() {
        NSApp.activate(ignoringOtherApps:true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        refresh()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reveal()
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.target = self
        statusItem.button?.action = #selector(clickStatus)
        statusItem.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
        #if !CHECK
        heartbeatActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Maintain fan control session heartbeat")
        if let url = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first {
            readings = ReadingStore(file:url.appendingPathComponent("Breeze/history.sqlite"))
        }
        #endif
        #if CHECK
        runChecks(self)
        exit(0)
        #else
        showEditor()
        reveal()
        scheduleRefresh()
        if canInstallService && validSensors && !preferences.bool(forKey: "monitorOnly") {
            offerServiceInstallation()
        }
        #endif
    }
}

let app = NSApplication.shared
#if !CHECK
func acquireInstanceLock() -> (descriptor: Int32, busy: Bool) {
    func lock(_ file: URL) -> (descriptor: Int32, busy: Bool) {
        let fd = open(file.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | O_EXLOCK, 0o600)
        return (fd, fd < 0 && errno == EWOULDBLOCK)
    }
    let manager = FileManager.default
    if let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
        let directory = support.appendingPathComponent("Breeze")
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let result = lock(directory.appendingPathComponent("instance.lock"))
        if result.descriptor >= 0 || result.busy { return result }
    }
    return lock(manager.temporaryDirectory.appendingPathComponent("local.breeze.fans.lock"))
}

// Keep the descriptor open for the process lifetime, including concurrent launches.
let instanceLock = acquireInstanceLock()
if let identifier = Bundle.main.bundleIdentifier,
   let existing = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first(where: {
       $0.processIdentifier != getpid() && (instanceLock.busy || $0.isFinishedLaunching)
   }) {
    existing.activate(options: [.activateAllWindows])
    exit(0)
}
if instanceLock.busy { exit(0) }
#endif
let panel = Panel()
app.setActivationPolicy(.accessory)
app.delegate = panel
func installMenus() {
    let menu = NSMenu()
    func addMenu(_ name: String, _ items: [(String,Selector,String)]) {
        let parent = menu.addItem(withTitle:name,action:nil,keyEquivalent:"")
        let submenu = NSMenu(title:name)
        parent.submenu = submenu
        for item in items { submenu.addItem(withTitle:item.0,action:item.1,keyEquivalent:item.2) }
    }
    addMenu(tr("Headroom"),[(tr("退出 Headroom"),#selector(NSApplication.terminate(_:)),"q")])
    let settingsItem = menu.items.first?.submenu?.insertItem(withTitle:tr("设置…"), action:#selector(Panel.openSettings),keyEquivalent:",",at:0)
    settingsItem?.target = panel
    addMenu(tr("窗口"),[(tr("关闭窗口"),#selector(NSWindow.performClose(_:)),"w")])
    addMenu(tr("编辑"),[(tr("撤销"),Selector(("undo:")),"z"),(tr("剪切"),#selector(NSText.cut(_:)),"x"),(tr("复制"),#selector(NSText.copy(_:)),"c"),(tr("粘贴"),#selector(NSText.paste(_:)),"v"),(tr("全选"),#selector(NSText.selectAll(_:)),"a")])
    app.mainMenu = menu
}
installMenus()
app.run()
