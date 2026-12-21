import DeviceActivity
import ExtensionKit
import FamilyControls
import ManagedSettings
import SwiftUI

@main
struct UsageReport: DeviceActivityReportExtension {
    var body: some DeviceActivityReportScene {
        Today { totals in
            ScrollView {
                if totals.isEmpty { Text("暂无使用记录").foregroundStyle(.secondary) }
                ForEach(totals, id: \.token) { entry in
                    HStack {
                        Label(entry.token)
                        Spacer()
                        Text(Duration.seconds(entry.seconds).formatted(.time(pattern: .hourMinuteSecond)))
                            .monospacedDigit()
                    }.padding(.vertical, 6)
                }
            }
        }
    }
}

private struct Usage {
    let token: ApplicationToken
    let seconds: TimeInterval
}

// This extension has neither the shared database sources nor an App Group.
private struct Today<Content: View>: DeviceActivityReportScene {
    let context = DeviceActivityReport.Context("selected.today")
    @ViewBuilder let content: ([Usage]) -> Content

    func makeConfiguration(representing data: DeviceActivityResults<DeviceActivityData>) async -> [Usage] {
        var totals = [ApplicationToken: TimeInterval]()
        for await item in data {
            for await segment in item.activitySegments {
                for await category in segment.categories {
                    for await activity in category.applications {
                        if let token = activity.application.token {
                            totals[token, default: 0] += activity.totalActivityDuration
                        }
                    }
                }
            }
        }
        return totals.map { Usage(token: $0.key, seconds: $0.value) }.sorted { $0.seconds > $1.seconds }
    }
}
