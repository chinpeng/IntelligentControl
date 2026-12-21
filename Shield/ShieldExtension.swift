import ManagedSettings
import ManagedSettingsUI
import UIKit

final class ShieldExtension: ShieldConfigurationDataSource {
    override func configuration(shielding application: Application) -> ShieldConfiguration {
        let button: String
        if #available(iOS 26.5, *) {
            button = "打开答题时光"
        } else {
            button = "发送答题通知"
        }
        return ShieldConfiguration(
            backgroundBlurStyle: .systemThinMaterial,
            backgroundColor: .systemBackground,
            icon: UIImage(systemName: "book.closed.fill"),
            title: .init(text: "暂停一下", color: .label),
            subtitle: .init(text: "请打开「答题时光」完成练习，或请家长帮忙。没有收到通知时可从主屏幕进入。", color: .secondaryLabel),
            primaryButtonLabel: .init(text: button, color: .white),
            primaryButtonBackgroundColor: .systemIndigo,
            secondaryButtonLabel: .init(text: "稍后再说", color: .label)
        )
    }
}
