import AppKit
import SQLite3

// All editor writes go to this run's temporary directory, including the first refresh.
struct SampleHardware {
    static let preferencesID = "local.headroom.check." + UUID().uuidString
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent(preferencesID)
    static let file = directory.appendingPathComponent("config.json")

    func sensorSnapshot() -> SensorSnapshot {
        SensorSnapshot(cpuTemps: [56, 60, 58, 66], gpuTemps: [55])
    }

    let canControl = true
    func fans() -> [Fan] {
        [Fan(id: 0, actual: 3190, target: 3200, min: 1200, max: 5779, manual: true),
         Fan(id: 1, actual: 3390, target: 3402, min: 1200, max: 6241, manual: true)]
    }

    var status: DaemonStatus {
        DaemonStatus(updated: Date(), temp: 60, smoothedTemp: 60, percent: 43.6777, targets: [3200, 3402], mode: "curve", message: nil, clientActive: true, verification: ControlVerification())
    }
}

private func checkController(_ config: FanConfig) {
    let start = Date(timeIntervalSince1970: 0)
    var controller = FanController()
    func step(_ seconds: Double, _ readings: SensorSnapshot, using curve: FanConfig) -> FanController.Decision {
        controller.step(config: curve, snapshot: readings, fans: SampleHardware().fans(),
                        now: start.addingTimeInterval(-seconds), uptime: seconds)
    }
    let warm = SampleHardware().sensorSnapshot()
    let hot = SensorSnapshot(cpuTemps: [58, 60], gpuTemps: [96])
    let missing = SensorSnapshot(cpuTemps: [], gpuTemps: [])
    precondition(step(0, warm, using: config).action == .waitForSpinUp(remaining: 5))
    precondition(step(2, hot, using: config).action == .setManual(targets: [5779, 6241], mode: "critical"))
    precondition(step(4, missing, using: config).action == .handBack(reason: nil))
    precondition(!controller.active)
    precondition(step(6, warm, using: config).action == .waitForSpinUp(remaining: 5))
    precondition(step(12, warm, using: config).status.mode == "curve")
    controller.reset(clearSmoothing: true)
    precondition(step(30, warm, using: config).action == .waitForSpinUp(remaining: 5))
    precondition(step(33, warm, using: config).action == .waitForSpinUp(remaining: 2))
    controller.reset(clearSmoothing: true)
    precondition(controller.smoothedPrimary == nil && controller.smoothedHotspot == nil)
    precondition(step(40, warm, using: config).action == .waitForSpinUp(remaining: 5))
    for source in [TempSource.cpuAvg, .cpuMax, .gpuMax] {
        var curve = config
        curve.source = source
        let spike = source == .gpuMax ? SensorSnapshot(cpuTemps: [96], gpuTemps: [55]) : hot
        precondition(FanController.isCritical(snapshot: spike, config: curve))
        precondition(step(41, spike, using: curve).action == .setManual(targets: [5779, 6241], mode: "critical"))
    }
    print("PASS: monotonic spin-up, interrupted warmup and critical protection across sources")
    var automatic = config
    automatic.enabled = false
    precondition(step(14, hot, using: automatic).status.mode == "auto" && !controller.active)
    var direct = config
    direct.spinUpDelay = 0
    direct.smoothing = 1
    let pair = SampleHardware().fans()
    let third = Fan(id: 2, actual: 1600, target: 1600, min: 1500, max: 7500, manual: false)
    func targets(_ fans: [Fan], _ temp: Double, _ curve: FanConfig) -> [Double] {
        var loop = FanController()
        let snapshot = SensorSnapshot(cpuTemps: [temp], gpuTemps: [])
        return loop.step(config: curve, snapshot: snapshot, fans: fans).status.targets
    }
    precondition(targets(pair, 60, direct) == [3200, 3402])
    precondition(targets(pair, 43.9, direct).isEmpty)
    precondition(targets(pair + [third], 44, direct) == [1200, 1200, 1500])
    precondition(targets(pair + [third], 90, direct) == [5779, 6241, 7500])
    precondition(targets(Array(pair.prefix(1)), 60, direct) == [3200])
    precondition(targets([], 60, direct).isEmpty)
    let broken = Fan(id: 1, actual: 0, target: 0, min: 0, max: 0, manual: false)
    precondition(targets([pair[0], broken], 60, direct).isEmpty)
    precondition(step(16, SensorSnapshot(cpuTemps: [46], gpuTemps: []), using: direct).status.targets == [1650, 1695])
    precondition(step(18, SensorSnapshot(cpuTemps: [42], gpuTemps: []), using: direct).status.targets == [1200, 1200])
    precondition(step(20, SensorSnapshot(cpuTemps: [38], gpuTemps: []), using: direct).status.mode == "auto")
    direct.points = Library.profiles(saved: [:])["smart-full"]!
    precondition(targets(pair, 30, direct) == [5779, 6241])
    direct.points[0].percent = 101
    precondition(targets(pair, 60, direct).isEmpty)
    print("PASS: independent fan limits, single and triple fans, automatic region and hysteresis")
    print("PASS: spin-up delay, raw GPU hotspot, sensor loss and system handoff")
}

private func checkCompatibility() {
    let hardware = SampleHardware()
    let pair = hardware.fans()
    let snapshot = hardware.sensorSnapshot()
    let cpuOnly = SensorSnapshot(cpuTemps: [64], gpuTemps: [])
    precondition(HardwareIssue.check(fans: pair, snapshot: snapshot, controls: true) == nil)
    precondition(HardwareIssue.check(fans: [pair[0]], snapshot: cpuOnly, controls: true) == nil)
    precondition(HardwareIssue.check(fans: [], snapshot: snapshot, controls: false) == .noFans)
    precondition(HardwareIssue.check(fans: pair, snapshot: nil, controls: false) == .unavailable)
    precondition(HardwareIssue.check(fans: pair, snapshot: snapshot, controls: false) == .control)
    precondition(HardwareIssue.check(fans: pair, snapshot: cpuOnly, controls: true, source: .gpuMax) == .source)
    let missing = SensorSnapshot(cpuTemps: [], gpuTemps: [70])
    precondition(HardwareIssue.check(fans: pair, snapshot: missing, controls: true) == .cpu)
    let invalid = Fan(id: 0, actual: .nan, target: 0, min: 0, max: 0, manual: false)
    precondition(HardwareIssue.check(fans: [invalid], snapshot: snapshot, controls: true) == .speed)
    precondition(!SMCValue(key: "F0Tg", type: "ui8 ", bytes: [0]).accepts(6000))
    precondition(!SMCValue(key: "F0Tg", type: "flt ", bytes: [0, 0]).accepts(6000))
    precondition(SMCValue(key: "F0Tg", type: "fpe2", bytes: [0, 0]).accepts(6000))
    let targets = pair.map(\.target)
    var feedback = FanFeedback()
    feedback.sent(targets)
    precondition(feedback.check(pair) == .waiting)
    feedback.sent(targets)
    precondition(feedback.check(pair) == .matched)
    let rejected = Fan(id: 1, actual: 3400, target: 2400, min: 1200, max: 6241, manual: true)
    precondition(feedback.check([pair[0], rejected]) == .waiting)
    feedback.sent(targets)
    guard case .failed = feedback.check([pair[0], rejected]) else { fatalError("Missed target rejection") }
    feedback = FanFeedback()
    let stuck = Fan(id: 1, actual: 0, target: 3402, min: 1200, max: 6241, manual: true)
    for _ in 1...5 {
        feedback.sent(targets)
        precondition(feedback.check([pair[0], stuck]) == .waiting)
    }
    feedback.sent(targets)
    guard case .stalled = feedback.check([pair[0], stuck]) else { fatalError("Missed stalled fan") }
    var recovery = ControlRecovery()
    recovery.sleep()
    precondition(recovery.waiting(now: 100, critical: true))
    recovery.settle(now: 100)
    precondition(recovery.waiting(now: 103, critical: false))
    precondition(!recovery.waiting(now: 103, critical: true))
    precondition(!recovery.waiting(now: 104, critical: false))
    precondition(!recovery.retryStall(critical: true))
    precondition(recovery.retryStall(critical: false))
    recovery.settle(now: 105)
    precondition(!recovery.retryStall(critical: false))
    feedback = FanFeedback()
    let firstStopped = Fan(id: 0, actual: 0, target: targets[0], min: 1200, max: 5779, manual: true)
    for tick in 1...5 {
        feedback.sent(targets)
        precondition(feedback.check([firstStopped, tick == 5 ? rejected : pair[1]]) == .waiting)
    }
    feedback.sent(targets)
    guard case .failed = feedback.check([firstStopped, rejected]) else { fatalError("Rejection must take priority") }
    precondition(!Fan.tracking(actual: 0, target: 1200))
    precondition(Fan.tracking(actual: 3300, target: 3000))
    precondition(!Fan.tracking(actual: 3301, target: 3000))
    feedback = FanFeedback()
    feedback.sent(targets)
    guard case .failed = feedback.check([pair[0]]) else { fatalError("Missed fan loss") }
    print("PASS: capability checks, missing sensors, encoding limits, target rejection, fan stall and loss")
}

private func checkDemand() {
    var curve = FanConfig()
    let profiles = Library.profiles(saved: [:])
    for name in Library.presetNames {
        curve.points = profiles[name]!
        let start = curve.points.first { $0.percent != nil }!.temp
        if name != "smart-full" {
            precondition(SmartTempPolicy.demand(curve: curve, base: start - 1, hotspot: start) == nil)
            precondition(SmartTempPolicy.demand(curve: curve, base: start, hotspot: start) == 0)
        }
        for gap in 0...30 {
            let hotspot = start + Double(gap)
            func demand(_ base: Double) -> Double {
                SmartTempPolicy.demand(curve: curve, base: base, hotspot: hotspot) ?? 0
            }
            var previous = 0.0
            for offset in -50...(gap * 10) {
                let value = demand(start + Double(offset) / 10)
                precondition(value + 1e-8 >= previous, "Decreasing demand for \(name) at gap \(gap)")
                previous = value
            }
            precondition(abs(demand(start - 1e-7) - demand(start)) < 1e-4)
            if gap == 20 && (name == "smart-turbo" || name == "smart-balanced") {
                let expected = name == "smart-turbo" ? 44.4 : 29.8755
                precondition(abs(demand(start) - expected) < 0.0001)
                precondition(abs(demand(start - 0.1) - expected) < 0.0001)
            }
        }
    }
    print("PASS: continuous, monotonic Smart demand across all five presets")
}

private func checkServiceConfig(_ data: Data) throws {
    let file = SampleHardware.directory.appendingPathComponent("daemon.json")
    let link = SampleHardware.directory.appendingPathComponent("link.json")
    let manager = FileManager.default
    try data.write(to: file)
    try manager.createSymbolicLink(at: link, withDestinationURL: file)
    precondition(Paths.loadConfig(at: link) == nil && Paths.loadConfig(at: SampleHardware.directory) == nil)
    try (data + Data(repeating: 32, count: 65536)).write(to: file)
    precondition(Paths.loadConfig(at: file) == nil)
    var cache = ServiceConfig()
    var logs = [String]()
    func reload() { cache.reload(at: file) { logs.append($0) } }
    try data.write(to: file)
    reload()
    precondition(cache.value.enabled)
    let date = Date(timeIntervalSince1970: 1000)
    try Data("{".utf8).write(to: file)
    try manager.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    reload()
    reload()
    precondition(!cache.value.enabled && cache.modified == nil && logs.count == 2)
    try data.write(to: file)
    try manager.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    reload()
    precondition(cache.value.enabled && cache.modified == date)
    print("PASS: bounded regular config reads, fail-safe disable and same-mtime recovery")
}

private func checkPlot(_ rows: [Reading]) {
    let plot = HistoryPlot(frame: NSRect(x: 0, y: 0, width: 604, height: 240))
    plot.end = rows.last!.time
    var callbacks = 0
    plot.hover = { _ in callbacks += 1 }
    plot.pointer = NSPoint(x: 100, y: 100)
    plot.rows = rows
    let top = plot.series[0].0.bounds.maxY
    plot.setFrameSize(NSSize(width: 604, height: 300))
    precondition(plot.series[0].0.bounds.maxY > top && callbacks > 0)
    let before = callbacks
    let image = NSImage(size: plot.bounds.size)
    image.lockFocus()
    plot.draw(plot.bounds)
    image.unlockFocus()
    precondition(callbacks == before)
    print("PASS: resized plot paths and side-effect-free hover drawing")
}

func runChecks(_ panel: Panel) {
    do {
        try FileManager.default.createDirectory(at: SampleHardware.directory, withIntermediateDirectories: false)
        defer {
            panel.readings = nil
            panel.preferences.removePersistentDomain(forName: SampleHardware.preferencesID)
            try? FileManager.default.removeItem(at: SampleHardware.directory)
        }
        var power = PowerRules()
        precondition(power.shouldRead(uptime: 0) && !power.shouldRead(uptime: 3) && power.shouldRead(uptime: 5))
        let sessionFile = SampleHardware.directory.appendingPathComponent("Headroom.session")
        let session = AppSession()
        precondition(!AppSession.isActive(at: sessionFile))
        session.renew(at: sessionFile, uptime: 0)
        let oldDate = Date(timeIntervalSince1970: 100)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: sessionFile.path)
        session.renew(at: sessionFile, uptime: 3)
        precondition(!AppSession.isActive(at: sessionFile))
        session.renew(at: sessionFile, uptime: 4)
        precondition(AppSession.isActive(at: sessionFile))
        precondition(!AppSession.isActive(at: sessionFile, now: Date().addingTimeInterval(16)))
        session.end()
        precondition(!AppSession.isActive(at: sessionFile))
        session.renew(at: sessionFile)
        precondition(AppSession.isActive(at: sessionFile))
        session.end()
        print("PASS: session lock, heartbeat timeout, quit and relaunch")
        let defaultsJSON = try Data(contentsOf: URL(fileURLWithPath: "Service/default.json"))
        var actual = try JSONDecoder().decode(FanConfig.self, from: defaultsJSON)
        precondition(!actual.enabled && actual.source == .smart)
        precondition(panel.graph.curve.source == .smart)
        precondition(actual.valid)
        precondition(actual.points == Library.profiles(saved: [:])["smart-balanced"])
        actual.enabled = true
        try JSONEncoder().encode(actual).write(to: panel.store.file)
        checkDemand()
        try checkServiceConfig(JSONEncoder().encode(actual))
        for issue in [HardwareIssue.unavailable, .noFans, .speed, .control, .cpu, .source] {
            precondition(AppLanguage.english.text(issue.rawValue, bundle: nil) == AppLanguage.english.text(issue.rawValue))
        }
        for source in TempSource.allCases {
            precondition(AppLanguage.english.text(source.label, bundle: nil) == AppLanguage.english.text(source.label))
        }
        print("PASS: standalone helper English fallback")
        checkController(actual)
        checkCompatibility()
        panel.showEditor()
        let g = panel.graph
        let image = panel.page
        image.layoutSubtreeIfNeeded()
        precondition(panel.validSensors && !panel.dirty && panel.loaded == actual)
        precondition(panel.source.itemTitles.first == "智能" && panel.source.indexOfSelectedItem == 0)
        panel.source.selectItem(withTitle: "CPU 最高")
        panel.changeSource()
        precondition(g.curve.source == .cpuMax)
        panel.apply()
        panel.reload()
        precondition(panel.source.title == "CPU 最高" && g.curve.source == .cpuMax)
        panel.source.selectItem(at: 0)
        panel.changeSource()
        panel.apply()
        precondition(panel.loaded == actual)
        print("PASS: Smart first and selected by default, saved temperature source restored")
        precondition(panel.diagnostics.report.contains("Fans: 2"))
        precondition(panel.diagnostics.report.contains("Fan control: untested"))
        panel.serviceStatus?.clientActive = false
        panel.updateActions()
        precondition(!panel.mode.isEnabled(forSegment: 1) && panel.info.stringValue.contains("会话"))
        panel.serviceStatus?.mode = "releasing"
        panel.updateActions()
        precondition(panel.info.stringValue.contains("交还"))
        panel.refresh()
        panel.serviceStatus?.verification?.failure = "Fan 2 rejected mode or target RPM"
        panel.updateActions()
        precondition(!panel.mode.isEnabled(forSegment: 1) && panel.mode.isEnabled(forSegment: 0))
        precondition(panel.quickMenu().item(withTitle: "全速")?.isEnabled == false)
        precondition(panel.diagnostics.report.contains("Failure: Fan 2"))
        panel.refresh()
        panel.hardwareIssue = .noFans
        panel.updateActions()
        precondition(!panel.applyButton.isEnabled && panel.info.stringValue.contains("仅监控"))
        panel.refresh()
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
        let custom = [CurvePoint(temp: 45, percent: nil), CurvePoint(temp: 90, percent: 100)]
        let legacy: Profiles = ["smart-quiet": custom, "smart-balanced": custom, "smart-cool": custom, "work": custom]
        let migrated = Library.profiles(saved: legacy)
        precondition(migrated["work"] == custom && migrated.count == 6)
        for (title, key, rpm) in [("安静", "smart-quiet", 2700.0), ("均衡", "smart-balanced", 3550.0), ("强冷", "smart-cool", 4150.0), ("极速冷", "smart-turbo", 4936.0)] {
            panel.profile.selectItem(withTitle: title)
            panel.changeProfile()
            precondition(g.curve.valid && g.curve.points == migrated[key])
            precondition(g.rpm(CurvePoint(temp: 65, percent: g.curve.percent(at: 65))) == rpm)
        }
        precondition(g.curve.percent(at: 85) == 100)
        panel.profile.selectItem(withTitle: "全速")
        panel.changeProfile()
        precondition(g.curve.valid)
        precondition([12.0, 30, 55, 90, 105].allSatisfy { g.curve.percent(at: $0) == 100 })
        precondition(panel.loaded == actual)
        panel.apply()
        let full = try panel.store.read()
        precondition(full.enabled && full.points == migrated["smart-full"])
        precondition(panel.info.stringValue.isEmpty)
        panel.awaitingResponseSince = Date().addingTimeInterval(-7)
        panel.updateActions()
        precondition(panel.info.stringValue.contains("未响应"))
        let response = DaemonStatus(updated: Date(), temp: 64, smoothedTemp: 64, percent: 100, targets: [5779, 6241], mode: "curve", message: nil)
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
        precondition(g.rpm(g.curve.points[g.selected]) == 2650)
        panel.undoEdit()
        precondition(g.rpm(g.curve.points[g.selected]) == 2700)
        panel.redoEdit()
        precondition(g.rpm(g.curve.points[g.selected]) == 2650)
        panel.percentage.stringValue = "33"
        panel.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: panel.percentage))
        precondition(g.curve.points[g.selected].percent == 33 && panel.speed.stringValue == "2711")
        panel.undoEdit()
        let fans = g.fans
        g.fans = []
        panel.sync()
        let old = g.curve.points[g.selected]
        precondition(panel.speed.stringValue == "—")
        panel.temperature.stringValue = "  \(Int(old.temp) + 1)  "
        panel.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: panel.temperature))
        precondition(g.curve.points[g.selected] == CurvePoint(temp: old.temp + 1, percent: old.percent))
        panel.undoEdit()
        let undo = panel.undoStack, redo = panel.redoStack
        g.dragging = true
        let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: panel.window.windowNumber, context: nil, eventNumber: 0,
                                     clickCount: 1, pressure: 1)!
        g.mouseDragged(with: drag)
        g.mouseUp(with: drag)
        precondition(!redo.isEmpty && panel.undoStack == undo && panel.redoStack == redo)
        g.fans = fans
        panel.sync()
        print("PASS: temperature edits and drag history without a primary fan")
        let initial = g.curve.points
        panel.addPoint()
        precondition(initial.count + 1 == g.curve.points.count)
        panel.removePoint()
        precondition(initial == g.curve.points)
        g.curve.move(3,to:130,percent:150)
        precondition(g.curve.valid)
        g.curve.move(g.curve.points.count-1,to:100,percent:nil)
        precondition(g.curve.points.last?.percent == 100)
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
            try panel.store.commit(auto,replacing:quiet)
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
        precondition(panel.historySeconds == 5)
        panel.preferences.set(1, forKey: "intervalIndex")
        precondition(panel.historySeconds == 5)
        panel.preferences.set(30, forKey: "historySeconds")
        precondition(panel.historySeconds == 30)
        panel.preferences.removeObject(forKey: "historySeconds")
        var window = ReadingWindow()
        func sample(_ second: Int, profile: String = "均衡", mode: String = "curve") -> Reading {
            Reading(time: Double(second), average: Double(50 + second), hotspot: second == 2 ? 90 : 65,
                    speeds: [second == 3 ? 4000 : 3000, 3500], targets: [3100, 3600],
                    mode: mode, profile: profile)
        }
        for second in 0..<4 { precondition(window.add(sample(second), seconds: 5) == nil) }
        let summary = window.add(sample(4), seconds: 5)!
        precondition(summary.count == 5 && summary.average == 52 && summary.hotspot == 90)
        precondition(summary.stats?.cpuMin == 50 && summary.stats?.cpuMax == 54)
        precondition(summary.stats?.hotspotMean == 70 && summary.stats?.hotspotMin == 65)
        precondition(summary.speeds == [3200, 3500] && summary.stats?.fanMax == [4000, 3500])
        precondition(window.add(sample(5), seconds: 5) == nil)
        precondition(window.add(sample(6, profile: "强冷"), seconds: 5)?.profile == "均衡")
        precondition(window.add(sample(7, profile: "强冷", mode: "critical"), seconds: 5)?.mode == "curve")
        precondition(window.add(sample(80, profile: "强冷", mode: "critical"), seconds: 5)?.time == 7)
        precondition(window.finish()?.time == 80 && window.finish() == nil)
        let statsFile = SampleHardware.directory.appendingPathComponent("stats.sqlite")
        let statsStore = ReadingStore(file: statsFile)!
        precondition(statsStore.append(summary))
        let rows = statsStore.readings(since: 0)
        precondition(rows.first?.stats?.fanMax == [4000, 3500])
        precondition(Reading.csv(rows).contains("5,50.0,54.0,70.0,65.0,4000.0,3500.0"))
        print("PASS: five-second summaries, peaks, mode and profile changes, sleep gap, storage and CSV")

        let dbFile = SampleHardware.directory.appendingPathComponent("history.sqlite")
        var oldDB: OpaquePointer?
        precondition(sqlite3_open(dbFile.path, &oldDB) == SQLITE_OK)
        let schema = """
            CREATE TABLE samples(t REAL PRIMARY KEY, avg REAL, hot REAL, leftRPM REAL,
                rightRPM REAL, target REAL, mode TEXT, profile TEXT) WITHOUT ROWID;
            INSERT INTO samples VALUES (1, 55, 60, 2600, 2602, 2601, 'curve', '均衡');
            """
        precondition(sqlite3_exec(oldDB, schema, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(oldDB)
        let now = Date().timeIntervalSince1970
        do {
            let samples = ReadingStore(file:dbFile)!
            let previous = samples.readings(since: 0)
            precondition(previous.first?.speeds == [2600, 2602] && previous.first?.targets == [2601, 2601])
            for (index, t) in [now-ReadingStore.week-500,now-20,now].enumerated() {
                precondition(samples.append(Reading(time:t,average:57,hotspot:78,speeds:[3500,3600],targets:[],mode:"auto",profile:"自定,义"), uptime: Double(index) * 3601))
            }
        }
        panel.readings = ReadingStore(file:dbFile)
        panel.tabs.selectedSegment = 1
        panel.changeTab()
        precondition(panel.historyPlot.rows.count == 2)
        checkPlot(panel.historyPlot.rows)
        precondition(panel.readings!.readings(since:0).count == 2)
        precondition(Reading.csv(panel.historyPlot.rows).contains("3500.0,3600.0,,,auto,\"自定,义\""))
        precondition(panel.graph.isHidden && !panel.historyPlot.isHidden)
        print("PASS: undo, redo, quick switch, CSV values, recording, interval, retention, reopen")
        panel.tabs.selectedSegment = 0
        panel.changeTab()
        let savedCurve = SavedCurve(name:"强冷",points:quick.points)
        let imported = try SavedCurve.read(savedCurve.data())
        precondition(imported.points == quick.points)
        let reversed = SavedCurve(name:"无效",points:quick.points.reversed())
        for data in [Data(),Data("{}".utf8),try reversed.data(),Data(count:65537)] {
            precondition((try? SavedCurve.read(data)) == nil)
        }
        let node = g.location(g.curve.points[6])
        let popup = g.editMenu(at:node)!
        precondition(popup.items.contains { $0.title.contains("提高") && $0.isEnabled })
        let before = g.curve
        g.adjust(rpmDelta:50)
        precondition(g.rpm(g.curve.points[6]) == 4200)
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
            speeds:[3621,3640],targets:[3630,3875],mode:"curve",profile:"强冷"))
        precondition(recorded)
        let exported = Reading.csv(panel.readings!.readings(since: 0))
        precondition(exported.contains("fan1_target_rpm,fan2_target_rpm") && exported.contains("3630,3875,curve"))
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
        precondition(panel.source.itemTitles.first == "Smart" && panel.source.indexOfSelectedItem == 0)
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
