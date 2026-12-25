import AppKit
import ApplicationServices
import IOKit.ps
import IOKit.pwr_mgt
import UserNotifications

private struct MacUserKey {
    let domain: CFString
    let name: CFString
    let app: CFString

    init?(_ setting: MacSetting) {
        switch setting {
        case .extensions:
            domain = kCFPreferencesAnyApplication
            name = "AppleShowAllExtensions" as CFString
            app = "com.apple.finder" as CFString
        case .dock:
            domain = "com.apple.dock" as CFString
            name = "autohide" as CFString
            app = domain
        default: return nil
        }
    }

    func sync() -> Bool { CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) }

    func read() -> Result<MacValue, MacChangeResult> {
        guard [14, 15, 26, 27].contains(ProcessInfo.processInfo.operatingSystemVersion.majorVersion) else { return .failure(.unsupported) }
        guard sync(), CFPreferencesAppSynchronize(app) else { return .failure(.unavailable) }
        guard !CFPreferencesAppValueIsForced(name, app) else { return .failure(.managed) }
        // Do not shadow a host-specific or app-specific override with a global key.
        guard CFPreferencesCopyValue(name, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) == nil else { return .failure(.unsupported) }
        if CFEqual(domain, kCFPreferencesAnyApplication),
           CFPreferencesCopyValue(name, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) != nil ||
           CFPreferencesCopyValue(name, app, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) != nil {
            return .failure(.unsupported)
        }
        let stored = CFPreferencesCopyValue(name, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let effective = CFPreferencesCopyAppValue(name, app)
        guard let stored else { return effective == nil ? .success(.flag(nil)) : .failure(.unsupported) }
        guard CFGetTypeID(stored) == CFBooleanGetTypeID(), let flag = stored as? Bool,
              let effective, CFEqual(stored, effective) else { return .failure(.unavailable) }
        return .success(.flag(flag))
    }

    func set(_ value: Bool?) -> Bool {
        let flag = value.map { NSNumber(value: $0) }
        CFPreferencesSetValue(name, flag, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return sync()
    }
}

@MainActor final class MacPreferencesSystem: MacChangeTarget {
    static let shared = MacPreferencesSystem()
    private var request: (id: IOPMAssertionID, end: Date)?
    private var timer: Timer?
    var onExpiry: (() -> Void)?

    private init() {
        NotificationCenter.default.addObserver(self, selector: #selector(reconcile(_:)), name: NSApplication.willTerminateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reconcile(_:)), name: .NSSystemClockDidChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reconcile(_:)), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func reconcile(_ event: Notification) {
        guard let request else { return }
        if event.name == NSApplication.willTerminateNotification || request.end <= Date() ||
            IOPMAssertionCopyProperties(request.id)?.takeRetainedValue() == nil {
            expire(timer)
        }
    }

    @objc private func expire(_ sender: Timer?) {
        guard sender === timer, let request else { return }
        _ = release(request.id)
        onExpiry?()
    }

    private func release(_ id: IOPMAssertionID) -> Bool {
        guard IOPMAssertionRelease(id) == kIOReturnSuccess || IOPMAssertionCopyProperties(id)?.takeRetainedValue() == nil else { return false }
        timer?.invalidate()
        timer = nil
        request = nil
        return true
    }

    func read(_ setting: MacSetting) -> Result<MacValue, MacChangeResult> {
        if setting == .awake {
            if let request {
                guard request.end > Date(), IOPMAssertionCopyProperties(request.id)?.takeRetainedValue() != nil else { return .failure(.expired) }
            }
            return .success(.awake(request?.end))
        }
        return MacUserKey(setting)?.read() ?? .failure(.unsupported)
    }

    func write(_ change: MacChange) -> Bool {
        switch change.after {
        case .flag(let value): return MacUserKey(change.setting)?.set(value) ?? false
        case .awake(nil):
            guard change.setting == .awake, let request else { return false }
            return release(request.id)
        case .awake(let end?):
            let seconds = end.timeIntervalSinceNow
            guard change.setting == .awake, request == nil, seconds > 0 else { return false }
            var id: IOPMAssertionID = 0
            // A kernel timeout also releases the assertion while the main run loop is blocked.
            guard IOPMAssertionCreateWithDescription("PreventUserIdleSystemSleep" as CFString,
                "MARU WorkBench · 작업 중 깨어 있기" as CFString, nil, nil, nil, seconds,
                "TimeoutActionRelease" as CFString, &id) == kIOReturnSuccess else { return false }
            request = (id, end)
            let timer = Timer(fireAt: end, interval: 0, target: self, selector: #selector(expire(_:)), userInfo: nil, repeats: false)
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
            return true
        }
    }

    func observe(_ setting: MacSetting) -> SettingObservation {
        if setting.descriptor.canWrite {
            let source = setting == .awake ? "IOKit" : "현재 사용자 환경설정"
            switch read(setting) {
            case .success(let value): return SettingObservation(value: value.label, source: source, original: value)
            case .failure(let error):
                let state: SettingObservation.State = error == .managed ? .managed : error == .unsupported ? .unsupported : .unknown
                return SettingObservation(value: error.rawValue, source: source, state: state)
            }
        }
        switch setting {
        case .hidden, .screenshot:
            let hidden = setting == .hidden
            let app = (hidden ? "com.apple.finder" : "com.apple.screencapture") as CFString
            let key = (hidden ? "AppleShowAllFiles" : "location") as CFString
            guard CFPreferencesAppSynchronize(app) else { return .init(value: "확인 불가", source: "사용자 환경설정", state: .unknown) }
            let forced = CFPreferencesAppValueIsForced(key, app)
            let value = CFPreferencesCopyAppValue(key, app)
            let label: String?
            if value == nil { label = hidden ? "기본값 · 키 없음" : "기본 위치 · 데스크탑" }
            else if hidden, let value, CFGetTypeID(value) == CFBooleanGetTypeID(), let flag = value as? Bool { label = flag ? "켬" : "끔" }
            else if !hidden, let path = value as? String { label = (path as NSString).abbreviatingWithTildeInPath }
            else { label = nil }
            return .init(value: label ?? "확인 불가", source: "사용자 환경설정", state: forced ? .managed : label == nil ? .unknown : .known)
        case .power: return power()
        case .accessibility:
            let trusted = AXIsProcessTrusted()
            return .init(value: trusted ? "허용됨" : "허용되지 않음", source: "손쉬운 사용 API", state: trusted ? .known : .needsPermission)
        case .notifications: return .init(value: "조회 중…", source: "알림 센터", state: .unknown)
        default: return .init(value: "직접 확인", source: setting.descriptor.owner == nil ? "시스템 설정" : "WorkBench", state: .guidance)
        }
    }

    func notifications() async -> SettingObservation {
        let source = "알림 센터"
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else {
            return .init(value: "앱에서 확인", source: source, state: .unsupported)
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized: return .init(value: "허용됨", source: source)
        case .provisional: return .init(value: "조용히 전달", source: source)
        case .denied: return .init(value: "알림 거절됨", source: source, state: .needsPermission)
        case .notDetermined: return .init(value: "아직 요청하지 않음", source: source, state: .needsPermission)
        default: return .init(value: "확인 불가", source: source, state: .unknown)
        }
    }

    private func power() -> SettingObservation {
        let unknown = SettingObservation(value: "확인 불가", source: "IOKit", state: .unknown)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?,
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return unknown }
        let connection: String
        switch type {
        case kIOPSACPowerValue: connection = "전원 연결"
        case kIOPSBatteryPowerValue: connection = "배터리 사용 중"
        case kIOPSUPSType: connection = "UPS 사용 중"
        default: return unknown
        }
        for source in sources {
            guard let fields = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  fields[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            guard let current = fields[kIOPSCurrentCapacityKey] as? Int, let max = fields[kIOPSMaxCapacityKey] as? Int, max > 0 else {
                return .init(value: connection + " · 잔량 확인 불가", source: "IOKit", state: .unknown)
            }
            return .init(value: "\(connection) · \(100 * current / max)%", source: "IOKit")
        }
        return .init(value: connection + " · 내장 배터리 정보 없음", source: "IOKit")
    }
}
