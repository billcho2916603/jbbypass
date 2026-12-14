import SwiftUI

@main
@MainActor
struct DSHMobileApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = DeviceStore()
    @StateObject private var router = NotificationRouter.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(router)
                .tint(Color.appAccent)
        }
    }
}
