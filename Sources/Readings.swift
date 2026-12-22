import AppKit
import SQLite3

struct ReadingStats: Codable {
    let count: Int
    let cpuMin: Double
    let cpuMax: Double
    let hotspotMean: Double
    let hotspotMin: Double
    let fanMax: [Double]
}

struct Reading {
    let time: Double
    let average: Double
    let hotspot: Double
    let speeds: [Double]
    let targets: [Double]
    let mode: String
    let profile: String
    var stats: ReadingStats?
    var count: Int { stats?.count ?? 1 }

    var rpm: Double { speeds.reduce(0, +) / Double(max(1, speeds.count)) }

    static func csv(_ rows: [Reading]) -> String {
        let formatter = ISO8601DateFormatter()
        let indices = 0..<(rows.map { $0.speeds.count }.max() ?? 0)
        let columns = ["time_utc", "cpu_mean_c", "hotspot_max_c"]
            + indices.map { "fan\($0+1)_rpm" }
            + indices.map { "fan\($0+1)_target_rpm" }
            + ["mode", "profile", "sample_count", "cpu_min_c", "cpu_max_c", "hotspot_mean_c", "hotspot_min_c"]
            + indices.map { "fan\($0+1)_max_rpm" }
        var csv = columns.joined(separator: ",") + "\r\n"
        for row in rows {
            let date = formatter.string(from: Date(timeIntervalSince1970: row.time))
            var values = [row.average, row.hotspot].map { String(format:"%.1f", $0) }
            values += indices.map { row.speeds.indices.contains($0) ? String(format: "%.1f", row.speeds[$0]) : "" }
            values += indices.map { row.targets.indices.contains($0) ? String(format: "%.0f", row.targets[$0]) : "" }
            var name = Library.historyLabel(row.profile).replacingOccurrences(of:"\"", with:"\"\"")
            if let first = name.first, "=+-@".contains(first) { name = "'" + name }
            var fields = [date] + values + [row.mode, "\"\(name)\"", String(row.count)]
            let temperatures = [row.stats?.cpuMin ?? row.average, row.stats?.cpuMax ?? row.average,
                                row.stats?.hotspotMean ?? row.hotspot, row.stats?.hotspotMin ?? row.hotspot]
            fields += temperatures.map { String(format: "%.1f", $0) }
            let peaks = row.stats?.fanMax ?? row.speeds
            fields += indices.map { peaks.indices.contains($0) ? String(format: "%.1f", peaks[$0]) : "" }
            csv += fields.joined(separator:",") + "\r\n"
        }
        return csv
    }
}

// One input per second. Never combine two profiles, control modes or sessions.
struct ReadingWindow {
    private var samples: [Reading] = []

    mutating func add(_ sample: Reading, seconds: Int) -> Reading? {
        var previous: Reading?
        if let last = samples.last,
           last.profile != sample.profile || last.mode != sample.mode ||
           last.speeds.count != sample.speeds.count || last.targets.count != sample.targets.count ||
           sample.time <= last.time || sample.time - last.time > 1.75 {
            previous = finish()
        }
        samples.append(sample)
        if samples.count >= seconds { return finish() }
        return previous
    }

    mutating func finish() -> Reading? {
        guard let last = samples.last else { return nil }
        defer { samples.removeAll(keepingCapacity: true) }
        func mean(_ values: [Double]) -> Double {
            values.reduce(0, +) / Double(values.count)
        }
        let cpu = samples.map(\.average)
        let hot = samples.map(\.hotspot)
        let speeds = last.speeds.indices.map { i in samples.map { $0.speeds[i] } }
        let stats = ReadingStats(count: samples.count, cpuMin: cpu.min() ?? last.average,
                                 cpuMax: cpu.max() ?? last.average, hotspotMean: mean(hot),
                                 hotspotMin: hot.min() ?? last.hotspot,
                                 fanMax: speeds.map { $0.max() ?? 0 })
        let targets = last.targets.indices.map { i in mean(samples.map { $0.targets[i] }) }
        return Reading(time: last.time, average: mean(cpu), hotspot: hot.max() ?? last.hotspot,
                       speeds: speeds.map(mean), targets: targets, mode: last.mode,
                       profile: last.profile, stats: stats)
    }
}

// Keep samples in chronological order and use indexed time ranges.
final class ReadingStore {
    private var db: OpaquePointer?
    private var lastPrune = -TimeInterval.infinity
    private var cachedRows: [Reading] = []
    private var cachedStart = Double.infinity
    static let week = 7.0 * 86400

    init?(file: URL) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch { return nil }
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 1000)
        let sql = """
            CREATE TABLE IF NOT EXISTS samples (
                t REAL PRIMARY KEY, avg REAL, hot REAL, speeds TEXT, targets TEXT,
                mode TEXT, profile TEXT
            ) WITHOUT ROWID
            """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { return nil }
        // Keep the user's local history when moving from two fixed columns to arrays.
        if sqlite3_table_column_metadata(db, nil, "samples", "leftRPM", nil, nil, nil, nil, nil) == SQLITE_OK {
            let migrate = """
                BEGIN IMMEDIATE;
                ALTER TABLE samples RENAME TO oldSamples;
                \(sql);
                INSERT INTO samples SELECT t, avg, hot, json_array(leftRPM, rightRPM),
                    CASE WHEN target IS NULL THEN '[]' ELSE json_array(target, target) END,
                    mode, profile FROM oldSamples;
                DROP TABLE oldSamples;
                COMMIT;
                """
            guard sqlite3_exec(db, migrate, nil, nil, nil) == SQLITE_OK else { return nil }
        }
        // A null summary represents a single historical observation.
        if sqlite3_table_column_metadata(db, nil, "samples", "stats", nil, nil, nil, nil, nil) != SQLITE_OK {
            guard sqlite3_exec(db, "ALTER TABLE samples ADD COLUMN stats TEXT", nil, nil, nil) == SQLITE_OK
            else { return nil }
        }
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    func append(_ row: Reading, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        var query: OpaquePointer?
        let sql = "INSERT OR REPLACE INTO samples VALUES (?,?,?,?,?,?,?,?)"
        guard sqlite3_prepare_v2(db,sql,-1,&query,nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(query) }
        for (n, value) in [row.time, row.average, row.hotspot].enumerated() {
            sqlite3_bind_double(query, Int32(n + 1), value)
        }
        guard !row.speeds.isEmpty, let speeds = try? JSONEncoder().encode(row.speeds),
              let targets = try? JSONEncoder().encode(row.targets) else { return false }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(query, 4, String(decoding: speeds, as: UTF8.self), -1, copy)
        sqlite3_bind_text(query, 5, String(decoding: targets, as: UTF8.self), -1, copy)
        sqlite3_bind_text(query, 6, row.mode, -1, copy)
        sqlite3_bind_text(query, 7, row.profile, -1, copy)
        if let stats = row.stats {
            guard let data = try? JSONEncoder().encode(stats) else { return false }
            sqlite3_bind_text(query, 8, String(decoding: data, as: UTF8.self), -1, copy)
        }
        guard sqlite3_step(query) == SQLITE_DONE else { return false }
        if row.time >= cachedStart {
            if let previous = cachedRows.last, previous.time >= row.time {
                clearCache()
            } else {
                cachedRows.append(row)
            }
        }
        if uptime - lastPrune > 3600 {
            let prune = "DELETE FROM samples WHERE t < \(row.time - Self.week)"
            guard sqlite3_exec(db,prune,nil,nil,nil) == SQLITE_OK else { return false }
            lastPrune = uptime
            cachedRows.removeAll { $0.time < row.time - Self.week }
        }
        return true
    }

    func readings(since start: Double) -> [Reading] {
        // Only this store writes history. Reuse the decoded rows while the chart is open.
        if start >= cachedStart {
            cachedRows.removeAll { $0.time < start }
            cachedStart = start
            return cachedRows
        }
        var result = [Reading]()
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(db,"SELECT * FROM samples WHERE t >= ? ORDER BY t",-1,&query,nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(query) }
        sqlite3_bind_double(query,1,start)
        func number(_ i: Int32) -> Double { sqlite3_column_double(query,i) }
        func text(_ i: Int32) -> String {
            guard let value = sqlite3_column_text(query,i) else { return "" }
            return String(cString:value)
        }
        let decoder = JSONDecoder()
        while sqlite3_step(query) == SQLITE_ROW {
            guard let speeds = try? decoder.decode([Double].self, from: Data(text(3).utf8)), !speeds.isEmpty,
                  let targets = try? decoder.decode([Double].self, from: Data(text(4).utf8)) else { continue }
            let stats = sqlite3_column_type(query, 7) == SQLITE_NULL ? nil :
                try? decoder.decode(ReadingStats.self, from: Data(text(7).utf8))
            result.append(Reading(time: number(0), average: number(1), hotspot: number(2),
                                  speeds: speeds, targets: targets, mode: text(5), profile: text(6), stats: stats))
        }
        cachedRows = result
        cachedStart = start
        return result
    }

    func clearCache() {
        cachedStart = .infinity
        cachedRows.removeAll()
    }
}

final class HistoryPlot: NSView {
    var rows: [Reading] = [] {
        didSet { prepareSeries() }
    }
    private var rpmScale = 6000.0
    private(set) var series: [(NSBezierPath, NSColor)] = []
    var gapLimit: Double = 35
    var range: Double = 900
    var end = Date().timeIntervalSince1970
    var hover: ((String?) -> Void)?
    var pointer: NSPoint?
    private var tracking: NSTrackingArea?
    private let clock = DateFormatter()
    private var area: NSRect { NSRect(x:42,y:30,width:bounds.width-94,height:bounds.height-54) }
    private var start: Double { max(end-range, min(rows.first?.time ?? end, end-60)) }
    private func x(_ time: Double) -> Double { area.minX + (time-start) / (end-start) * area.width }

    override func setFrameSize(_ newSize: NSSize) {
        let previous = bounds.size
        super.setFrameSize(newSize)
        if bounds.size != previous { prepareSeries() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let item = NSTrackingArea(rect:bounds,options:[.mouseMoved,.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self)
        addTrackingArea(item)
        tracking = item
    }
    override func mouseExited(with event: NSEvent) {
        pointer = nil
        hover?(nil)
        needsDisplay = true
    }
    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from:nil)
        updateHover()
        needsDisplay = true
    }
    private func nearest(to position: CGFloat) -> Reading? {
        guard !rows.isEmpty else { return nil }
        var lo = 0, hi = rows.count
        while lo < hi {
            let mid = (lo + hi)/2
            if x(rows[mid].time) < position { lo = mid + 1 } else { hi = mid }
        }
        let a = rows[max(0,lo-1)], b = rows[min(rows.count-1,lo)]
        return abs(x(a.time)-position) < abs(x(b.time)-position) ? a : b
    }

    // Cache the large traces across pointer movements. All stored intervals remain available for export.
    private func prepareSeries() {
        series = []
        func prepareLine(_ key: KeyPath<Reading,Double>, _ scale: Double, _ color: NSColor) {
            func point(_ row: Reading) -> NSPoint {
                NSPoint(x:x(row.time), y:area.minY + min(1,row[keyPath:key]/scale)*area.height)
            }
            let path = NSBezierPath()
            var previous = 0.0
            let starts = NSBezierPath()
            for row in rows {
                let p = point(row)
                if row.time - previous > gapLimit {
                    path.move(to:p)
                    starts.appendOval(in:NSRect(x:p.x-1,y:p.y-1,width:2,height:2))
                } else { path.line(to:p) }
                previous = row.time
            }
            path.lineWidth = 1.8
            path.lineJoinStyle = .round
            path.append(starts)
            series.append((path,color))
        }
        prepareLine(\.average,120,.systemBlue)
        prepareLine(\.hotspot,120,.systemOrange)
        rpmScale = max(6000, ceil((rows.map(\.rpm).max() ?? 0) / 1000) * 1000)
        prepareLine(\.rpm, rpmScale, accent)
        if pointer != nil { updateHover() }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect:bounds,xRadius:14,yRadius:14).fill()
        func text(_ string: String, x: Double, y: Double, color: NSColor = .secondaryLabelColor) {
            let line = NSAttributedString(string:string,attributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:11,weight:.medium),.foregroundColor:color])
            line.draw(at:NSPoint(x:x-line.size().width/2,y:y-7))
        }
        switch end-start {
        case ..<300: clock.dateFormat = "HH:mm:ss"
        case 86400...: clock.dateFormat = "M/d HH:mm"
        default: clock.dateFormat = "HH:mm"
        }
        for i in 0...4 {
            let f = Double(i)/4
            let y = area.minY + f * area.height
            NSColor.separatorColor.setStroke()
            NSBezierPath.strokeLine(from:NSPoint(x:area.minX,y:y),to:NSPoint(x:area.maxX,y:y))
            text("\(i*30)°",x:21,y:y,color:.secondaryLabelColor)
            text("\(Int(f * rpmScale))",x:bounds.width-25,y:y,color:accent)
            let time = start + f*(end-start)
            text(clock.string(from:Date(timeIntervalSince1970:time)),x:x(time),y:14)
        }
        guard !rows.isEmpty else {
            text(tr("等待温度和转速读数"),x:bounds.midX,y:bounds.midY)
            return
        }
        for (line, color) in series {
            color.setStroke()
            line.stroke()
        }
        if let pointer, let row = nearest(to:pointer.x) {
            let px = x(row.time)
            NSColor.labelColor.withAlphaComponent(0.5).setStroke()
            NSBezierPath.strokeLine(from:NSPoint(x:px,y:area.minY),to:NSPoint(x:px,y:area.maxY))
        }
    }

    private func updateHover() {
        guard let pointer, let row = nearest(to: pointer.x) else { hover?(nil); return }
        clock.dateFormat = "M/d HH:mm:ss"
        let stamp = clock.string(from:Date(timeIntervalSince1970:row.time))
        func speeds(_ values: [Double]) -> String {
            values.map { String(format: "%.0f", $0) }.joined(separator: " / ")
        }
        let profile = Library.historyLabel(row.profile)
        if let stats = row.stats {
            let temperatures = tr("CPU 均值 %.1f°（%.1f–%.1f°）   热点均值 %.1f°（%.1f–%.1f°）",
                                  row.average, stats.cpuMin, stats.cpuMax,
                                  stats.hotspotMean, stats.hotspotMin, row.hotspot)
            let fans = tr("风扇均速 %@   峰值 %@ RPM", speeds(row.speeds), speeds(stats.fanMax))
            hover?("\(stamp)   \(temperatures)\n\(fans)   ·   \(profile)")
        } else {
            hover?(stamp + "   " + profile + tr("   平均 %.1f°   热点 %.1f°   风扇 %@ RPM",
                                                row.average, row.hotspot, speeds(row.speeds)))
        }
    }
}
