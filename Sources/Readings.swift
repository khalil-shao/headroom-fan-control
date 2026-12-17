import AppKit
import SQLite3

struct Reading {
    let time: Double
    let average: Double
    let hotspot: Double
    let rpm1: Double
    let rpm2: Double
    let target: Double?
    let mode: String
    let profile: String

    var rpm: Double { (rpm1 + rpm2) / 2 }

    static func csv(_ rows: [Reading]) -> String {
        let formatter = ISO8601DateFormatter()
        var csv = "time_utc,cpu_mean_c,hotspot_c,fan1_rpm,fan2_rpm,target_rpm,mode,profile\r\n"
        for row in rows {
            let date = formatter.string(from: Date(timeIntervalSince1970: row.time))
            let values = [row.average, row.hotspot, row.rpm1, row.rpm2].map { String(format:"%.1f", $0) }
            var name = Library.historyLabel(row.profile).replacingOccurrences(of:"\"", with:"\"\"")
            if let first = name.first, "=+-@".contains(first) { name = "'" + name }
            let fields = [date] + values + [row.target.map { String(Int($0)) } ?? "", row.mode, "\"\(name)\""]
            csv += fields.joined(separator:",") + "\r\n"
        }
        return csv
    }
}

// Keep samples in chronological order and use indexed time ranges.
final class ReadingStore {
    private var db: OpaquePointer?
    var interval = 10.0
    private var lastSave = 0.0
    private var lastPrune = 0.0
    static let week = 7.0 * 86400

    init?(file: URL) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch { return nil }
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { return nil }
        let sql = """
            CREATE TABLE IF NOT EXISTS samples (
                t REAL PRIMARY KEY, avg REAL, hot REAL, leftRPM REAL, rightRPM REAL,
                target REAL, mode TEXT, profile TEXT
            ) WITHOUT ROWID
            """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { return nil }
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    func append(_ row: Reading) -> Bool {
        guard row.time - lastSave >= interval - 0.5 || row.time < lastSave else { return true }
        var query: OpaquePointer?
        let sql = "INSERT OR REPLACE INTO samples VALUES (?,?,?,?,?,?,?,?)"
        guard sqlite3_prepare_v2(db,sql,-1,&query,nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(query) }
        for (n,value) in [row.time,row.average,row.hotspot,row.rpm1,row.rpm2].enumerated() {
            sqlite3_bind_double(query,Int32(n+1),value)
        }
        if let target = row.target { sqlite3_bind_double(query,6,target) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(query,7,row.mode,-1,copy)
        sqlite3_bind_text(query,8,row.profile,-1,copy)
        guard sqlite3_step(query) == SQLITE_DONE else { return false }
        lastSave = row.time
        if row.time - lastPrune > 3600 {
            let prune = "DELETE FROM samples WHERE t < \(row.time - Self.week)"
            guard sqlite3_exec(db,prune,nil,nil,nil) == SQLITE_OK else { return false }
            lastPrune = row.time
        }
        return true
    }

    func readings(since start: Double) -> [Reading] {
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
        while sqlite3_step(query) == SQLITE_ROW {
            result.append(Reading(time:number(0), average:number(1), hotspot:number(2), rpm1:number(3), rpm2:number(4),
                                  target:sqlite3_column_type(query,5) == SQLITE_NULL ? nil : number(5),
                                  mode:text(6), profile:text(7)))
        }
        return result
    }
}

final class HistoryPlot: NSView {
    var rows: [Reading] = [] {
        didSet { prepareSeries() }
    }
    private var series: [(NSBezierPath, NSColor)] = []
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

    // Cache the large traces across pointer movements. Raw samples remain available for export.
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
        prepareLine(\.rpm,6000,accent)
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
            text("\(i*1500)",x:bounds.width-25,y:y,color:accent)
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
            clock.dateFormat = "M/d HH:mm:ss"
            let stamp = clock.string(from:Date(timeIntervalSince1970:row.time))
            hover?(stamp + "   " + Library.historyLabel(row.profile) + String(format:tr("   平均 %.1f°   热点 %.1f°   双风扇 %.0f / %.0f RPM"),row.average,row.hotspot,row.rpm1,row.rpm2))
        }
    }
}
