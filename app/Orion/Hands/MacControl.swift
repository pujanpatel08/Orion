import AppKit
import IOKit.ps

nonisolated struct MacStatus: Equatable, Sendable {
    var battery: Int?
    var charging = false
    var pluggedIn = true
    var diskFreeGB: Int?
    var heat = "normal"
}

protocol MacSystem: AnyObject {
    func lock() -> Bool
    func sleepDisplay() async throws
    func sleepMac() async throws
    func setDarkMode(_ on: Bool) async throws
    func screenshot() async throws
    /// 0 to 100, or nil when this screen's brightness can't be changed.
    func brightness() -> Int?
    func setBrightness(_ percent: Int) -> Bool
    func status() -> MacStatus
}

/// mac_control and mac_status: the Mac itself.
final class MacControl: ActionRunner {
    let tools: Set<String> = ["mac_control", "mac_status"]
    private let mac: any MacSystem

    init(mac: any MacSystem) { self.mac = mac }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        if req.tool == "mac_status" { return RunOutcome(result: Self.json(mac.status()), undo: nil) }
        switch req.args["action"]?.string {
        case "lock_screen": guard mac.lock() else { throw ActionFailure(message: "failed") }
        case "sleep_display": try await mac.sleepDisplay()
        case "sleep_mac": try await mac.sleepMac()
        case "dark_mode": try await mac.setDarkMode(true)
        case "light_mode": try await mac.setDarkMode(false)
        case "screenshot": try await mac.screenshot()
        case "brightness":
            guard let now = mac.brightness() else { throw ActionFailure(message: "this screen's brightness can't be changed") }
            var target = now
            if case .number(let n)? = req.args["level"] { target = Int(n) }
            if case .number(let d)? = req.args["delta"] { target = now + Int(d) }
            // Never fully dark: the owner has to be able to see to turn it back up.
            guard mac.setBrightness(min(100, max(5, target))) else { throw ActionFailure(message: "failed") }
        default: throw ActionFailure(message: "failed")
        }
        return RunOutcome(result: .object(["done": .bool(true)]), undo: nil)
    }

    static func json(_ s: MacStatus) -> JSONValue {
        var o: [String: JSONValue] = ["charging": .bool(s.charging), "plugged_in": .bool(s.pluggedIn), "heat": .string(s.heat)]
        if let b = s.battery { o["battery"] = .number(Double(b)) }
        if let d = s.diskFreeGB { o["disk_free_gb"] = .number(Double(d)) }
        return .object(o)
    }
}

final class RealMac: MacSystem {
    /// A function from one of Apple's own frameworks that has no public header.
    private static func symbol<T>(_ framework: String, _ name: String, as type: T.Type) -> T? {
        guard let h = dlopen("/System/Library/PrivateFrameworks/\(framework).framework/\(framework)", RTLD_LAZY), let s = dlsym(h, name) else { return nil }
        return unsafeBitCast(s, to: type)
    }

    func lock() -> Bool {
        typealias Lock = @convention(c) () -> Int32
        guard let f = Self.symbol("login", "SACLockScreenImmediate", as: Lock.self) else { return false }
        return f() == 0
    }

    func sleepDisplay() async throws { try await pmset("displaysleepnow") }
    func sleepMac() async throws { try await pmset("sleepnow") }
    private func pmset(_ verb: String) async throws {
        guard try await ProcessRunner.run("/usr/bin/pmset", [verb], timeout: 10).status == 0 else { throw ActionFailure(message: "failed") }
    }

    func setDarkMode(_ on: Bool) async throws {
        try await ScriptRunner.shared.run("tell application \"System Events\" to tell appearance preferences to set dark mode to \(on)", app: "System Events")
    }

    func screenshot() async throws {
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            throw ActionFailure(message: "Orion needs permission to take screenshots. Allow it in Privacy & Security → Screen & System Audio Recording.")
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let file = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Desktop/Screenshot \(f.string(from: Date())).png")
        let out = try await ProcessRunner.run("/usr/sbin/screencapture", ["-x", file.path], timeout: 10)
        guard out.status == 0, FileManager.default.fileExists(atPath: file.path) else { throw ActionFailure(message: "failed") }
    }

    func brightness() -> Int? {
        typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        var v: Float = 0
        guard let f = Self.symbol("DisplayServices", "DisplayServicesGetBrightness", as: Get.self), f(CGMainDisplayID(), &v) == 0 else { return nil }
        return Int((v * 100).rounded())
    }

    func setBrightness(_ percent: Int) -> Bool {
        typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
        guard let f = Self.symbol("DisplayServices", "DisplayServicesSetBrightness", as: Set.self) else { return false }
        return f(CGMainDisplayID(), Float(percent) / 100) == 0
    }

    func status() -> MacStatus {
        var s = MacStatus()
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                      d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                      let now = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
                s.battery = now * 100 / max
                s.charging = d[kIOPSIsChargingKey] as? Bool ?? false
                s.pluggedIn = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
            s.diskFreeGB = Int(free / 1_000_000_000)
        }
        s.heat = switch ProcessInfo.processInfo.thermalState {
        case .nominal: "normal"
        case .fair: "warm"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "normal"
        }
        return s
    }
}
