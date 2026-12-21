import FamilyControls
import SwiftUI

enum AppRuntime {
    static var now: Date { .now }

    @MainActor static var authorizationDenied: Bool {
        AuthorizationCenter.shared.authorizationStatus == .denied
    }

    @MainActor static var authorized: Bool {
        let status = AuthorizationCenter.shared.authorizationStatus
        if #available(iOS 26.4, *), status == .approvedWithDataAccess { return true }
        return status == .approved
    }

    static func database(create: Bool) throws -> Store {
        try SystemMonitor.database(create: create)
    }
}

@main
struct IntelligentControlApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ControlRoot(model: model)
                .onReceive(AuthorizationCenter.shared.$authorizationStatus) { status in
                    // Capture a denial even if access is restored between refreshes.
                    if status == .denied {
                        Task { await model.refresh(observedDenial: true) }
                    }
                }
        }
    }
}
