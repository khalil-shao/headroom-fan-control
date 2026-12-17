import AppKit

// All editor writes go to this run's temporary directory, including the first refresh.
struct SampleHardware {
    static let preferencesID = "local.headroom.check." + UUID().uuidString
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent(preferencesID)
    static let file = directory.appendingPathComponent("config.json")

    func sensorSnapshot() -> SensorSnapshot {
        SensorSnapshot(cpuTemps: [56, 60, 58, 66], gpuTemps: [55])
    }

    func fans() -> [Fan] {
        [Fan(id: 0, actual: 3190, target: 3200, min: 1200, max: 5779, manual: true),
         Fan(id: 1, actual: 3210, target: 3200, min: 1200, max: 6241, manual: true)]
    }

    var status: DaemonStatus {
        DaemonStatus(updated: Date(), temp: 60, smoothedTemp: 60, targetRPM: 3200, mode: "curve", message: nil)
    }
}

private func checkController(_ config: FanConfig) {
    let start = Date(timeIntervalSince1970: 0)
    var controller = FanController()
    func step(_ seconds: Double, _ readings: SensorSnapshot, using curve: FanConfig) -> FanController.Decision {
        controller.step(config: curve, snapshot: readings, fanMin: 1200, fanMax: 5779,
                        now: start.addingTimeInterval(seconds))
    }
    let warm = SampleHardware().sensorSnapshot()
    let hot = SensorSnapshot(cpuTemps: [58, 60], gpuTemps: [96])
    let missing = SensorSnapshot(cpuTemps: [], gpuTemps: [])
    precondition(step(0, warm, using: config).action == .waitForSpinUp(remaining: 5))
    precondition(step(2, hot, using: config).action == .setManual(rpm: 5779, mode: "critical"))
    precondition(step(4, missing, using: config).action == .handBack(reason: nil))
    precondition(!controller.active)
    precondition(step(6, warm, using: config).action == .waitForSpinUp(remaining: 5))
    precondition(step(12, warm, using: config).status.mode == "curve")
    var automatic = config
    automatic.enabled = false
    precondition(step(14, hot, using: automatic).status.mode == "auto" && !controller.active)
    print("PASS: spin-up delay, raw GPU hotspot, sensor loss and system handoff")
}

func runChecks(_ panel: Panel) {
    do {
        try FileManager.default.createDirectory(at: SampleHardware.directory, withIntermediateDirectories: false)
        defer {
            panel.readings = nil
            panel.preferences.removePersistentDomain(forName: SampleHardware.preferencesID)
            try? FileManager.default.removeItem(at: SampleHardware.directory)
        }
        let defaultsJSON = try Data(contentsOf: URL(fileURLWithPath: "Service/default.json"))
        var actual = try JSONDecoder().decode(FanConfig.self, from: defaultsJSON)
        precondition(!actual.enabled && actual.source == .smart)
        precondition(actual.valid(limit: 5779))
        precondition(actual.points == Library.profiles(limit: 5779, saved: [:])["smart-balanced"])
        actual.enabled = true
        try JSONEncoder().encode(actual).write(to: panel.store.file)
        checkController(actual)
        panel.showEditor()
        let g = panel.graph
        let image = panel.page
        image.layoutSubtreeIfNeeded()
        precondition(panel.validSensors && !panel.dirty && panel.loaded == actual)
        let initialSize = image.frame.size
        let chartHeight = g.area.height
        let historyHeight = panel.historyPlot.frame.height
        let footer = panel.applyButton.frame
        precondition(chartHeight == 168 && g.frame.height == 214)
        for metric in panel.metrics {
            precondition(metric.frame.height == 88 && metric.frame.minY > panel.tabs.frame.maxY)
        }
        let resizeBy: CGFloat = 40
        panel.window.setContentSize(NSSize(width: 648, height: initialSize.height + resizeBy))
        precondition(g.area.height == chartHeight + resizeBy)
        precondition(panel.historyPlot.frame.height == historyHeight + resizeBy)
        precondition(panel.applyButton.frame == footer)
        panel.window.setContentSize(initialSize)
        print("Plot height:", g.area.height)
        panel.settings.sync()
        panel.diagnostics.sync()
        let settings = panel.settings.window.contentView!.subviews
        precondition(settings.compactMap { $0 as? NSSwitch }.count == 2)
        precondition(!settings.contains { $0 is NSSegmentedControl })
        precondition(panel.settings.window !== panel.diagnostics.window)
        let custom = [CurvePoint(temp: 45, rpm: 0), CurvePoint(temp: 90, rpm: g.limit)]
        let legacy: Profiles = ["smart-quiet": custom, "smart-balanced": custom, "smart-cool": custom, "work": custom]
        let migrated = Library.profiles(limit: g.limit, saved: legacy)
        precondition(migrated["work"] == custom && migrated.count == 5)
        for (title, key, rpm) in [("安静", "smart-quiet", 2700.0), ("均衡", "smart-balanced", 3550.0), ("强冷", "smart-cool", 4150.0)] {
            panel.profile.selectItem(withTitle: title)
            panel.changeProfile()
            precondition(g.curve.valid(limit: g.limit) && g.curve.points == migrated[key])
            precondition(g.curve.rpm(at: 65) == rpm)
        }
        precondition(g.curve.rpm(at: 85) == g.limit)
        panel.profile.selectItem(withTitle: "全速")
        panel.changeProfile()
        precondition(g.curve.valid(limit: g.limit))
        precondition([12.0, 30, 55, 90, 105].allSatisfy { g.curve.rpm(at: $0) == g.limit })
        precondition(panel.loaded == actual)
        panel.apply()
        let full = try panel.store.read()
        precondition(full.enabled && full.points == migrated["smart-full"])
        precondition(panel.info.stringValue.isEmpty)
        panel.awaitingResponseSince = Date().addingTimeInterval(-7)
        panel.updateActions()
        precondition(panel.info.stringValue.contains("未响应"))
        let response = DaemonStatus(updated: Date(), temp: 64, smoothedTemp: 64, targetRPM: g.limit, mode: "curve", message: nil)
        panel.checkResponse(response)
        panel.updateActions()
        precondition(panel.info.stringValue.isEmpty)
        panel.profile.selectItem(withTitle:"安静")
        panel.changeProfile()
        precondition(panel.dirty == (actual.points != g.curve.points))
        panel.apply()
        let quiet = try panel.store.read()
        precondition(quiet.points == panel.profiles["smart-quiet"])
        panel.mode.selectedSegment = 0
        panel.toggleMode()
        let auto = try panel.store.read()
        precondition(!auto.enabled)
        panel.mode.selectedSegment = 1
        panel.toggleMode()
        let enabled = try panel.store.read()
        precondition(enabled.enabled)
        panel.speed.stringValue = "2650"
        panel.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        precondition(g.curve.points[g.selected].rpm == 2650)
        panel.undoEdit()
        precondition(g.curve.points[g.selected].rpm == 2700)
        panel.redoEdit()
        precondition(g.curve.points[g.selected].rpm == 2650)
        let initial = g.curve.points
        panel.addPoint()
        precondition(initial.count + 1 == g.curve.points.count)
        panel.removePoint()
        precondition(initial == g.curve.points)
        g.curve.move(3,to:130,rpm:12000,limit:g.limit)
        precondition(g.curve.valid(limit:g.limit))
        g.curve.move(g.curve.points.count-1,to:100,rpm:0,limit:g.limit)
        precondition(g.curve.points.last?.rpm == g.limit)
        panel.delay.doubleValue = 7.2
        panel.changeOptions(panel.delay)
        precondition(panel.delayValue.stringValue == "7 秒")
        panel.smooth.doubleValue = 12
        panel.changeOptions(panel.smooth)
        let threshold = actual.criticalTemp == 96 ? 95.0 : 96.0
        panel.critical.doubleValue = threshold
        panel.changeOptions(panel.critical)
        precondition(g.curve.smoothing == 12 && g.curve.criticalTemp == threshold)
        panel.undoEdit()
        precondition(g.curve.criticalTemp == actual.criticalTemp)
        panel.redoEdit()
        print("PASS: resizing, single settings page, full speed, quiet apply, timeout, sliders and stepper")
        panel.apply()
        let after = try panel.store.read()
        precondition(after.spinUpDelay == 7)
        do {
            try panel.store.commit(auto,replacing:quiet,limit:g.limit)
            fatalError("Stale write accepted")
        } catch StoreError.changed {}
        panel.reload()
        let menu = panel.quickMenu()
        panel.quickChoose(menu.item(withTitle: "全速")!)
        precondition(panel.loaded?.points == migrated["smart-full"])
        let cool = menu.item(withTitle:"强冷")!
        panel.quickChoose(cool)
        let quick = try panel.store.read()
        precondition(quick.points == panel.profiles["smart-cool"] && quick.enabled)
        let dbFile = SampleHardware.directory.appendingPathComponent("history.sqlite")
        let now = Date().timeIntervalSince1970
        do {
            let samples = ReadingStore(file:dbFile)!
            for t in [now-ReadingStore.week-500,now-20,now-18,now] {
                precondition(samples.append(Reading(time:t,average:57,hotspot:78,rpm1:3500,rpm2:3600,target:nil,mode:"auto",profile:"自定,义")))
            }
        }
        panel.readings = ReadingStore(file:dbFile)
        panel.tabs.selectedSegment = 1
        panel.changeTab()
        precondition(panel.historyPlot.rows.count == 2)
        precondition(panel.readings!.readings(since:0).count == 2)
        precondition(Reading.csv(panel.historyPlot.rows).contains("3500.0,3600.0,,auto,\"自定,义\""))
        precondition(panel.graph.isHidden && !panel.historyPlot.isHidden)
        print("PASS: undo, redo, quick switch, CSV values, recording, interval, retention, reopen")
        panel.tabs.selectedSegment = 0
        panel.changeTab()
        let savedCurve = SavedCurve(name:"强冷",points:quick.points)
        let imported = try SavedCurve.read(savedCurve.data(),limit:g.limit)
        precondition(imported.points == quick.points)
        let reversed = SavedCurve(name:"无效",points:quick.points.reversed())
        for data in [Data(),Data("{}".utf8),try reversed.data(),Data(count:65537)] {
            precondition((try? SavedCurve.read(data,limit:g.limit)) == nil)
        }
        let node = g.location(g.curve.points[5])
        let popup = g.editMenu(at:node)!
        precondition(popup.items.contains { $0.title.contains("提高") && $0.isEnabled })
        let before = g.curve
        g.adjust(rpmDelta:50)
        precondition(g.curve.points[5].rpm == 4200)
        panel.undoEdit()
        precondition(g.curve == before)
        let blank = NSPoint(x:g.x(62),y:g.y(2000))
        let insert = g.editMenu(at:blank)!.items[0]
        precondition(insert.isEnabled && insert.tag == 62)
        panel.insertHere(insert)
        precondition(g.curve.points[g.selected].temp == 62)
        panel.undoEdit()
        precondition(g.curve == before)
        panel.preferences.set("smart-quiet",forKey:"battery")
        panel.preferences.set("smart-balanced",forKey:"plugged")
        panel.detectPower(.plugged,online:true)
        precondition(panel.loaded == quick)
        panel.detectPower(.battery,online:true)
        precondition(panel.loaded?.points == panel.profiles["smart-quiet"])
        panel.quickChoose(cool)
        panel.detectPower(.battery,online:true)
        precondition(panel.loaded == quick)
        panel.detectPower(.plugged,online:false)
        precondition(panel.loaded == quick)
        panel.detectPower(.plugged,online:true)
        precondition(panel.loaded?.points == panel.profiles["smart-balanced"])
        panel.quickChoose(menu.item(withTitle:"系统自动")!)
        panel.detectPower(.battery,online:true)
        precondition(panel.loaded?.enabled == false)
        panel.quickChoose(cool)
        var saved = panel.profiles
        saved["test"] = quick.points
        panel.persist(saved,name:"test")
        precondition(panel.customName == "test")
        panel.preferences.set("test",forKey:"battery")
        saved["测试"] = saved.removeValue(forKey:"test")
        panel.persist(saved,name:"测试")
        precondition(panel.preferences.string(forKey:"battery") == "测试")
        saved.removeValue(forKey:"测试")
        panel.persist(saved,name:nil)
        precondition(panel.preferences.string(forKey:"battery") == nil)
        precondition(panel.profiles["smart-cool"] == quick.points)
        print("PASS: menu commands, curve import/export, power transition, manual override, profile rename")
        panel.readings = ReadingStore(file:dbFile)
        let recorded = panel.readings!.append(Reading(time:Date().timeIntervalSince1970, average:57,hotspot:72,
            rpm1:3621,rpm2:3640,target:3630,mode:"curve",profile:"强冷"))
        precondition(recorded)
        panel.updateHistory()
        panel.historyProfile.selectItem(withTitle:"强冷")
        panel.selectHistoryProfile()
        precondition(panel.historyPlot.rows.count == 1 && panel.historyPlot.rows.first?.profile == "强冷")
        panel.historyProfile.selectItem(at:0)
        panel.selectHistoryProfile()
        precondition(panel.historyPlot.rows.count == 3)
        print("PASS: history profile filter and reset")
        panel.graph.adjust(rpmDelta:50)
        let previewPoints = panel.graph.curve.points
        precondition(panel.dirty)
        panel.quickChoose(menu.item(withTitle:"系统自动")!)
        let pending = try panel.store.read()
        precondition(!pending.enabled && pending.points == quick.points)
        precondition(panel.graph.curve.points == previewPoints && panel.dirty)
        panel.undoEdit()
        precondition(!panel.dirty && !panel.graph.curve.enabled)
        panel.redoEdit()
        precondition(panel.graph.curve.points == previewPoints && panel.dirty)
        print("PASS: handoff preserves preview and undo/redo")
        let preview = panel.editState
        let undoCount = panel.undoStack.count
        let historyKey = panel.activeProfileKey
        panel.setLanguage(.english)
        precondition(panel.window.title == "Headroom" && panel.settings.window.title == "Headroom Settings")
        precondition(panel.diagnostics.window.title == "Fan Status")
        precondition(panel.quickMenu().item(withTitle: "Full Speed") != nil)
        precondition(panel.applyButton.title == "Apply Curve" && panel.source.numberOfItems == TempSource.allCases.count)
        precondition(panel.editState == preview && panel.undoStack.count == undoCount)
        precondition(panel.activeProfileKey == historyKey && panel.activeName == "System Auto")
        precondition(Library.historyLabel("强冷") == "Performance")
        precondition(Library.historyLabel("Balanced") == "Balanced (Custom)")
        precondition(Library.historyLabel("我的曲线") == "我的曲线")
        panel.tabs.selectedSegment = 1
        panel.rangePicker.selectedSegment = 2
        panel.changeTab()
        panel.historyProfile.selectItem(withTitle: "Performance")
        panel.selectHistoryProfile()
        precondition(panel.historyFilter == "强冷")
        precondition(Reading.csv(panel.historyPlot.rows).contains("Performance"))
        precondition(panel.mode.label(forSegment: 1) == "Curve Mode")
        panel.setLanguage(.chinese)
        precondition(panel.historyProfile.title == "强冷" && panel.rangePicker.selectedSegment == 2)
        precondition(panel.graph.isHidden && !panel.historyPlot.isHidden)
        precondition(panel.editState == preview && panel.undoStack.count == undoCount)
        precondition(panel.source.numberOfItems == TempSource.allCases.count)
        precondition(panel.quickMenu().item(withTitle: "全速") != nil)
        print("PASS: live language change, history labels, preview and undo preserved")
        precondition(panel.window.title == "Headroom" && panel.settings.window.title == "Headroom 设置")
        print("PASS: profile, edit, limits, system control, configuration conflict")
    } catch { fatalError(error.localizedDescription) }
}
