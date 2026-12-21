import DeviceActivity
import OSLog

final class MonitorExtension: DeviceActivityMonitor {
    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {
        super.eventDidReachThreshold(event, activity: activity)
        guard event.rawValue == activity.rawValue else { return }
        handle(.threshold(activity.rawValue))
    }

    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        handle(.boundary(activity.rawValue))
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        if activity.rawValue.hasPrefix("once.") { handle(.boundary(activity.rawValue)) }
    }

    private func handle(_ command: Command) {
        do {
            _ = try SystemMonitor.database().perform(command)
        } catch {
            // A damaged database must never cause a global shield or an unlock.
            if case .threshold(let id) = command,
               let apps = DeviceActivityCenter().events(for: .init(id))[.init(id)]?.applications,
               (1...50).contains(apps.count) {
                SystemMonitor().shield(apps)
            }
            Logger().error("Screen Time callback failed: \(error.localizedDescription)")
        }
    }
}
