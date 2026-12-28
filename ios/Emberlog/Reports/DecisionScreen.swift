import EmberlogCore
import SwiftUI

/// Two people changed one report. Both texts are on screen, and nothing is sent until the person chooses.
struct DecisionScreen: View {
    @Environment(AppModel.self) private var model
    var report: FieldReport
    @State private var mine = ""
    @State private var problem: String?

    private var theirs: ServerReport? { if case .conflict(let t, _) = report.state { t } else { nil } }
    private var iDelete: Bool { if case .conflict(_, let d) = report.state { d } else { false } }
    private var gone: Bool { theirs?.deleted ?? false }
    private var usable: Bool { let t = mine.trimmingCharacters(in: .whitespacesAndNewlines); return !t.isEmpty && t.unicodeScalars.count <= 2000 }

    var body: some View {
        List {
            Section { Label(headline, systemImage: report.state.icon).font(.headline) }
            Section("Yours, on this phone") {
                if iDelete {
                    Text("You deleted it.")
                    Text(report.note).strikethrough().foregroundStyle(.secondary)
                } else {
                    TextField("Your text", text: $mine, axis: .vertical).accessibilityIdentifier("mine")
                    LabeledContent("Status", value: report.status == .open ? "Open" : "Closed")
                }
            }
            if let theirs {
                Section("Theirs, on the server") {
                    if theirs.deleted { Text("They deleted it.") }
                    Text(theirs.note).strikethrough(theirs.deleted).foregroundStyle(theirs.deleted ? .secondary : .primary).accessibilityIdentifier("theirs")
                    LabeledContent("Status", value: theirs.status == .open ? "Open" : "Closed")
                    LabeledContent("Changed by", value: theirs.deviceId)
                }
            }
            Section { choices } footer: { Text("Nothing is sent until you choose. The text you do not choose stays in this phone's history.") }
            if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) } }
        }
        .onAppear { if mine.isEmpty { mine = report.note } }
    }

    private var headline: String {
        if case .problem(let why) = report.state { return why }
        if gone { return "Someone deleted this report while you were changing it." }
        return iDelete ? "Someone changed this report before your delete arrived." : "Someone else changed this report first."
    }

    @ViewBuilder private var choices: some View {
        if theirs == nil {
            Button("Send mine as a new report", systemImage: "plus.square") { choose(.asNew(note: mine, status: report.status)) }.disabled(!usable)
            Button("Drop my change", systemImage: "xmark", role: .destructive) { choose(.theirs) }
        } else if gone {
            if !iDelete { Button("Send mine as a new report", systemImage: "plus.square") { choose(.asNew(note: mine, status: report.status)) }.disabled(!usable) }
            Button("Leave it deleted", systemImage: "trash") { choose(.theirs) }
        } else if iDelete {
            Button("Keep the report with their text", systemImage: "person") { choose(.theirs) }
            Button("Delete it anyway", systemImage: "trash", role: .destructive) { choose(.delete) }
        } else {
            Button("Use my text", systemImage: "iphone") { choose(.mine(note: mine, status: report.status)) }.disabled(!usable)
            Button("Use their text", systemImage: "person") { choose(.theirs) }
            if let theirs, !mine.contains(theirs.note) {
                Button("Put their text under mine, then edit", systemImage: "text.append") { mine += "\n" + theirs.note }
            }
        }
    }

    private func choose(_ choice: Choice) {
        Task { do { try await model.resolve(report.id, seen: theirs?.version, choice) } catch { problem = error.localizedDescription } }
    }
}
