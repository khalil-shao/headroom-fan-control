import Foundation
// FanCurve (MIT), copyright 2026 Thijs De Clerck. See FanCurve-LICENSE.txt.

// fancurved — applies the fan curve from /Library/Application Support/FanCurve/config.json.
// Runs as root via launchd. On SIGTERM, SIGINT or SIGHUP it requests macOS control.

setvbuf(stdout, nil, _IOLBF, 0)

func fail(_ msg: String) -> Never { FileHandle.standardError.write((msg + "\n").data(using: .utf8)!); exit(1) }

let hw: Hardware
do { hw = try Hardware() } catch { fail("cannot open SMC: \(error)") }

let args = CommandLine.arguments.dropFirst()

switch args.first {
case "sensors":
    let fans = hw.fans()
    print("Model:", Hardware.model, "macOS:", ProcessInfo.processInfo.operatingSystemVersionString)
    print("Fans:", fans.count)
    print("CPU sensors (\(hw.cpuKeys.count)):", hw.cpuKeys.joined(separator: " "))
    print("GPU sensors (\(hw.gpuKeys.count)):", hw.gpuKeys.joined(separator: " "))
    let snapshot = hw.sensorSnapshot()
    for s in TempSource.allCases { print(String(format: "%-34@ %.1f °C", s.label as NSString, snapshot.temperature(s) ?? .nan)) }
    for fan in fans {
        print(String(format: "Fan %d: %.0f rpm (target %.0f, range %.0f–%.0f, %@)",
                     fan.id + 1, fan.actual, fan.target, fan.min, fan.max, fan.manual ? "manual" : "auto"))
    }
    guard fans.validFans, snapshot.hottest != nil, hw.canControl else {
        fail("Fan control unavailable. Check temperature, speed ranges and mode keys.")
    }
    print("Read-only checks passed. Manual control requires hardware verification.")
    exit(0)

case "auto":
    hw.setAllAuto()
    guard hw.automatic else { fail("Could not confirm automatic fan control") }
    print("fans returned to macOS control")
    exit(0)

case "run", nil:
    break

default:
    fail("usage: fancurved [run | sensors | auto]")
}

// MARK: - daemon loop

let interval = 2.0
let hysteresis = 3.0          // °C below the activation point before handing back to macOS
var controller = FanController(interval: interval, hysteresis: hysteresis)

func log(_ msg: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    print("\(f.string(from: Date())) \(msg)")
}
var lastConfigMTime: Date?
var config = Paths.loadConfig()

// After a service restart, check for leftover manual control once. Once released,
// leave the hardware alone while the app is absent.
var releasePending = true

@discardableResult
func handBack(_ reason: String) -> Bool {
    if !hw.automatic { hw.setAllAuto() }
    releasePending = !hw.automatic
    if controller.active || releasePending {
        log(releasePending ? "handoff pending (\(reason))" : "fans → macOS (\(reason))")
    }
    controller.reset()
    return !releasePending
}

func publish(_ status: DaemonStatus, clientActive: Bool) {
    var report = status
    report.clientActive = clientActive
    if releasePending {
        report.mode = "error"
        report.message = "Could not confirm system control. Retrying."
    }
    Paths.save(report)
}

func suspendControl() {
    if controller.active || releasePending { handBack("Headroom session ended") }
    controller = FanController(interval: interval, hysteresis: hysteresis)
    publish(DaemonStatus(updated: Date(), temp: nil, smoothedTemp: nil, percent: nil,
                         targets: [], mode: "auto", message: "Headroom inactive"), clientActive: false)
}

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler {
        if controller.active || releasePending { handBack("signal \(sig)") }
        log("stopped")
        exit(0)
    }
    src.resume()
    signalSources.append(src)
}

func reloadConfigIfChanged() {
    let mtime = (try? FileManager.default.attributesOfItem(atPath: Paths.config.path))?[.modificationDate] as? Date
    guard mtime != lastConfigMTime else { return }
    lastConfigMTime = mtime
    config = Paths.loadConfig()
    log("config loaded: enabled=\(config.enabled) source=\(config.source.rawValue) points=\(config.points.count)")
}

func tick() {
    guard AppSession.isActive() else {
        suspendControl()
        return
    }
    if releasePending && !handBack("retry") {
        publish(DaemonStatus(updated: Date(), temp: nil, smoothedTemp: nil, percent: nil,
                             targets: [], mode: "error", message: nil), clientActive: true)
        return
    }
    reloadConfigIfChanged()
    let snapshot = hw.sensorSnapshot()
    let fans = hw.fans()
    let wasActive = controller.active
    let decision = controller.step(config: config, snapshot: snapshot, fans: hw.canControl ? fans : [])

    switch decision.action {
    case .handBack, .waitForSpinUp:
        if wasActive || fans.contains(where: \.manual) {
            handBack("automatic control")
        }
    case .setManual(let targets, _):
        do {
            for (fan, rpm) in zip(fans, targets) {
                try hw.setManual(fan: fan.id, rpm: rpm)
            }
        } catch is CancellationError {
            suspendControl()
            return
        } catch {
            handBack("write failed")
            publish(DaemonStatus(updated: Date(), temp: decision.status.temp,
                                 smoothedTemp: decision.status.smoothedTemp, percent: nil,
                                 targets: [], mode: "error", message: "\(error)"), clientActive: true)
            return
        }
        guard AppSession.isActive() else {
            suspendControl()
            return
        }
    }
    if let msg = decision.logMessage { log(msg) }
    publish(decision.status, clientActive: true)
}

try? FileManager.default.createDirectory(at: Paths.dir, withIntermediateDirectories: true)
log("fancurved started — \(hw.fanCount) fans, \(hw.cpuKeys.count) CPU sensors, \(hw.gpuKeys.count) GPU sensors")
let timer = DispatchSource.makeTimerSource(queue: .main)
timer.schedule(deadline: .now(), repeating: interval)
timer.setEventHandler(handler: tick)
timer.resume()
dispatchMain()
