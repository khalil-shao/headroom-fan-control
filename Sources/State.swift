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
        guard result.valid else { throw StoreError.unsupported }
        return result
    }

    func commit(_ value: FanConfig, replacing last: FanConfig) throws {
        if !value.valid { throw StoreError.invalid }
        let data = try Data(contentsOf: file)
        guard try JSONDecoder().decode(FanConfig.self, from: data) == last else { throw StoreError.changed }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let output = try encoder.encode(value)
        guard try Data(contentsOf: file) == data else { throw StoreError.changed }
        try output.write(to: file, options: .atomic)
    }
}

extension FanConfig {
    mutating func move(_ index: Int, to temp: Double, percent: Double?) {
        guard points.indices.contains(index) else { return }
        let lower = index > 0 ? points[index - 1] : CurvePoint(temp: 29, percent: nil)
        let upper = index + 1 < points.count ? points[index + 1] : CurvePoint(temp: 91, percent: 100)
        points[index].temp = max(lower.temp + 1, min(upper.temp - 1, temp.rounded()))
        guard index < points.count - 1 else { return }
        if let percent, let ceiling = upper.percent {
            points[index].percent = min(ceiling, max(lower.percent ?? 0, percent))
        } else {
            points[index].percent = lower.percent
        }
    }

    mutating func insert(at temp: Double) -> Int? {
        let t = temp.rounded()
        guard (30...90).contains(t), !points.contains(where: { $0.temp == t }),
              let index = points.firstIndex(where: { $0.temp > t }) else { return nil }
        let point = CurvePoint(temp: t, percent: percent(at: t))
        points.insert(point, at: index)
        return index
    }
}

enum Library {
    static let presetNames = ["smart-quiet", "smart-balanced", "smart-cool", "smart-turbo", "smart-full"]

    static func load() -> Profiles {
        let data = UserDefaults.standard.data(forKey: "curves")
        let saved = data.flatMap { try? JSONDecoder().decode(Profiles.self, from: $0) } ?? [:]
        return profiles(saved: saved)
    }

    static func profiles(saved: Profiles) -> Profiles {
        var curves = saved.filter { name, points in
            var config = FanConfig()
            config.points = points
            return !presetNames.contains(name) && config.valid
        }
        func curve(_ points: [(Double, Double?)]) -> [CurvePoint] {
            points.map { CurvePoint(temp: $0.0, percent: $0.1) }
        }
        curves["smart-quiet"] = curve([
            (40, nil), (46, 0.0), (50, 12.0114), (55, 19.6549), (60, 26.2066), (65, 32.7582),
            (70, 39.3099), (75, 49.1374), (80, 64.4245), (85, 84.0795), (90, 100)
        ])
        curves["smart-balanced"] = curve([
            (40, nil), (44, 0), (45, 6.5516), (50, 22.9308), (55, 33.8502), (60, 43.6777), (65, 51.3212),
            (70, 60.0568), (75, 69.8843), (80, 79.7117), (85, 91.7231), (90, 100)
        ])
        curves["smart-cool"] = curve([
            (40, nil), (43, 0), (45, 13.1033), (50, 32.7582), (55, 45.8615), (60, 56.781), (65, 64.4245),
            (70, 73.1601), (75, 82.9876), (80, 92.815), (85, 100)
        ])
        curves["smart-turbo"] = curve([
            (39, nil), (41, 0), (43, 24.0), (48, 43.0), (53, 57.0), (58, 68.0), (63, 78.0),
            (68, 87.0), (73, 95.0), (78, 100)
        ])
        curves["smart-full"] = curve([(30, 100), (90, 100)])
        return curves
    }

    static func save(_ profiles: Profiles, defaults: UserDefaults = .standard) throws {
        let custom = profiles.filter { !presetNames.contains($0.key) }
        defaults.set(try JSONEncoder().encode(custom), forKey: "curves")
    }

    static func profileKey(_ name: String) -> String {
        switch name {
        case "smart-full": return "全速"
        case "smart-turbo": return "极速冷"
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
