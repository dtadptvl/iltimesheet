import SwiftUI

@main
struct ILTimesheetApp: App {
    @StateObject private var store = AppStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(store)
                .tint(Color("AccentColor"))
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        store.scheduleAutoSync(immediate: true)
                    }
                }
        }
    }
}
