import ManagedSettings
import UserNotifications

final class ActionExtension: ShieldActionDelegate {
    override func handle(action: ShieldAction, for application: ApplicationToken,
                         completionHandler: @escaping (ShieldActionResponse) -> Void) {
        guard case .primaryButtonPressed = action else { return completionHandler(.close) }
        if #available(iOS 26.5, *) {
            completionHandler(.openParentalControlsApp)
        } else {
            let content = UNMutableNotificationContent()
            content.title = "答题时光"
            content.body = "轻点通知，继续本轮练习。"
            let request = UNNotificationRequest(identifier: "quiz", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { _ in completionHandler(.close) }
        }
    }
}
