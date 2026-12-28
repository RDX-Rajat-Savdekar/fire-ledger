import EmberlogCore
import SwiftUI

@main
struct EmberlogApp: App {
    @State private var model = AppModel()
    var body: some Scene {
        WindowGroup { RootView().environment(model) }
    }
}

enum Tab: String { case risk, spread, fires, reports, sync }

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var tab = Tab(rawValue: UserDefaults.standard.string(forKey: "tab") ?? "") ?? .risk
    @AppStorage("sawNotice") private var sawNotice = false

    var body: some View {
        TabView(selection: $tab) {
            SwiftUI.Tab("Risk", systemImage: "square.grid.3x3.fill", value: Tab.risk) { RiskScreen() }
            SwiftUI.Tab("Spread", systemImage: "arrow.up.left.and.arrow.down.right", value: Tab.spread) { SpreadScreen() }
            SwiftUI.Tab("Fires", systemImage: "flame", value: Tab.fires) { FiresScreen() }
            SwiftUI.Tab("Reports", systemImage: "square.and.pencil", value: Tab.reports) { ReportsScreen() }
                .badge(model.undecided.count)
            SwiftUI.Tab("Sync", systemImage: "arrow.triangle.2.circlepath", value: Tab.sync) { SyncScreen() }
                .badge(model.waiting.count)
        }
        .task(id: phase) { if phase == .active { await model.run() } }  // stops by itself when the app leaves the screen
        .sheet(isPresented: .constant(!sawNotice)) {
            Notice { sawNotice = true }.interactiveDismissDisabled()
        }
    }
}

private struct Notice: View {
    var done: () -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Before you start").font(.largeTitle.bold())
                Label { Text(Say.notOfficial) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    .font(.headline)
                Label("The weather and spread maps show January 7 to 9, 2025. They are not live.", systemImage: "calendar")
                Label("Reports have no sign-in. Anyone using the same server can read and change them.", systemImage: "person.2")
            }
            .padding(24)
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: done) { Text("I understand").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).padding()
        }
    }
}
