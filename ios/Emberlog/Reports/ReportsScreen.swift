import EmberlogCore
import SwiftUI

extension FieldReport.State {
    var icon: String {
        switch self {
        case .sent: "checkmark.circle"
        case .waiting(.delete): "trash.circle"
        case .waiting: "clock.arrow.circlepath"
        case .conflict: "person.2.circle"
        case .problem: "exclamationmark.triangle"
        }
    }
    var words: String {
        switch self {
        case .sent: "Sent"
        case .waiting(.create): "Waiting to send"
        case .waiting(.edit): "Change waiting to send"
        case .waiting(.delete): "Waiting to be deleted"
        case .conflict: "Conflict: someone else changed it"
        case .problem: "Not accepted: needs you"
        }
    }
    var color: Color {
        switch self { case .sent: .secondary; case .waiting: .blue; default: .orange }
    }
}

struct ReportsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var writing = false

    var body: some View {
        NavigationStack {
            List {
                if !model.undecided.isEmpty { Section("Needs your decision") { rows(model.undecided) } }
                Section { rows(model.reports.filter { !$0.needsDecision }) } footer: {
                    if !model.reports.isEmpty { Text("Reports are shared with everyone on this server. There is no sign-in, so names of phones are only a claim.") }
                }
            }
            .overlay {
                if model.reports.isEmpty {
                    ContentUnavailableView {
                        Label("No field reports", systemImage: "square.and.pencil")
                    } description: { Text("Write what you see. It works without signal and is sent later.") } actions: {
                        Button("New report") { writing = true }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Field reports")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { SyncScreen() } label: { Label("Sync", systemImage: model.noAnswer ? "wifi.slash" : "arrow.triangle.2.circlepath") }
                }
                ToolbarItem(placement: .primaryAction) { Button("New report", systemImage: "plus") { writing = true } }
            }
            .safeAreaInset(edge: .top) { OfflineNote() }
            .refreshable { await model.sync() }
            .navigationDestination(for: UUID.self) { ReportScreen(id: $0) }
            .sheet(isPresented: $writing) { ReportForm(report: nil) }
        }
    }

    private func rows(_ reports: [FieldReport]) -> some View {
        ForEach(reports) { r in
            NavigationLink(value: r.id) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(r.note).lineLimit(2).strikethrough(r.state == .waiting(.delete))
                    HStack(spacing: 5) { Image(systemName: r.state.icon); Text(r.state.words) }.font(.caption.weight(.semibold)).foregroundStyle(r.state.color)
                    Text("\(r.status == .open ? "Open" : "Closed") · \(Say.phoneTime(r.time))").font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// One report: read it, change it, delete it, or settle an open question about it.
struct ReportScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var id: UUID
    @State private var editing = false
    @State private var asking = false
    @State private var problem: String?

    var body: some View {
        if let r = model.reports.first(where: { $0.id == id }) {
            Group {
                if r.needsDecision { DecisionScreen(report: r) } else { reading(r) }
            }
            .navigationTitle("Report").navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("This report was deleted", systemImage: "trash")
        }
    }

    private func reading(_ r: FieldReport) -> some View {
        List {
            Section { FireMap(pins: [MapPin(id: "report", title: "Report", place: r.place, kind: .report(r.state))], view: MapView(around: [r.place]) ?? .county,
                              insets: .init(top: 8, left: 8, bottom: 8, right: 8)).frame(height: 150).listRowInsets(EdgeInsets())
                .accessibilityElement().accessibilityLabel("Map with the place of this report") }
            Section { Text(r.note) }
            Section {
                Label(r.state.words, systemImage: r.state.icon).foregroundStyle(r.state.color)
                LabeledContent("Status", value: r.status == .open ? "Open" : "Closed")
                LabeledContent("Written", value: Say.phoneTime(r.time))
                LabeledContent("Place", value: Say.place(r.place))
            }
            if r.state != .waiting(.delete) {
                Section {
                    Button("Edit", systemImage: "pencil") { editing = true }
                    Button("Delete", systemImage: "trash", role: .destructive) { asking = true }
                        .confirmationDialog("Delete this report for everyone?", isPresented: $asking, titleVisibility: .visible) {
                            Button("Delete report", role: .destructive) {
                                Task { do { try await model.delete(r.id); dismiss() } catch { problem = error.localizedDescription } }
                            }
                        }
                }
            }
            if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) } }
        }
        .sheet(isPresented: $editing) { ReportForm(report: r) }
    }
}
