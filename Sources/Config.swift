// Adapted from FanCurve, copyright 2026 Thijs De Clerck. See FanCurve-LICENSE.txt.
import Foundation

public struct CurvePoint: Codable, Hashable {
    public var temp: Double   // °C
    public var rpm: Double
    public init(temp: Double, rpm: Double) { self.temp = temp; self.rpm = rpm }
}

public struct FanConfig: Codable, Equatable {
    /// false = macOS controls the fans (daemon hands control back).
    public var enabled: Bool = false
    public var source: TempSource = .cpuMax
    public var points: [CurvePoint] = []
    /// Seconds of exponential smoothing on the temperature, so fans don't spike on short bursts.
    public var smoothing: Double = 6
    /// Above this temperature fans always go to max, regardless of the curve.
    public var criticalTemp: Double = 95
    /// Idle fans only start once the curve has asked for them continuously this long (seconds),
    /// so short bursts (app launches, page loads) don't wake them. Critical temps bypass it.
    public var spinUpDelay: Double = 15

    public init() {}

    /// Linear interpolation over the curve. Below the first point → first rpm, above the last → last rpm.
    public func rpm(at temp: Double) -> Double {
        let p = points.sorted { $0.temp < $1.temp }
        guard let first = p.first, let last = p.last else { return 0 }
        if temp <= first.temp { return first.rpm }
        if temp >= last.temp { return last.rpm }
        for (a, b) in zip(p, p.dropFirst()) where temp <= b.temp {
            let f = (temp - a.temp) / max(b.temp - a.temp, 0.001)
            return a.rpm + f * (b.rpm - a.rpm)
        }
        return last.rpm
    }
}

/// State the daemon publishes so the app can show whether it's actually in control.
public struct DaemonStatus: Codable, Equatable {
    public var updated: Date
    public var temp: Double?
    public var smoothedTemp: Double?
    public var targetRPM: Double?
    public var mode: String      // "curve", "auto", "critical", "error"
    public var message: String?
    public init(updated: Date, temp: Double?, smoothedTemp: Double?, targetRPM: Double?, mode: String, message: String?) {
        self.updated = updated; self.temp = temp; self.smoothedTemp = smoothedTemp
        self.targetRPM = targetRPM; self.mode = mode; self.message = message
    }
}

public enum Paths {
    public static let dir = URL(fileURLWithPath: "/Library/Application Support/FanCurve")
    public static let config = dir.appendingPathComponent("config.json")
    public static let status = dir.appendingPathComponent("status.json")

    #if SERVICE
    public static func loadConfig() -> FanConfig {
        guard let d = try? Data(contentsOf: config), let c = try? JSONDecoder().decode(FanConfig.self, from: d) else { return FanConfig() }
        return c
    }

    #endif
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
