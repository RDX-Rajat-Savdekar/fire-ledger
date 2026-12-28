import EmberlogCore
import SwiftUI

/// Write a new report, or change one. Saving only touches the phone, so it works without signal.
struct ReportForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var report: FieldReport?
    @State private var note = ""
    @State private var status = ReportStatus.open
    @State private var place = Coordinate(lon: -118.25, lat: 34.2)
    @State private var problem: String?
    @FocusState private var typing: Bool

    private var text: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section("What do you see?") {
                    TextField("For example: smoke behind the ridge, road blocked", text: $note, axis: .vertical).lineLimit(3...8).focused($typing)
                        .accessibilityIdentifier("note")
                    // The server counts characters the same way as unicodeScalars.
                    if text.unicodeScalars.count > 1800 { Text("\(text.unicodeScalars.count) of 2000 characters").foregroundStyle(text.unicodeScalars.count > 2000 ? .red : .secondary) }
                }
                Section { Picker("Status", selection: $status) { Text("Open").tag(ReportStatus.open); Text("Closed").tag(ReportStatus.closed) }.pickerStyle(.segmented) }
                if report == nil { PlacePicker(place: $place) }
                if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) } }
            }
            .navigationTitle(report == nil ? "New report" : "Edit report").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(text.isEmpty || text.unicodeScalars.count > 2000)
                }
            }
            .onAppear { if let report { (note, status) = (report.note, report.status) } else { typing = true } }
            .interactiveDismissDisabled(!text.isEmpty && text != report?.note)  // a swipe must not throw away a text
        }
    }

    private func save() {
        Task {
            do {
                if let report { try await model.edit(report.id, note: text, status: status) } else { try await model.create(note: text, status: status, at: place) }
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}
