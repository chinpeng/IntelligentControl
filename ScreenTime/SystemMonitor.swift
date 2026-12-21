import DeviceActivity
import Foundation
import ManagedSettings

typealias AppToken = ApplicationToken

struct SystemMonitor: Monitoring {
    private let center = DeviceActivityCenter()
    private let settings = ManagedSettingsStore(named: .init("quiz"))

    static func database(create: Bool = false) throws -> Store {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "ICGroup") as? String,
              var folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { throw ControlError("无法访问 App Group，请检查主应用与 Monitor 的签名。") }
        folder.appendPathComponent("Local", isDirectory: true)
        if create {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        }
        return try Store(directory: folder, monitor: SystemMonitor(), create: create)
    }

    func start(id: String, apps: Set<AppToken>, minutes: Int, exemptionEnd: Date?) throws {
        guard (1...50).contains(apps.count) else { throw ControlError("请勾选 1–50 个应用。") }
        let name = DeviceActivityName(id)
        if let end = exemptionEnd {
            let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            let calendar = Calendar.current
            // The interval has already started. Leave margin for subsecond rounding
            // and for recovering an exemption with less than 15 minutes remaining.
            let start = min(Date.now.addingTimeInterval(-1), end.addingTimeInterval(-901))
            let once = DeviceActivitySchedule(intervalStart: calendar.dateComponents(parts, from: start),
                intervalEnd: calendar.dateComponents(parts, from: end), repeats: false)
            try center.startMonitoring(name, during: once)
        } else {
            let daily = DeviceActivitySchedule(intervalStart: DateComponents(hour: 0, minute: 0),
                intervalEnd: DateComponents(hour: 23, minute: 59, second: 59), repeats: true)
            let event = DeviceActivityEvent(applications: apps, threshold: DateComponents(minute: minutes),
                                            includesPastActivity: false)
            try center.startMonitoring(name, during: daily, events: [.init(id): event])
        }
    }

    func isRegistered(_ id: String) -> Bool { center.activities.contains(.init(id)) }

    var shielded: Set<AppToken> { settings.shield.applications ?? [] }

    func shield(_ apps: Set<AppToken>) {
        let desired = apps.isEmpty ? nil : apps
        if settings.shield.applications != desired { settings.shield.applications = desired }
    }

    func retire(except id: String?) {
        let stale = center.activities.filter { $0.rawValue != id }
        if !stale.isEmpty { center.stopMonitoring(stale) }
    }
}
