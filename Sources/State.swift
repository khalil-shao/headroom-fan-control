import Foundation

typealias Profiles = [String: [CurvePoint]]

enum StoreError: LocalizedError {
    case changed, unsupported, invalid
    var errorDescription: String? {
        switch self {
        case .changed: return tr("配置已在别处更新，请先点「还原」")
        case .unsupported: return tr("无法识别当前风扇配置")
        case .invalid: return tr("请检查温度顺序、转速范围及高温端点")
        }
    }
}

struct ConfigStore {
    var file = Paths.config

    func read() throws -> FanConfig {
        let data = try Data(contentsOf: file)
        let result = try JSONDecoder().decode(FanConfig.self, from: data)
        guard (2...100).contains(result.points.count),
              result.points.allSatisfy({ (0...150).contains($0.temp) && (0...30000).contains($0.rpm) })
        else { throw StoreError.unsupported }
        return result
    }

    // Preserve any additional keys used by a newer backend.
    func commit(_ value: FanConfig, replacing last: FanConfig, limit: Double) throws {
        if value.enabled && !value.valid(limit: limit) { throw StoreError.invalid }
        let data = try Data(contentsOf: file)
        guard try JSONDecoder().decode(FanConfig.self, from: data) == last else { throw StoreError.changed }
        guard var stored = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let edits = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any]
        else { throw StoreError.unsupported }
        stored.merge(edits) { _, new in new }
        let output = try JSONSerialization.data(withJSONObject: stored, options: [.prettyPrinted, .sortedKeys])
        guard try Data(contentsOf: file) == data else { throw StoreError.changed }
        try output.write(to: file, options: .atomic)
    }
}

extension FanConfig {
    func valid(limit: Double) -> Bool {
        guard limit > 0, (2...61).contains(points.count),
              (1...20).contains(smoothing), (0...60).contains(spinUpDelay),
              (80...100).contains(criticalTemp),
              let end = points.last, end.temp <= 90, end.rpm == limit else { return false }
        return points.allSatisfy { (30...90).contains($0.temp) && (0...limit).contains($0.rpm) }
            && zip(points, points.dropFirst()).allSatisfy { $1.temp - $0.temp >= 1 && $1.rpm >= $0.rpm }
    }

    mutating func move(_ index: Int, to temp: Double, rpm: Double, limit: Double) {
        guard points.indices.contains(index) else { return }
        let lower = index > 0 ? points[index - 1] : CurvePoint(temp: 29, rpm: 0)
        let upper = index + 1 < points.count ? points[index + 1] : CurvePoint(temp: 91, rpm: limit)
        points[index].temp = max(lower.temp + 1, min(upper.temp - 1, temp.rounded()))
        points[index].rpm = index == points.count - 1 ? limit : min(upper.rpm, max(lower.rpm, rpm.rounded()))
    }

    mutating func insert(at temp: Double, limit: Double) -> Int? {
        let t = temp.rounded()
        guard (30...90).contains(t), !points.contains(where: { abs($0.temp - t) < 1 }),
              let index = points.firstIndex(where: { $0.temp > t }) else { return nil }
        let estimate = min(limit, rpm(at: t).rounded())
        points.insert(CurvePoint(temp: t, rpm: estimate), at: index)
        return index
    }
}

enum Library {
    static let presetNames = ["smart-quiet", "smart-balanced", "smart-cool", "smart-full"]

    static func load(limit: Double) -> Profiles {
        let data = UserDefaults.standard.data(forKey: "curves")
            ?? UserDefaults(suiteName: "local.fancurve.app")?.data(forKey: "customProfiles")
        let saved = data.flatMap { try? JSONDecoder().decode(Profiles.self, from: $0) } ?? [:]
        return profiles(limit: limit, saved: saved)
    }

    static func profiles(limit: Double, saved: Profiles) -> Profiles {
        // Both the original import and Breeze 1.0 saved built-ins next to user curves.
        var curves = saved.filter { name, points in
            var config = FanConfig()
            config.points = points
            return !presetNames.contains(name) && config.valid(limit: limit)
        }
        func curve(_ points: [(Double, Double)]) -> [CurvePoint] {
            points.map { CurvePoint(temp: $0.0, rpm: min(limit, $0.1)) }
        }
        curves["smart-quiet"] = curve([
            (40, 0), (46, 1200), (50, 1750), (55, 2100), (60, 2400), (65, 2700),
            (70, 3000), (75, 3450), (80, 4150), (85, 5050), (90, limit)
        ])
        curves["smart-balanced"] = curve([
            (40, 0), (45, 1500), (50, 2250), (55, 2750), (60, 3200), (65, 3550),
            (70, 3950), (75, 4400), (80, 4850), (85, 5400), (90, limit)
        ])
        curves["smart-cool"] = curve([
            (40, 0), (45, 1800), (50, 2700), (55, 3300), (60, 3800), (65, 4150),
            (70, 4550), (75, 5000), (80, 5450), (85, limit)
        ])
        curves["smart-full"] = curve([(30, limit), (90, limit)])
        return curves
    }

    static func save(_ profiles: Profiles, defaults: UserDefaults = .standard) throws {
        let custom = profiles.filter { !presetNames.contains($0.key) }
        defaults.set(try JSONEncoder().encode(custom), forKey: "curves")
    }

    static func profileKey(_ name: String) -> String {
        switch name {
        case "smart-full": return "全速"
        case "smart-cool": return "强冷"
        case "smart-balanced": return "均衡"
        case "smart-quiet": return "安静"
        default: return name
        }
    }

    private static let builtInLabels = presetNames.map(profileKey) + ["系统自动", "自定义", "未连接"]
    private static let reservedKeys = builtInLabels + ["沿用当前", "全部曲线"]
    static let reservedNames = Set(reservedKeys + reservedKeys.map(AppLanguage.english.text))

    static func historyLabel(_ key: String) -> String {
        if builtInLabels.contains(key) { return tr(key) }
        // An existing custom curve might already be named “Quiet” or “Balanced”.
        if reservedNames.contains(key), reservedKeys.contains(where: { tr($0) == key }) {
            return tr("%@（自定义）", key)
        }
        return key
    }

    static func label(_ name: String) -> String {
        historyLabel(profileKey(name))
    }
}
