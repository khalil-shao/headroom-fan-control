// Adapted from FanCurve, copyright 2026 Thijs De Clerck. See FanCurve-LICENSE.txt.
import Foundation

public struct CurvePoint: Codable, Hashable {
    public var temp: Double   // °C
    /// nil hands control to macOS. Zero is the minimum running speed.
    public var percent: Double?

    public init(temp: Double, percent: Double?) {
        self.temp = temp
        self.percent = percent
    }

    private enum CodingKeys: CodingKey { case temp, percent }

    // Require an explicit null for automatic points so a missing key fails decoding.
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        temp = try fields.decode(Double.self, forKey: .temp)
        percent = try fields.decode(Double?.self, forKey: .percent)
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(temp, forKey: .temp)
        try fields.encode(percent, forKey: .percent)
    }
}

public struct FanConfig: Codable, Equatable {
    public static let defaultSmoothing: Double = 9
    public static let defaultSpinUpDelay: Double = 10
    public static let smoothingRange: ClosedRange<Double> = 1...12
    public static let spinUpDelayRange: ClosedRange<Double> = 0...20
    public static let legacySmoothingRange: ClosedRange<Double> = 1...20
    public static let legacySpinUpDelayRange: ClosedRange<Double> = 0...60

    /// false = macOS controls the fans (daemon hands control back).
    public var enabled: Bool = false
    public var source: TempSource = .smart
    public var points: [CurvePoint] = []
    /// Seconds of exponential smoothing on the temperature, so fans don't spike on short bursts.
    public var smoothing: Double = FanConfig.defaultSmoothing
    /// Above this temperature fans always go to max, regardless of the curve.
    public var criticalTemp: Double = 95
    /// Idle fans only start once the curve has asked for them continuously this long (seconds),
    /// so short bursts (app launches, page loads) don't wake them. Critical temps bypass it.
    public var spinUpDelay: Double = FanConfig.defaultSpinUpDelay

    public init() {}

    public var valid: Bool {
        // Keep legacy upper bounds valid so existing config.json files keep loading and running.
        guard (2...61).contains(points.count), points.last?.percent == 100,
              Self.legacySmoothingRange.contains(smoothing),
              Self.legacySpinUpDelayRange.contains(spinUpDelay),
              (80...100).contains(criticalTemp) else { return false }
        var previousTemp = 29.0
        var previousPercent = -1.0
        for point in points {
            guard (30...90).contains(point.temp), point.temp.rounded() == point.temp,
                  point.temp > previousTemp else { return false }
            if let percent = point.percent {
                guard (0...100).contains(percent), percent >= previousPercent else { return false }
                previousPercent = percent
            } else if previousPercent >= 0 { return false }
            previousTemp = point.temp
        }
        return true
    }

    /// Automatic points form a separate region below the first running point.
    public func percent(at temp: Double) -> Double? {
        guard let first = points.first, temp > first.temp else { return points.first?.percent }
        for (a, b) in zip(points, points.dropFirst()) where temp <= b.temp {
            if temp == b.temp { return b.percent }
            guard let low = a.percent, let high = b.percent else { return nil }
            return low + (high - low) * (temp - a.temp) / (b.temp - a.temp)
        }
        return points.last?.percent
    }
}

/// State the daemon publishes so the app can show whether it's actually in control.
public struct DaemonStatus: Codable, Equatable {
    public var updated: Date
    public var temp: Double?
    public var smoothedTemp: Double?
    public var percent: Double?
    public var targets: [Double]
    public var mode: String
    public var message: String?
    public var clientActive: Bool?
    var verification: ControlVerification?
}

// The app holds an exclusive kernel lock for its lifetime. Closing the last
// descriptor (including on SIGKILL) releases it even if the file remains.
final class AppSession {
    static let file = Paths.dir.appendingPathComponent("Headroom.session")
    static let timeout: TimeInterval = 15
    private var descriptor: Int32 = -1
    private var renewed = -TimeInterval.infinity

    #if !SERVICE
    func renew(at file: URL = AppSession.file, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if descriptor >= 0 && uptime - renewed < 4 { return }
        if descriptor < 0 {
            descriptor = open(file.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | O_EXLOCK, 0o600)
            guard descriptor >= 0 else { return }
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, futimes(descriptor, nil) == 0 else {
            end()
            return
        }
        renewed = uptime
    }

    func end() {
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
    }

    deinit { end() }
    #endif

    #if SERVICE || CHECK
    static func isActive(at file: URL = AppSession.file, now: Date = Date()) -> Bool {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, flock(fd, LOCK_SH | LOCK_NB) == -1,
              errno == EWOULDBLOCK else { return false }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        return abs(now.timeIntervalSince1970 - modified) < timeout
    }
    #endif
}

public enum Paths {
    public static let dir = URL(fileURLWithPath: "/Library/Application Support/FanCurve")
    public static let config = dir.appendingPathComponent("config.json")
    public static let status = dir.appendingPathComponent("status.json")

    public static func loadStatus() -> DaemonStatus? {
        guard let d = try? Data(contentsOf: status) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(DaemonStatus.self, from: d)
    }

    #if SERVICE
    public static func save(_ s: DaemonStatus) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try? enc.encode(s).write(to: status, options: .atomic)
    }
    #endif
}

#if SERVICE || CHECK
struct ServiceConfig {
    private(set) var value = FanConfig()
    private(set) var modified: Date?
    private var readFailed = false

    static func modificationDate(at file: URL = Paths.config) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    mutating func reload(at file: URL = Paths.config, log: (String) -> Void) {
        let date = Self.modificationDate(at: file)
        if let date, date == modified { return }
        guard let date, let decoded = Paths.loadConfig(at: file),
              Self.modificationDate(at: file) == date else {
            modified = nil
            value = FanConfig()
            if !readFailed { log("Configuration unavailable or invalid, disabling control") }
            readFailed = true
            return
        }
        modified = date
        value = decoded
        readFailed = false
        log("config loaded: enabled=\(value.enabled) source=\(value.source.rawValue) points=\(value.points.count)")
    }
}

extension Paths {
    static func loadConfig(at file: URL = config) -> FanConfig? {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        let limit = 65536
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= limit else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: limit + 1), data.count == info.st_size else { return nil }
        return try? JSONDecoder().decode(FanConfig.self, from: data)
    }
}
#endif
