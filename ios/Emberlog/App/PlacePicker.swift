import CoreLocation
import EmberlogCore
import MapKit
import SwiftUI

/// Choose a place by moving a map under a cross, or by asking the phone where it is.
struct PlacePicker: View {
    @Binding var place: Coordinate
    @State private var camera = MapCameraPosition.region(.init(center: .init(latitude: 34.2, longitude: -118.25), span: .init(latitudeDelta: 0.5, longitudeDelta: 0.5)))
    @State private var problem: String?
    @State private var locating = false

    var body: some View {
        Section {
            Map(position: $camera) { UserAnnotation() }
                .onMapCameraChange(frequency: .continuous) { place = Coordinate(lon: $0.region.center.longitude, lat: $0.region.center.latitude) }
                .overlay { Image(systemName: "plus.viewfinder").font(.largeTitle).foregroundStyle(.tint).shadow(color: .white, radius: 2).allowsHitTesting(false).accessibilityHidden(true) }
                .frame(height: 220).listRowInsets(EdgeInsets())
                .accessibilityLabel("Map for choosing the place. The place is the middle of the map.")
            Button(locating ? "Finding you" : "Use where I am", systemImage: "location") { locate() }.disabled(locating)
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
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
}
