// Adapted from FanCurve, copyright 2026 Thijs De Clerck. See FanCurve-LICENSE.txt.
import Foundation

/// Point-in-time CPU and GPU die sensor readings.
public struct SensorSnapshot: Equatable {
    public let cpuTemps: [Double]
    public let gpuTemps: [Double]

    public init(cpuTemps: [Double], gpuTemps: [Double]) {
        self.cpuTemps = cpuTemps
        self.gpuTemps = gpuTemps
    }

    public var cpuMax: Double? { cpuTemps.max() }

    public var cpuAvg: Double? {
        guard !cpuTemps.isEmpty else { return nil }
        return cpuTemps.reduce(0, +) / Double(cpuTemps.count)
    }

    public var gpuMax: Double? { gpuTemps.max() }

    public var hottest: Double? { (cpuTemps + gpuTemps).max() }

    public func temperature(_ source: TempSource) -> Double? {
        switch source {
        case .cpuMax: return cpuMax
        case .cpuAvg: return cpuAvg
        case .gpuMax: return gpuMax
        case .hottest: return hottest
        case .smart: return SmartTempPolicy.effectiveTemp(base: cpuAvg, hotspot: hottest)
        }
    }
}

/// Smart temperature policy: tracks CPU average for low daily noise while blending toward
/// the CPU/GPU hotspot when a localized core or GPU heats up, with high-temp protection at 90 °C+.
enum SmartTempPolicy {
    static let deadband: Double = 8.0
    static let fullBlendGap: Double = 28.0
    static let highTempFloor: Double = 90.0

    static func blendWeight(base: Double, hotspot: Double) -> Double {
        let gap = hotspot - base
        if gap <= deadband { return 0 }
        return min(max((gap - deadband) / (fullBlendGap - deadband), 0), 1)
    }

    static func effectiveTemp(base: Double?, hotspot: Double?) -> Double? {
        switch (base, hotspot) {
        case (nil, nil):
            return nil
        case (nil, let h?):
            return h
        case (let b?, nil):
            return b
        case (let b?, let h?):
            if h >= highTempFloor { return max(b, h) }
            return b + blendWeight(base: b, hotspot: h) * max(h - b, 0)
        }
    }

    #if SERVICE || CHECK
    static func demand(curve: FanConfig, base: Double?, hotspot: Double) -> Double? {
        let peak = curve.percent(at: hotspot)
        guard let base, hotspot < highTempFloor else { return peak }
        guard let peak, let start = curve.points.first(where: { $0.percent != nil }) else { return nil }
        func blended(_ temperature: Double, _ low: Double) -> Double {
            low + blendWeight(base: temperature, hotspot: hotspot) * max(0, peak - low)
        }
        if base < start.temp, curve.points.first?.percent == nil {
            // As the gap shrinks, effective temperature has its minimum at
            // gap = fullBlendGap / 2. Use the minimum between here and start
            // so warming cannot turn the fans down or back off.
            let minimum = min(start.temp, max(base, hotspot - fullBlendGap / 2))
            guard let temperature = effectiveTemp(base: minimum, hotspot: hotspot),
                  let effective = curve.percent(at: temperature) else { return nil }
            let ceiling = blended(start.temp, start.percent ?? 0)
            // Even a convex ramp must reach the same value on both sides.
            let boundary = effectiveTemp(base: start.temp, hotspot: hotspot) ?? start.temp
            guard let limit = curve.percent(at: boundary), limit > 0 else { return 0 }
            return min(ceiling, effective * max(1, ceiling / limit))
        }
        // Each linear segment has a convex blend between the weight limits.
        // Keep its running maximum at curve knots and the current average.
        var demand = blended(base, curve.percent(at: base) ?? 0)
        for point in curve.points where point.temp < base {
            if let low = point.percent { demand = max(demand, blended(point.temp, low)) }
        }
        return demand
    }
    #endif
}

#if SERVICE || CHECK
/// Stateful fan control loop logic (smoothing, spin-up delay, hysteresis, critical protection).
public struct FanController {
    public struct Decision: Equatable {
        public enum Action: Equatable {
            case handBack(reason: String?)
            case waitForSpinUp(remaining: Double)
            case setManual(targets: [Double], mode: String)
        }

        public let action: Action
        public let status: DaemonStatus
        public let logMessage: String?

        public init(action: Action, status: DaemonStatus, logMessage: String? = nil) {
            self.action = action
            self.status = status
            self.logMessage = logMessage
        }
    }

    public let interval: Double
    public let hysteresis: Double
    var smoothedPrimary: Double?
    var smoothedHotspot: Double?
    public internal(set) var active = false
    private var wantedSince: TimeInterval?
    private var lastSource: TempSource?
    private var lastOutput: (percent: Double, uptime: TimeInterval)?

    public init(interval: Double = 2.0, hysteresis: Double = 3.0) {
        self.interval = interval
        self.hysteresis = hysteresis
    }

    public mutating func reset(clearSmoothing: Bool = false) {
        if clearSmoothing {
            smoothedPrimary = nil
            smoothedHotspot = nil
        }
        active = false
        wantedSince = nil
        lastOutput = nil
    }

    static func isCritical(snapshot: SensorSnapshot, config: FanConfig) -> Bool {
        guard let raw = snapshot.hottest ?? snapshot.temperature(config.source) else { return false }
        return raw >= config.criticalTemp
    }

    private func smooth(previous: Double?, raw: Double, smoothing: Double) -> Double {
        // Rising temps react 3x faster than falling ones so we never lag behind a heat spike.
        let tau = max(smoothing, 0.1) / (raw > (previous ?? raw) ? 3 : 1)
        let alpha = 1 - exp(-interval / tau)
        return previous.map { $0 + alpha * (raw - $0) } ?? raw
    }

    private func limitedPercent(_ requested: Double, hotspot: Double, fans: [Fan], uptime: TimeInterval) -> Double {
        guard let lastOutput else { return requested }
        let rising = requested > lastOutput.percent
        let rpmPerSecond: Double
        switch hotspot {
        case 90...:
            if rising { return requested }
            rpmPerSecond = 100
        case 85...: rpmPerSecond = rising ? 120 : 70
        case 80...: rpmPerSecond = rising ? 90 : 50
        default: rpmPerSecond = rising ? 60 : 50
        }

        // Keep one percentage across fans. The widest RPM range sets the pace.
        let span = fans.reduce(0.0) { max($0, $1.max - $1.min) }
        // An immediate retry gets no extra step. A delayed tick gets at most one.
        let elapsed = min(interval, max(0, uptime - lastOutput.uptime))
        let change = rpmPerSecond * elapsed * 100 / span
        return min(lastOutput.percent + change, max(lastOutput.percent - change, requested))
    }

    public mutating func step(
        config: FanConfig,
        snapshot: SensorSnapshot,
        fans: [Fan],
        now: Date = Date(),
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Decision {
        let rawDisplay = snapshot.temperature(config.source)
        if lastSource != config.source || !config.enabled || rawDisplay == nil {
            smoothedPrimary = nil
            smoothedHotspot = nil
            wantedSince = nil
            lastSource = config.source
        }

        guard config.enabled else {
            let wasActive = active
            reset()
            let msg = wasActive ? "fans → macOS (curve disabled)" : nil
            return Decision(
                action: .handBack(reason: "curve disabled"),
                status: DaemonStatus(updated: now, temp: rawDisplay, smoothedTemp: nil, percent: nil, targets: [], mode: "auto", message: "curve disabled"),
                logMessage: msg
            )
        }

        guard config.valid, fans.validFans else {
            reset(clearSmoothing: true)
            return Decision(action: .handBack(reason: "invalid settings or fan readings"),
                status: DaemonStatus(updated: now, temp: rawDisplay, smoothedTemp: nil,
                    percent: nil, targets: [], mode: "error", message: "Invalid curve or fan readings"))
        }

        guard let rawDisplay else {
            let wasActive = active
            reset()
            let msg = wasActive ? "fans → macOS" : nil
            return Decision(
                action: .handBack(reason: nil),
                status: DaemonStatus(updated: now, temp: nil, smoothedTemp: nil, percent: nil, targets: [], mode: "error", message: "no temperature reading — macOS in control"),
                logMessage: msg
            )
        }

        let smoothedDisplay: Double
        let rawTarget: Double?
        let hystTarget: Double?
        if config.source == .smart {
            let rawHotspot = snapshot.hottest ?? rawDisplay
            let sHotspot = smooth(previous: smoothedHotspot, raw: rawHotspot, smoothing: config.smoothing)
            smoothedHotspot = sHotspot

            if let rawBase = snapshot.cpuAvg {
                smoothedPrimary = smooth(previous: smoothedPrimary, raw: rawBase, smoothing: config.smoothing)
            } else {
                smoothedPrimary = nil
            }

            smoothedDisplay = SmartTempPolicy.effectiveTemp(base: smoothedPrimary, hotspot: sHotspot) ?? sHotspot

            rawTarget = SmartTempPolicy.demand(curve: config, base: smoothedPrimary, hotspot: sHotspot)
            hystTarget = SmartTempPolicy.demand(
                curve: config,
                base: smoothedPrimary.map { $0 + hysteresis },
                hotspot: sHotspot + hysteresis
            )
        } else {
            smoothedDisplay = smooth(previous: smoothedPrimary, raw: rawDisplay, smoothing: config.smoothing)
            smoothedPrimary = smoothedDisplay
            smoothedHotspot = nil
            rawTarget = config.percent(at: smoothedDisplay)
            hystTarget = config.percent(at: smoothedDisplay + hysteresis)
        }

        if Self.isCritical(snapshot: snapshot, config: config) {
            let rawCritical = snapshot.hottest ?? rawDisplay
            let wasActive = active
            let targets = fans.map(\.max)
            active = true
            wantedSince = nil
            lastOutput = (100, uptime)
            let msg = wasActive ? nil : String(format: "critical %.1f °C → fans max", rawCritical)
            return Decision(
                action: .setManual(targets: targets, mode: "critical"),
                status: DaemonStatus(updated: now, temp: rawCritical, smoothedTemp: smoothedDisplay, percent: 100, targets: targets, mode: "critical", message: nil),
                logMessage: msg
            )
        }

        let wantActive = (active ? hystTarget : rawTarget) != nil

        if !wantActive {
            let wasActive = active
            reset()
            let reason = String(format: "%.1f °C, below curve minimum", smoothedDisplay)
            let msg = wasActive ? "fans → macOS (\(reason))" : nil
            return Decision(
                action: .handBack(reason: reason),
                status: DaemonStatus(updated: now, temp: rawDisplay, smoothedTemp: smoothedDisplay, percent: nil, targets: [], mode: "auto", message: "below curve minimum — macOS idle"),
                logMessage: msg
            )
        }

        // In the cooldown band, ramp toward the minimum until handoff.
        // An explicit constant full-speed curve takes effect as soon as startup allows.
        let percent = config.points.first?.percent == 100 ? 100 : limitedPercent(
            rawTarget ?? 0, hotspot: snapshot.hottest ?? rawDisplay, fans: fans, uptime: uptime
        )
        var spinUpLog: String?
        if !active {
            let since = wantedSince ?? uptime
            wantedSince = since
            let waited = uptime - since
            if waited < config.spinUpDelay {
                let remaining = config.spinUpDelay - waited
                return Decision(
                    action: .waitForSpinUp(remaining: remaining),
                    status: DaemonStatus(
                        updated: now,
                        temp: rawDisplay,
                        smoothedTemp: smoothedDisplay,
                        percent: nil, targets: [],
                        mode: "auto",
                        message: String(format: "waiting — fans start in %.0f s if it stays warm", remaining)
                    )
                )
            }
            spinUpLog = String(format: "%.1f °C → fans on (%.1f%%)", smoothedDisplay, percent)
        }

        active = true
        wantedSince = nil
        lastOutput = (percent, uptime)
        let targets = fans.map { $0.rpm(at: percent) }
        return Decision(
            action: .setManual(targets: targets, mode: "curve"),
            status: DaemonStatus(updated: now, temp: rawDisplay, smoothedTemp: smoothedDisplay, percent: percent, targets: targets, mode: "curve", message: nil),
            logMessage: spinUpLog
        )
    }
}

#endif
