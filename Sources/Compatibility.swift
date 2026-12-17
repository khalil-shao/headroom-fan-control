import Foundation

enum HardwareIssue: String {
    case unavailable = "无法读取 Apple SMC"
    case noFans = "未检测到可调节的风扇"
    case speed = "风扇转速或范围无效"
    case control = "风扇控制接口不可用"
    case cpu = "无法读取 CPU 温度"
    case source = "所选温度来源不可用"

    static func check(fans: [Fan], snapshot: SensorSnapshot?, controls: Bool,
                      source: TempSource = .smart) -> HardwareIssue? {
        guard let snapshot else { return .unavailable }
        guard !fans.isEmpty else { return .noFans }
        guard fans.validFans else { return .speed }
        guard controls else { return .control }
        guard let cpu = snapshot.cpuAvg, cpu > 5 && cpu < 130 else { return .cpu }
        guard let selected = snapshot.temperature(source), selected > 5 && selected < 130 else { return .source }
        return nil
    }
}

enum CheckResult: String, Codable {
    case untested, checking, passed, failed

    var label: String {
        switch self {
        case .untested: return tr("待验证")
        case .checking: return tr("验证中")
        case .passed: return tr("已通过")
        case .failed: return tr("失败")
        }
    }
}

struct ControlVerification: Codable, Equatable {
    var control: CheckResult = .untested
    var handoff: CheckResult = .untested
    var failure: String?
    var blocked: Bool { failure != nil || control == .failed || handoff == .failed }
}

#if SERVICE || CHECK
/// Compare a fresh SMC sample to previously written targets, before the next write.
struct FanFeedback {
    private var recent: [[Double]] = []
    private var modeMisses: [Int] = []
    private var speedMisses: [Int] = []
    private var consecutiveMatches = 0

    mutating func sent(_ targets: [Double]) {
        if recent.last?.count != targets.count {
            self = FanFeedback()
            modeMisses = Array(repeating: 0, count: targets.count)
            speedMisses = modeMisses
        }
        recent.append(targets)
        if recent.count > 3 { recent.removeFirst() }
    }

    enum Result: Equatable {
        case waiting, matched, failed(String)
    }

    mutating func check(_ fans: [Fan]) -> Result {
        guard let expected = recent.last else { return .waiting }
        guard fans.validFans, fans.count == expected.count else {
            return .failed("Fan readings unavailable")
        }
        var matched = true
        for (index, fan) in fans.enumerated() {
            let accepted = fan.manual && abs(fan.target - expected[index]) <= 50
            // Allow mechanical lag when the curve changes during spin-up.
            let tracking = fan.actual > 0 && recent.contains { targets in
                let rpm = targets[index]
                return abs(fan.actual - rpm) <= max(200, rpm * 0.10)
            }
            modeMisses[index] = accepted ? 0 : modeMisses[index] + 1
            speedMisses[index] = tracking ? 0 : speedMisses[index] + 1
            if modeMisses[index] >= 2 { return .failed("Fan \(index + 1) rejected mode or target RPM") }
            if speedMisses[index] >= 6 { return .failed("Fan \(index + 1) did not reach the requested speed") }
            matched = matched && accepted && tracking
        }
        consecutiveMatches = matched ? consecutiveMatches + 1 : 0
        return consecutiveMatches >= 2 ? .matched : .waiting
    }
}
#endif
