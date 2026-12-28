import EmberlogCore
import SwiftUI

/// Opened from Reports: what is waiting, what is stored, and which server.
struct SyncScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                Label(headline.0, systemImage: headline.1).font(.headline).accessibilityIdentifier("headline")
                LabeledContent("Last complete sync", value: model.lastSync.map(Say.phoneTime) ?? "never")
                if let error = model.syncError { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if let error = model.storageError { Label(error, systemImage: "externaldrive.badge.xmark").foregroundStyle(.red) }
                Button { Task { await model.sync() } } label: {
                    HStack { Text(model.syncError == nil ? "Sync now" : "Try again"); Spacer(); if model.syncing { ProgressView() } }
                }
                .disabled(model.syncing)
            } footer: {
                Text("While the app is open it syncs every minute, when you save, and when signal returns. After a failure it tries again on its own. It does not sync while closed.")
            }
            Section("Waiting to send: \(model.waiting.count)") {
                if model.waiting.isEmpty { Text("Nothing is waiting.").foregroundStyle(.secondary) }
                ForEach(model.waiting) { r in
                    Label { VStack(alignment: .leading) { Text(r.note).lineLimit(1); Text(r.state.words).font(.caption).foregroundStyle(.secondary) } } icon: { Image(systemName: r.state.icon) }
                }
            }
            if !model.undecided.isEmpty {
                Section("Needs your decision: \(model.undecided.count)") {
                    ForEach(model.undecided) { r in Label(r.note, systemImage: r.state.icon).lineLimit(1) }
                    Text("Go back to the list of reports to open them.").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Section("Saved on this phone") {
                LabeledContent("Fires", value: model.fires.count.formatted())
                LabeledContent("Reports", value: model.reports.count.formatted())
                LabeledContent("Weather", value: model.weather.map { "\($0.squares.count.formatted()) squares, \($0.grid.times.count) hours" } ?? "none")
                LabeledContent("Checks", value: model.checks.map { "\($0.days) days of 2025" } ?? "none")
                LabeledContent("Spread simulations", value: model.spread.map { $0.runs.count.formatted() } ?? "none")
            }
            Section {
                LabeledContent("Server", value: model.server.absoluteString)
                LabeledContent("This phone", value: model.deviceId)
            } header: { Text("About") } footer: {
                Text("\(Say.notOfficial)\n\nWeather and spread are for January 7 to 9, 2025. The Checks tab shows how past forecasts did, trained models included. The app does not predict where a fire will start.")
            }
        }
        .navigationTitle("Sync").navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.sync() }
    }

    private var headline: (String, String) {
        if model.syncing { return ("Syncing", "arrow.triangle.2.circlepath") }
        if model.noAnswer { return ("Offline", "wifi.slash") }
        if model.syncError != nil { return ("Sync failed", "exclamationmark.icloud") }
        if !model.undecided.isEmpty { return ("Synced, but \(model.undecided.count) \(model.undecided.count == 1 ? "report needs" : "reports need") you", "person.2.circle") }
        return model.lastSync == nil ? ("Not synced yet", "icloud") : ("Up to date", "checkmark.icloud")
    }
}
