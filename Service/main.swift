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
// All SMC and controller state belongs to this serial queue. The main queue
// signals cancellation immediately, including during an Ftst acquisition.
let controlQueue = DispatchQueue(label: "local.fancurve.control")
let lifecycleLock = NSLock()
var sleeping = false
var terminating = false
var cancelled: Bool { lifecycleLock.withLock { sleeping || terminating } }
var settings = ServiceConfig()
// Consume a spike observed during acquisition on the very next control tick.
var pendingSpike: SensorSnapshot?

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
    report.updated = Date()
    report.clientActive = clientActive
    report.verification = verification
    if releasePending {
        report.mode = releaseAttempts >= 3 ? "error" : "releasing"
        report.message = releaseAttempts >= 3 ? verification.failure : "Waiting for system control"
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
        guard lifecycleLock.withLock({
            if terminating { return false }
            terminating = true
            return true
        }) else { return }
        controlQueue.async {
            for _ in 0..<3 {
                if handBack("signal \(sig)") { break }
            }
            let message = releasePending ? "Could not return every fan to macOS" : "Headroom inactive"
            if releasePending {
                verification.handoff = .failed
                verification.failure = message
            }
            publish(DaemonStatus(updated: Date(), temp: nil, smoothedTemp: nil, percent: nil,
                                 targets: [], mode: releasePending ? "error" : "auto", message: message),
                    clientActive: false)
            log(message)
            exit(releasePending ? 1 : 0)
        }
    }
    src.resume()
    signalSources.append(src)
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
    let spike = pendingSpike
    pendingSpike = nil
    guard !cancelled else { return }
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
    settings.reload(log: log)
    let config = settings.value
    // A rejected write must not trigger a new unlock every two seconds.
    if verification.blocked {
        guard !config.enabled && config.valid && hw.automatic else {
            showFailure(verification.failure ?? "Fan verification failed")
            return
        }
        verification = ControlVerification()
    }
    if !config.enabled { recovery = ControlRecovery() }
    let snapshot = spike ?? hw.sensorSnapshot()
    let fans = hw.fans()
    if config.enabled, let issue = HardwareIssue.check(fans: fans, snapshot: snapshot,
                                                      controls: hw.canControl, source: config.source) {
        if controller.active { blockControl(AppLanguage.english.text(issue.rawValue)) }
        else {
            controller.reset(clearSmoothing: true)
            showFailure(AppLanguage.english.text(issue.rawValue))
        }
        return
    }
    let critical = FanController.isCritical(snapshot: snapshot, config: config)
    if config.enabled && recovery.waiting(now: ProcessInfo.processInfo.systemUptime, critical: critical) {
        publish(DaemonStatus(updated: Date(), temp: snapshot.temperature(config.source), smoothedTemp: nil,
                             percent: nil, targets: [], mode: "auto", message: "Waiting for system control"), clientActive: true)
        return
    }
    let previousController = controller
    let wasActive = previousController.active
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
        var stale = false
        var lastHeartbeat = wasActive ? ProcessInfo.processInfo.systemUptime : -TimeInterval.infinity
        func shouldContinue() -> Bool {
            guard !cancelled, !stale, AppSession.isActive() else { return false }
            if !critical {
                let latest = hw.sensorSnapshot()
                if FanController.isCritical(snapshot: latest, config: config) {
                    pendingSpike = latest
                    stale = true
                    return false
                }
            }
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastHeartbeat >= interval {
                var heartbeat = status
                heartbeat.mode = "verifying"
                publish(heartbeat, clientActive: true)
                lastHeartbeat = now
            }
            stale = ServiceConfig.modificationDate() != settings.modified
            return !cancelled && !stale
        }
        do {
            for (fan, rpm) in zip(fans, targets) {
                try hw.setManual(fan: fan.id, rpm: rpm, shouldContinue: shouldContinue)
            }
        } catch is CancellationError {
            if cancelled { return } // The queued sleep or signal handler owns handoff.
            if stale && AppSession.isActive() {
                // Retry from the last completed ramp step. Some fans may already
                // be manual, so the retry must still hand them back if needed.
                controller = previousController
                controller.active = true
                feedback = FanFeedback()
                controlQueue.async { tick() }
            } else {
                suspendControl()
            }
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
    case canSleep:
        IOAllowPowerChange(powerConnection, Int(bitPattern: argument))
    case willSleep:
        lifecycleLock.withLock { sleeping = true }
        let token = Int(bitPattern: argument)
        let handoff = DispatchGroup()
        controlQueue.async(group: handoff) {
            pendingSpike = nil
            recovery.sleep()
            suspendControl("system sleep")
        }
        DispatchQueue.global().async {
            _ = handoff.wait(timeout: .now() + 5)
            IOAllowPowerChange(powerConnection, token)
        }
    case poweredOn:
        controlQueue.async {
            log("system wake — waiting for hardware")
            recovery.settle(now: ProcessInfo.processInfo.systemUptime)
            lifecycleLock.withLock { sleeping = false }
        }
    default: break
    }
}, &powerNotifier)
if powerConnection != 0, let powerPort {
    IONotificationPortSetDispatchQueue(powerPort, .main)
} else {
    log("Power notifications unavailable")
}
let timer = DispatchSource.makeTimerSource(queue: controlQueue)
timer.schedule(deadline: .now(), repeating: interval)
timer.setEventHandler(handler: tick)
timer.resume()
dispatchMain()
