import CoreLocation
import EmberlogCore
import MapKit
import SwiftUI

/// Write a new report, or change one. Saving only touches the phone, so it works without signal.
struct ReportForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var report: FieldReport?
    @State private var note = ""
    @State private var status = ReportStatus.open
    @State private var place = Coordinate(lon: -118.25, lat: 34.2)
    @State private var camera = MapCameraPosition.region(.init(center: .init(latitude: 34.2, longitude: -118.25), span: .init(latitudeDelta: 0.5, longitudeDelta: 0.5)))
    @State private var problem: String?
    @State private var locating = false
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
                if report == nil { placePicker }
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

    private var placePicker: some View {
        Section {
            Map(position: $camera) { UserAnnotation() }
                .onMapCameraChange(frequency: .continuous) { place = Coordinate(lon: $0.region.center.longitude, lat: $0.region.center.latitude) }
                .overlay { Image(systemName: "plus.viewfinder").font(.largeTitle).foregroundStyle(.tint).shadow(color: .white, radius: 2).allowsHitTesting(false).accessibilityHidden(true) }
                .frame(height: 220).listRowInsets(EdgeInsets())
                .accessibilityLabel("Map for choosing the place. The place is the middle of the map.")
            Button(locating ? "Finding you" : "Use where I am", systemImage: "location") { locate() }.disabled(locating)
        } header: { Text("Where?") } footer: { Text("Move the map until the cross is on the place. Now at \(Say.place(place)).") }
    }

    private func locate() {
        locating = true
        Task {
            defer { locating = false }
            let session = CLServiceSession(authorization: .whenInUse)  // asks once, and holds the permission while this runs
            defer { session.invalidate() }
            let limit = Task { try await Task.sleep(for: .seconds(20)) }
            defer { limit.cancel() }
            do {
                for try await update in CLLocationUpdate.liveUpdates() {
                    if update.authorizationDenied || update.authorizationRestricted { problem = "Location is turned off for this app. Move the map instead."; return }
                    if let c = update.location?.coordinate {
                        camera = .region(.init(center: c, span: .init(latitudeDelta: 0.03, longitudeDelta: 0.03)))
                        return
                    }
                    if limit.isCancelled { break }
                }
            } catch { problem = "Your place could not be found. Move the map instead." }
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
