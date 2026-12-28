import EmberlogCore
import SwiftUI

@main
struct EmberlogApp: App {
    @State private var model = AppModel()
    var body: some Scene {
        WindowGroup { RootView().environment(model) }
            .backgroundTask(.appRefresh(Notify.refresh)) {
                await Notify.shared.planRefresh()  // the next one
                await model.sync()
            }
    }
}

enum Tab: String {
    case now, replay, fires, checks, reports
    /// `-tab risk` and `-tab spread` open the replay on that map.
    static let asked = UserDefaults.standard.string(forKey: "tab") ?? ""
    static var first: Tab { ReplayScreen.Part(rawValue: asked) != nil ? .replay : Tab(rawValue: asked) ?? .now }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var tab = Tab.first
    @AppStorage("sawNotice") private var sawNotice = false

    var body: some View {
        TabView(selection: $tab) {
            SwiftUI.Tab("Now", systemImage: "bell.badge", value: Tab.now) { NowScreen() }
            SwiftUI.Tab("Replay", systemImage: "clock.arrow.circlepath", value: Tab.replay) { ReplayScreen(part: ReplayScreen.Part(rawValue: Tab.asked) ?? .risk) }
            SwiftUI.Tab("Fires", systemImage: "flame", value: Tab.fires) { FiresScreen() }
            SwiftUI.Tab("Checks", systemImage: "checkmark.seal", value: Tab.checks) { ChecksScreen() }
            SwiftUI.Tab("Reports", systemImage: "square.and.pencil", value: Tab.reports) { ReportsScreen() }
                .badge(model.undecided.count + model.waiting.count)
        }
        .onAppear { Notify.shared.start() }
        .onChange(of: phase) { if phase == .background, !model.places.isEmpty { Notify.shared.planRefresh() } }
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
                Label("Only the Now tab is live, and it can be minutes old or miss a fire. Replay shows January 7 to 9, 2025. Checks scores old forecasts.", systemImage: "calendar")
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
