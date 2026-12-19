import Foundation
import IOKit
import IOKit.pwr_mgt
// FanCurve (MIT), copyright 2026 Thijs De Clerck. See FanCurve-LICENSE.txt.

// fancurved — applies the fan curve from /Library/Application Support/FanCurve/config.json.
// Runs as root via launchd. On SIGTERM, SIGINT or SIGHUP it requests macOS control.

setvbuf(stdout, nil, _IOLBF, 0)

func fail(_ msg: String) -> Never { FileHandle.standardError.write((msg + "\n").data(using: .utf8)!); exit(1) }

let hw: Hardware
do { hw = try Hardware() } catch { fail("cannot open SMC: \(error)") }

let args = CommandLine.arguments.dropFirst()

switch args.first {
case "sensors", "preflight":
    let fans = hw.fans()
    print("Model:", Hardware.model, "macOS:", ProcessInfo.processInfo.operatingSystemVersionString)
    print("Chip:", Hardware.chip, "Fans:", fans.count)
    print("CPU sensors (\(hw.cpuKeys.count)):", hw.cpuKeys.joined(separator: " "))
    print("GPU sensors (\(hw.gpuKeys.count)):", hw.gpuKeys.joined(separator: " "))
    let snapshot = hw.sensorSnapshot()
    for s in TempSource.allCases { print(String(format: "%-34@ %.1f °C", s.label as NSString, snapshot.temperature(s) ?? .nan)) }
    for fan in fans {
        print(String(format: "Fan %d: %.0f rpm (target %.0f, range %.0f–%.0f, %@)",
                     fan.id + 1, fan.actual, fan.target, fan.min, fan.max, fan.manual ? "manual" : "auto"))
    }
    if let issue = HardwareIssue.check(fans: fans, snapshot: snapshot, controls: hw.canControl) {
        fail("Monitoring only. " + AppLanguage.english.text(issue.rawValue))
    }
    if args.first == "preflight" && !hw.automatic {
        fail("Return every fan to macOS control before installing Headroom.")
    }
    print("Read-only checks passed. Manual control requires hardware verification.")
    exit(0)

case "auto":
    guard hw.setAllAuto() else { fail("Could not confirm automatic fan control") }
    print("fans returned to macOS control")
    exit(0)

case "run", nil:
    break

default:
    fail("usage: fancurved [run | sensors | preflight | auto]")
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
var releaseAttempts = 0
var feedback = FanFeedback()
var verification = ControlVerification()
var recovery = ControlRecovery()
var powerPort: IONotificationPortRef?
var powerNotifier: io_object_t = 0
var powerConnection: io_connect_t = 0
let powerRoot = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
var wasDark = false

func darkWake() -> Bool {
    // IOPM.h: kIOPMSystemCapabilityGraphics. Display sleep alone keeps this bit.
    guard powerRoot != 0, let flags = IORegistryEntryCreateCFProperty(
        powerRoot, "System Capabilities" as CFString, kCFAllocatorDefault, 0
    )?.takeRetainedValue() as? NSNumber else { return false }
    return flags.intValue & Int(kIOPMSystemCapabilityGraphics) == 0
}

@discardableResult
func handBack(_ reason: String) -> Bool {
    // step() can already have reset controller.active on a transition to auto.
    let wasControlling = controller.active || feedback.hasTargets || verification.handoff == .checking
    releasePending = (wasControlling || !hw.automatic) && !hw.setAllAuto()
    releaseAttempts = releasePending ? releaseAttempts + 1 : 0
    if wasControlling {
        verification.handoff = releasePending ? .checking : .passed
    }
    if releaseAttempts >= 3 {
        verification.handoff = .failed
        verification.failure = "Could not return every fan to macOS"
    }
    if releaseAttempts == 1 || controller.active {
        log(releasePending ? "handoff pending (\(reason))" : "fans → macOS (\(reason))")
    }
    feedback = FanFeedback()
    if verification.control == .checking { verification.control = .untested }
    controller.reset()
    if wasControlling && !releasePending && !recovery.sleeping {
        recovery.settle(now: ProcessInfo.processInfo.systemUptime)
    }
    return !releasePending
}

func publish(_ status: DaemonStatus, clientActive: Bool) {
    var report = status
    report.clientActive = clientActive
    report.verification = verification
    if releasePending {
        report.mode = releaseAttempts >= 3 ? "error" : "releasing"
        report.message = "Waiting for system control"
    }
    Paths.save(report)
}

func suspendControl(_ reason: String = "Headroom session ended") {
    if controller.active || releasePending { handBack(reason) }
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

func showFailure(_ reason: String) {
    publish(DaemonStatus(updated: Date(), temp: nil, smoothedTemp: nil, percent: nil,
                         targets: [], mode: "error", message: reason), clientActive: true)
}

func blockControl(_ reason: String) {
    log("control stopped: \(reason)")
    verification.control = .failed
    verification.failure = reason
    handBack(reason)
    showFailure(reason)
}

func tick() {
    let dark = darkWake()
    if wasDark && !dark && !recovery.sleeping {
        recovery.settle(now: ProcessInfo.processInfo.systemUptime)
    }
    wasDark = dark
    guard !dark, !recovery.sleeping, AppSession.isActive() else {
        suspendControl(dark ? "dark wake" : "Headroom session ended")
        return
    }
    if releasePending && !handBack("retry") {
        showFailure("Waiting for system control")
        return
    }
    reloadConfigIfChanged()
    // A rejected write must not trigger a new unlock every two seconds.
    if verification.blocked {
        guard !config.enabled && config.valid && hw.automatic else {
            showFailure(verification.failure ?? "Fan verification failed")
            return
        }
        verification = ControlVerification()
    }
    if !config.enabled { recovery = ControlRecovery() }
    let snapshot = hw.sensorSnapshot()
    let fans = hw.fans()
    if config.enabled, let issue = HardwareIssue.check(fans: fans, snapshot: snapshot,
                                                      controls: hw.canControl, source: config.source) {
        if controller.active { blockControl(AppLanguage.english.text(issue.rawValue)) }
        else { showFailure(AppLanguage.english.text(issue.rawValue)) }
        return
    }
    let critical = (snapshot.hottest ?? 0) >= config.criticalTemp
    if config.enabled && recovery.waiting(now: ProcessInfo.processInfo.systemUptime, critical: critical) {
        publish(DaemonStatus(updated: Date(), temp: snapshot.temperature(config.source), smoothedTemp: nil,
                             percent: nil, targets: [], mode: "auto", message: "Waiting for system control"), clientActive: true)
        return
    }
    let wasActive = controller.active
    let decision = controller.step(config: config, snapshot: snapshot, fans: fans)
    var status = decision.status
    switch decision.action {
    case .handBack, .waitForSpinUp:
        if wasActive { handBack("automatic control") }
    case .setManual(let targets, let mode):
        switch feedback.check(fans) {
        case .stalled(let reason):
            log("stall: actual=\(fans.speeds) targets=\(fans.map(\.target)) manual=\(fans.map(\.manual))")
            guard recovery.retryStall(critical: critical) else {
                blockControl(reason)
                return
            }
            verification.control = .untested
            handBack("speed verification retry")
            publish(DaemonStatus(updated: Date(), temp: status.temp, smoothedTemp: nil,
                                 percent: nil, targets: [], mode: "auto", message: "Waiting for system control"), clientActive: true)
            return
        case .failed(let reason):
            blockControl(reason)
            return
        case .matched:
            verification.control = .passed
            // Exercise handoff once, outside the hot range. Verify again after reacquiring.
            if verification.handoff == .untested, mode != "critical",
               let hotspot = snapshot.hottest, hotspot < min(85, config.criticalTemp - 5) {
                verification.control = .untested
                handBack("first control check")
                publish(DaemonStatus(updated: Date(), temp: status.temp, smoothedTemp: status.smoothedTemp,
                                     percent: nil, targets: [], mode: "auto", message: "Testing handoff"),
                        clientActive: true)
                return
            }
        case .waiting:
            break
        }
        do {
            for (fan, rpm) in zip(fans, targets) {
                try hw.setManual(fan: fan.id, rpm: rpm)
            }
        } catch is CancellationError {
            suspendControl()
            return
        } catch {
            blockControl("Write failed: \(error)")
            return
        }
        guard AppSession.isActive() else {
            suspendControl()
            return
        }
        feedback.sent(targets)
        if verification.control == .untested { verification.control = .checking }
        if verification.control == .checking && mode != "critical" { status.mode = "verifying" }
    }
    if let msg = decision.logMessage { log(msg) }
    publish(status, clientActive: true)
}

try? FileManager.default.createDirectory(at: Paths.dir, withIntermediateDirectories: true)
log("fancurved started — \(hw.fanCount) fans, \(hw.cpuKeys.count) CPU sensors, \(hw.gpuKeys.count) GPU sensors")
// IOMessage.h macros are unavailable in Swift. Release before acknowledging sleep.
let canSleep: UInt32 = 0xe0000270
let willSleep: UInt32 = 0xe0000280
let poweredOn: UInt32 = 0xe0000300
powerConnection = IORegisterForSystemPower(nil, &powerPort, { _, _, message, argument in
    switch message {
    case canSleep, willSleep:
        if message == willSleep {
            recovery.sleep()
            suspendControl("system sleep")
        }
        IOAllowPowerChange(powerConnection, Int(bitPattern: argument))
    case poweredOn:
        log("system wake — waiting for hardware")
        recovery.settle(now: ProcessInfo.processInfo.systemUptime)
    default: break
    }
}, &powerNotifier)
if powerConnection != 0, let powerPort {
    IONotificationPortSetDispatchQueue(powerPort, .main)
} else {
    log("Power notifications unavailable")
}
let timer = DispatchSource.makeTimerSource(queue: .main)
timer.schedule(deadline: .now(), repeating: interval)
timer.setEventHandler(handler: tick)
timer.resume()
dispatchMain()
