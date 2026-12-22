import AppKit
import ServiceManagement

final class Metric: NSView {
    let title: String
    let index: Int?
    var label: String { index.map { tr(title, $0) } ?? tr(title) }
    let symbol: String
    let unit: String
    let tint: NSColor
    var samples: [Double] = []
    var value: Double?

    init(_ title: String, _ symbol: String, _ unit: String, _ tint: NSColor, index: Int? = nil) {
        self.index = index
        self.title = title
        self.symbol = symbol
        self.unit = unit
        self.tint = tint
        super.init(frame:.zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(label)
    }
    required init?(coder:NSCoder) { fatalError() }

    func show(_ reading: Double?) {
        value = reading
        if let reading {
            samples.append(reading)
            if samples.count > 60 { samples.removeFirst() }
        }
        setAccessibilityValue(display + unit)
        needsDisplay = true
    }
    var display: String {
        value.map { String(format:unit == "°C" ? "%.1f" : "%.0f",$0) } ?? "—"
    }
    override func draw(_ dirtyRect: NSRect) {
        let rect = NSBezierPath(roundedRect:bounds,xRadius:13,yRadius:13)
        NSColor.controlBackgroundColor.setFill()
        rect.fill()
        let name = NSAttributedString(string:label,attributes:[.font:NSFont.systemFont(ofSize:12,weight:.medium),.foregroundColor:NSColor.secondaryLabelColor])
        name.draw(at:NSPoint(x:34,y:bounds.height-27))
        let icon = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
        let style = NSImage.SymbolConfiguration(pointSize:13,weight:.medium).applying(.init(paletteColors:[tint]))
        icon?.withSymbolConfiguration(style)?.draw(in:NSRect(x:12,y:bounds.height-27,width:16,height:16))
        let reading = NSAttributedString(string:display,attributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:23,weight:.semibold),.foregroundColor:NSColor.labelColor])
        reading.draw(at:NSPoint(x:12,y:23))
        let suffix = NSAttributedString(string:unit,attributes:[.font:NSFont.systemFont(ofSize:11,weight:.medium),.foregroundColor:NSColor.secondaryLabelColor])
        suffix.draw(at:NSPoint(x:17+reading.size().width,y:27))
        guard let low = samples.min(), let high = samples.max(), samples.count >= 2 else { return }
        let span = max(high-low,unit == "°C" ? 10 : 650)
        let path = NSBezierPath()
        for (i,v) in samples.enumerated() {
            let p = NSPoint(x:12+(bounds.width-24)*Double(i)/Double(samples.count-1),
                            y:14+13*(v-(low+high)/2)/span)
            if i == 0 { path.move(to:p) } else { path.line(to:p) }
        }
        path.lineWidth = 1.6
        path.lineJoinStyle = .round
        tint.setStroke()
        path.stroke()
    }
}

extension Panel {
    var names: [String] {
        Library.presetNames + profiles.keys.filter { !Library.presetNames.contains($0) }.sorted()
    }

    func matching(_ config: FanConfig?) -> String? {
        if let editingName, config != loaded, profiles[editingName] == config?.points { return editingName }
        return names.first { profiles[$0] == config?.points }
    }

    // v1.4 history rows use the original Chinese names. Keep one key per curve across languages.
    var activeProfileKey: String {
        guard let loaded else { return "未连接" }
        if !loaded.enabled { return "系统自动" }
        return matching(loaded).map(Library.profileKey) ?? "自定义"
    }

    var activeName: String { Library.historyLabel(activeProfileKey) }

    func setupHistory() {
        rangePicker.segmentCount = 4
        for (i, name) in [tr("15 分钟"),tr("1 小时"),tr("24 小时"),tr("7 天")].enumerated() {
            rangePicker.setLabel(name,forSegment:i)
        }
        rangePicker.selectedSegment = 0
        rangePicker.target = self
        rangePicker.action = #selector(updateHistory)
        put(rangePicker,22,191,315,30)
        popup(historyProfile,[tr("全部曲线")],#selector(selectHistoryProfile),350,192,155)
        historyProfile.toolTip = tr("按使用过的曲线筛选记录")
        button(exportButton,tr("导出 CSV…"),#selector(exportCSV),514,191,112)
        for (i, item) in [(tr("●  CPU 平均"),NSColor.systemBlue),(tr("●  热点峰值"),.systemOrange),(tr("●  风扇均速 (RPM)"),accent)].enumerated() {
            label(item.0,24+CGFloat(i)*132,232,128,weight:.medium,color:item.1)
        }
        put(historyPlot,22,257,604,240)
        historyPlot.autoresizingMask = .height
        historyPlot.hover = { [weak self] value in
            guard let self else { return }
            self.detail.stringValue = value ?? self.summary
        }
        detail.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        detail.maximumNumberOfLines = 2
        detail.lineBreakMode = .byTruncatingTail
        put(detail,24,509,602,42)
        label(tr("保留最近 7 天的记录"),24,563,342).autoresizingMask = .maxYMargin
        button(pauseButton,tr("暂停记录"),#selector(toggleHistory),514,554,112)
        detail.autoresizingMask = .maxYMargin
        pauseButton.autoresizingMask = .maxYMargin
    }

    func saveHistory(_ row: Reading) {
        storageOK = readings?.append(row) == true
        if tabs.selectedSegment == 1 && window.isVisible { updateHistory() }
    }

    func flushHistory() {
        if let row = historyWindow.finish() { saveHistory(row) }
    }

    @objc func toggleHistory() {
        if recording { flushHistory() }
        recording.toggle()
        scheduleRefresh()
        preferences.set(!recording,forKey:"pauseHistory")
        updateHistory()
        settings.sync()
    }

    @objc func selectHistoryProfile() {
        historyFilter = historyProfile.selectedItem?.representedObject as? String
        updateHistory()
    }

    @objc func updateHistory() {
        let span = [900.0,3600,86400,ReadingStore.week][rangePicker.selectedSegment]
        let now = Date().timeIntervalSince1970
        historyPlot.gapLimit = max(35, Double(historySeconds) * 2.5)
        historyPlot.range = span
        historyPlot.end = now
        let samples = readings?.readings(since: now - span) ?? []
        let keys = Set(samples.map(\.profile)).sorted()
        if let historyFilter, !keys.contains(historyFilter) { self.historyFilter = nil }
        if historyProfile.itemArray.compactMap({ $0.representedObject as? String }) != keys {
            historyProfile.removeAllItems()
            historyProfile.addItem(withTitle:tr("全部曲线"))
            for key in keys {
                let item = NSMenuItem(title:Library.historyLabel(key),action:nil,keyEquivalent:"")
                item.representedObject = key
                historyProfile.menu?.addItem(item)
            }
        }
        if let key = historyFilter, let index = keys.firstIndex(of:key) {
            historyProfile.selectItem(at:index+1)
        } else { historyProfile.selectItem(at:0) }
        let rows = historyFilter.map { key in samples.filter { $0.profile == key } } ?? samples
        historyPlot.rows = rows
        historyPlot.needsDisplay = true
        pauseButton.title = recording ? tr("暂停记录") : tr("继续记录")
        exportButton.isEnabled = !rows.isEmpty
        if readings == nil || !storageOK {
            summary = tr("无法写入本机运行记录，请检查存储空间和文件权限")
        } else if let peak = rows.map(\.hotspot).max() {
            let sampleCount = rows.reduce(0) { $0 + $1.count }
            let mean = rows.reduce(0.0) { $0 + $1.rpm * Double($1.count) } / Double(sampleCount)
            summary = String(format:tr("最高热点 %.1f °C     平均转速 %.0f RPM     %d 次采样"),peak,mean,sampleCount)
        } else { summary = recording ? tr("等待首次采样") : tr("记录已暂停") }
        detail.stringValue = summary
    }

    @objc func exportCSV() {
        let rows = historyPlot.rows
        let picker = NSSavePanel()
        picker.nameFieldStringValue = tr("Headroom-运行记录.csv")
        picker.beginSheetModal(for:window) { response in
            guard response == .OK, let url = picker.url else { return }
            do {
                try ("\u{feff}" + Reading.csv(rows)).write(to:url,atomically:true,encoding:.utf8)
            } catch { NSAlert(error:error).runModal() }
        }
    }

    @objc func changeTab() {
        window.makeFirstResponder(nil)
        let history = tabs.selectedSegment == 1
        editorViews.forEach { $0.isHidden = history }
        historyViews.forEach { $0.isHidden = !history }
        applyButton.keyEquivalent = history ? "" : "\r"
        if history {
            updateHistory()
        } else {
            historyPlot.rows = []
            readings?.clearCache()
        }
    }

    @objc func clickStatus() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            guard let button = statusItem.button else { return }
            let menu = quickMenu()
            menu.popUp(positioning:nil,at:NSPoint(x:0,y:button.bounds.minY-4),in:button)
        } else { reveal() }
    }

    @objc func showMenu(_ sender: NSButton) {
        quickMenu().popUp(positioning:nil,at:NSPoint(x:0,y:sender.bounds.minY-3),in:sender)
    }

    func quickMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        @discardableResult
        func entry(_ title:String, _ selector:Selector?, _ symbol:String? = nil) -> NSMenuItem {
            let item = menu.addItem(withTitle:title,action:selector,keyEquivalent:"")
            item.target = self
            item.isEnabled = selector != nil
            if let symbol { item.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil) }
            return item
        }
        entry(tr("Headroom") + "  ·  " + stateLabel.stringValue, #selector(showCurve), "fan.fill")
        if let avg = snapshot?.cpuAvg, let hottest = snapshot?.hottest {
            entry(String(format:tr("平均 %.1f °C    热点 %.1f °C"),avg,hottest),nil)
        }
        if fans.validFans {
            entry(tr("风扇    %@ RPM", fans.speeds),nil)
        }
        menu.addItem(.separator())
        let auto = entry(tr("系统自动"),#selector(quickChoose(_:)))
        auto.isEnabled = loaded != nil
        auto.state = loaded?.enabled == false ? .on : .off
        for name in names {
            let item = entry(Library.label(name),#selector(quickChoose(_:)))
            item.representedObject = name
            item.isEnabled = canApply(loaded?.source ?? .smart)
            item.state = loaded?.enabled == true && matching(loaded) == name ? .on : .off
        }
        menu.addItem(.separator())
        entry(tr("运行记录"),#selector(openHistory),"chart.xyaxis.line")
        entry(tr("风扇状态…"),#selector(openDiagnostics),"gauge.with.dots.needle.67percent")
        if canInstallService {
            entry(tr("安装风扇服务…"), #selector(offerServiceInstallation), "fan.fill")
        }
        let display = entry(tr("菜单栏显示"),nil)
        display.isEnabled = true
        let options = NSMenu()
        for (i,title) in Preferences.displayOptions.enumerated() {
            let item = options.addItem(withTitle:title,action:#selector(changeDisplay(_:)),keyEquivalent:"")
            item.target = self
            item.tag = i
            item.state = i == displayMode ? .on : .off
        }
        display.submenu = options
        entry(tr("设置…"),#selector(openSettings),"gearshape").keyEquivalent = ","
        menu.addItem(.separator())
        let quitTitle = serviceStatus?.clientActive == nil ? tr("退出 Headroom") : tr("退出 Headroom（交还系统调速）")
        entry(quitTitle, #selector(exitUI))
        return menu
    }

    @objc func showCurve() {
        tabs.selectedSegment = 0
        changeTab()
        reveal()
    }
    @objc func openHistory() {
        tabs.selectedSegment = 1
        changeTab()
        reveal()
    }
    @objc func loginSwitch() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default:
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch { NSAlert(error:error).runModal() }
    }
    @objc func changeDisplay(_ item:NSMenuItem) {
        displayMode = item.tag
        preferences.set(displayMode,forKey:"displayMode")
        settings.sync()
        refresh()
    }
    @objc func quickChoose(_ sender:NSMenuItem) {
        guard var draft = loaded else { return }
        window.makeFirstResponder(nil)
        if sender.representedObject == nil {
            draft.enabled = false
            commit(draft,keepPreview:dirty)
            if loaded != draft { showCurve() }
            return
        }
        if dirty {
            reveal()
            let alert = NSAlert()
            alert.messageText = tr("放弃预览并切换到「%@」？", sender.title)
            alert.addButton(withTitle:tr("切换"))
            alert.addButton(withTitle:tr("取消"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        guard let name = sender.representedObject as? String, let points = profiles[name],
              canApply(draft.source) else { return }
        draft.points = points
        draft.enabled = true
        editingName = name
        commit(draft)
        if loaded != draft {
            tabs.selectedSegment = 0
            changeTab()
            reveal()
        }
    }
}
