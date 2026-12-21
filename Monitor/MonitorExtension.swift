import DeviceActivity
import FamilyControls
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
            let database = try SystemMonitor.database()
            if AuthorizationCenter.shared.authorizationStatus == .denied {
                _ = try database.perform(.revokeAccess)
                return
            }
            _ = try database.perform(command)
        } catch {
            // A stale event must not replace a newer shield if state is unreadable.
            if case .threshold(let id) = command, id.hasPrefix("round."),
               AuthorizationCenter.shared.authorizationStatus != .denied {
                let center = DeviceActivityCenter()
                let name = DeviceActivityName(id)
                let monitor = SystemMonitor()
                if center.activities == [name], monitor.shielded.isEmpty,
                   let apps = center.events(for: name)[.init(id)]?.applications,
                   (1...50).contains(apps.count) {
                    monitor.shield(apps)
                }
            }
            Logger().error("Screen Time callback failed: \(error.localizedDescription)")
        }
    }
}
