// Adapted from FanCurve, copyright 2026 Thijs De Clerck. See FanCurve-LICENSE.txt.
import Foundation

/// What temperature the curve follows.
public enum TempSource: String, Codable, CaseIterable, Identifiable {
    case smart, cpuMax, cpuAvg, gpuMax, hottest

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .smart: return tr("智能")
        case .cpuMax: return tr("CPU 最高")
        case .cpuAvg: return tr("CPU 平均")
        case .gpuMax: return tr("GPU 最高")
        case .hottest: return tr("CPU / GPU 最高")
        }
    }
}

public struct Fan: Identifiable, Equatable {
    public let id: Int
    public let actual: Double
    public let target: Double
    public let min: Double
    public let max: Double
    public let manual: Bool

    var valid: Bool {
        min > 0 && max > min && max <= 20000 && (0...30000).contains(actual)
            && (0...30000).contains(target)
    }

    static func tracking(actual: Double, target rpm: Double) -> Bool {
        actual > 0 && abs(actual - rpm) <= Swift.max(200, rpm * 0.10)
    }

    func rpm(at percent: Double) -> Double {
        let speed = min + (max - min) * Swift.min(100, Swift.max(0, percent)) / 100
        return Swift.max(min, Swift.min(max, speed.rounded()))
    }

    func percent(at rpm: Double) -> Double? {
        guard rpm > 0, valid else { return nil }
        return Swift.max(0, Swift.min(100, (rpm - min) * 100 / (max - min)))
    }

    public init(id: Int, actual: Double, target: Double, min: Double, max: Double, manual: Bool) {
        self.id = id; self.actual = actual; self.target = target; self.min = min; self.max = max; self.manual = manual
    }
}

extension Array where Element == Fan {
    var validFans: Bool {
        !isEmpty && enumerated().allSatisfy { $0.offset == $0.element.id && $0.element.valid }
    }

    var speeds: String {
        map { String(format: "%.0f", $0.actual) }.joined(separator: " / ")
    }
}

/// Apple Silicon sensor/fan map (M5 Pro verified; M1–M4 per exelban/stats).
/// Tp* / Te* / Ts* / Tm* = CPU core clusters (Te = M1–M4 efficiency cores), Tg* = GPU. Keys ending in "P" in the Ts range
/// (Ts0P, Ts1P) are chassis/palm-rest sensors, not the die, so they're excluded.
public final class Hardware {
    private static func systemString(_ key: String) -> String {
        var length = 0
        guard sysctlbyname(key, nil, &length, nil, 0) == 0, length > 0 else { return "?" }
        var buffer = [CChar](repeating: 0, count: length)
        guard sysctlbyname(key, &buffer, &length, nil, 0) == 0 else { return "?" }
        return String(cString: buffer)
    }

    static let model = systemString("hw.model")
    static let chip = systemString("machdep.cpu.brand_string")

    var canControl: Bool {
        guard fanCount > 0, let count = smc.readDouble("FNum"), count == Double(fanCount) else { return false }
        if hasFtst && !validSwitch("Ftst") { return false }
        return (0..<fanCount).allSatisfy { index in
            guard validSwitch(modeKey(index)),
                  let maxRPM = smc.readDouble("F\(index)Mx"),
                  let target = try? smc.read("F\(index)Tg") else { return false }
            return target.accepts(maxRPM)
        }
    }

    private func validSwitch(_ key: String) -> Bool {
        guard let value = try? smc.read(key), value.accepts(1) else { return false }
        return value.double == 0 || value.double == 1
    }

    public let smc: SMC
    public let cpuKeys: [String]
    public let gpuKeys: [String]
    public let fanCount: Int
    /// "F0md" on M5, "F0Md" on M1–M4.
    private let modeKeys: [String]
    /// M1–M4 need Ftst=1 before thermalmonitord lets go of the fans; M5 has no Ftst key.
    private let hasFtst: Bool

    public init() throws {
        let smc = try SMC()
        self.smc = smc
        let keys = smc.allKeys()
        func plausible(_ k: String) -> Bool {
            guard let v = smc.readDouble(k) else { return false }
            return v > 5 && v < 130
        }
        cpuKeys = keys.filter { ["Tp", "Te", "Ts", "Tm"].contains(where: $0.hasPrefix) && !($0.hasPrefix("Ts") && $0.hasSuffix("P")) && plausible($0) }
        gpuKeys = keys.filter { $0.hasPrefix("Tg") && plausible($0) }
        // SMC fan keys reserve one digit for the fan index.
        let count = smc.readDouble("FNum") ?? 0
        fanCount = (1...10).contains(count) && count.rounded() == count ? Int(count) : 0
        modeKeys = (0..<fanCount).map { index in
            let lower = "F\(index)md"
            return smc.readDouble(lower) != nil ? lower : "F\(index)Md"
        }
        hasFtst = (try? smc.read("Ftst")) != nil
    }

    private func modeKey(_ i: Int) -> String { modeKeys[i] }

    #if SERVICE
    private func writeRetrying(_ key: String, _ value: Double, attempts: Int, delay: useconds_t = 100_000,
                               shouldContinue: () -> Bool = { true }) throws {
        for n in 1...attempts {
            if !shouldContinue() { throw CancellationError() }
            do { try smc.write(key, value: value); return } catch { if n == attempts { throw error }; usleep(delay) }
        }
    }

    #endif
    private func values(_ keys: [String]) -> [Double] {
        keys.compactMap { smc.readDouble($0) }.filter { $0 > 5 && $0 < 130 }
    }

    public func cpuTemps() -> [Double] { values(cpuKeys) }
    public func gpuTemps() -> [Double] { values(gpuKeys) }

    public func sensorSnapshot() -> SensorSnapshot {
        SensorSnapshot(cpuTemps: cpuTemps(), gpuTemps: gpuTemps())
    }

    public func temperature(_ source: TempSource) -> Double? {
        sensorSnapshot().temperature(source)
    }

    public func fans() -> [Fan] {
        (0..<fanCount).map { i in
            Fan(id: i,
                actual: smc.readDouble("F\(i)Ac") ?? .nan,
                target: smc.readDouble("F\(i)Tg") ?? .nan,
                min: smc.readDouble("F\(i)Mn") ?? 0,
                max: smc.readDouble("F\(i)Mx") ?? 0,
                manual: (smc.readDouble(modeKey(i)) ?? 0) != 0)
        }
    }

    #if SERVICE
    // MARK: control (root only)

    // A new target can interrupt acquisition. Preserve the remaining Ftst
    // settling time across the immediate retry on the serial control queue.
    private var ftstReadyAt: TimeInterval = 0

    // Mode writes are asynchronous. Require three consistent samples after the write.
    private func waitForMode(shouldContinue: () -> Bool = { true }, _ matches: () -> Bool) -> Bool {
        var consecutive = 0
        for _ in 0..<30 {
            usleep(50_000)
            guard shouldContinue() else { return false }
            consecutive = matches() ? consecutive + 1 : 0
            if consecutive == 3 { return true }
        }
        return false
    }

    public func setManual(fan i: Int, rpm: Double, shouldContinue: () -> Bool) throws {
        guard modeKeys.indices.contains(i), let minRPM = smc.readDouble("F\(i)Mn"),
              let maxRPM = smc.readDouble("F\(i)Mx"), rpm >= minRPM, rpm <= maxRPM,
              validSwitch(modeKey(i)) else { throw SMCError.badType("F\(i)Tg", "invalid fan limits or mode") }
        guard shouldContinue() else { throw CancellationError() }
        // A successful mode write alone does not prove thermalmonitord has yielded.
        let acquiring = hasFtst && smc.readDouble("Ftst") != 1
        if acquiring {
            try writeRetrying("Ftst", 1, attempts: 100, delay: 50_000, shouldContinue: shouldContinue)
            ftstReadyAt = ProcessInfo.processInfo.systemUptime + 3
        }
        while ProcessInfo.processInfo.systemUptime < ftstReadyAt {
            usleep(250_000)
            guard shouldContinue() else { throw CancellationError() }
        }
        if hasFtst && smc.readDouble("Ftst") != 1 {
            throw SMCError.unconfirmed("Ftst")
        }
        if smc.readDouble(modeKey(i)) != 1 {
            try writeRetrying(modeKey(i), 1, attempts: hasFtst ? 100 : 1, shouldContinue: shouldContinue)
            guard waitForMode(shouldContinue: shouldContinue, { smc.readDouble(modeKey(i)) == 1 }) else {
                guard shouldContinue() else { throw CancellationError() }
                throw SMCError.unconfirmed(modeKey(i))
            }
        } else if !acquiring, smc.readDouble("F\(i)Tg") == rpm,
                  let actual = smc.readDouble("F\(i)Ac"), Fan.tracking(actual: actual, target: rpm) {
            return
        }
        try writeRetrying("F\(i)Tg", rpm, attempts: 10, delay: 50_000, shouldContinue: shouldContinue)
    }

    public func setAuto(fan i: Int) throws {
        try smc.write(modeKey(i), value: 0)
    }

    var automatic: Bool {
        if hasFtst && smc.readDouble("Ftst") != 0 { return false }
        return fanCount > 0 && (0..<fanCount).allSatisfy { smc.readDouble(modeKey($0)) == 0 }
    }

    /// Hands every fan back to macOS. On M1–M4 clearing Ftst returns control to thermalmonitord.
    @discardableResult
    public func setAllAuto() -> Bool {
        ftstReadyAt = 0
        if hasFtst, (smc.readDouble("Ftst") ?? 0) != 0 { try? writeRetrying("Ftst", 0, attempts: 10, delay: 50_000) }
        for i in 0..<fanCount { try? setAuto(fan: i) }
        return waitForMode { automatic }
    }
    #endif
}
