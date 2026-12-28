import EmberlogCore
import SwiftUI

/// Official warnings, current fires, and what they mean for the person's own places.
struct NowScreen: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    @State private var alerts = true

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { clock in  // "checked 5 minutes ago" must not stand still
                if let now = model.now { list(now, clock.date) } else { Waiting(what: "live data").frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .navigationTitle("Now")
            .toolbar { ToolbarItem(placement: .primaryAction) { Button("Add a place", systemImage: "plus") { adding = true } } }
            .sheet(isPresented: $adding) { PlaceForm() }
            .task(id: model.places) { alerts = await Notify.shared.allowed() }
        }
    }

    private func list(_ now: Now, _ time: Date) -> some View {
        let active = now.warnings.filter { $0.endsAt > time }, confirmed = now.fires.filter(\.confirmed), calls = now.fires.filter { !$0.confirmed }
        return List {
            Section {
                checked("Weather warnings", now.warningsCheckedAt, time)
                checked("Fires", now.firesCheckedAt, time)
            } footer: { Text(Say.notOfficial) }
            Section {
                ForEach(model.places) { p in PlaceRow(place: p, status: p.status(now, at: time), trusted: Now.fresh(now.warningsCheckedAt, at: time) && Now.fresh(now.firesCheckedAt, at: time), town: model.townEdge(at: p.at)) }
                    .onDelete { gone in Task { await model.save(places: model.places.enumerated().filter { !gone.contains($0.offset) }.map(\.element)) } }
                Button("Add a place", systemImage: "plus") { adding = true }
            } header: { Text("My places") } footer: {
                Text((alerts || model.places.isEmpty ? "" : "Notifications are off for this app. ") + "Places stay on this phone. It compares them with the whole county's list by itself. iOS decides how often a closed app may check, so never wait for a message from here.")
            }
            Section {
                NowMap(warnings: active, fires: confirmed, places: model.places).frame(height: 260).listRowInsets(EdgeInsets())
            }
            Section("Fire weather warnings") {
                ForEach(active) { w in WarningRow(warning: w) }
                if active.isEmpty { none(now.warningsCheckedAt, "No fire weather warning for Los Angeles County", time) }
            }
            Section {
                ForEach(confirmed) { LiveFireRow(fire: $0) }
                if confirmed.isEmpty { none(now.firesCheckedAt, "No confirmed wildfire in this area", time) }
                if !calls.isEmpty {
                    DisclosureGroup("\(calls.count) dispatch \(calls.count == 1 ? "call" : "calls") without a name or size") {
                        ForEach(calls) { LiveFireRow(fire: $0) }
                    }
                }
            } header: { Text("Fires") } footer: { Text("Dispatch computers send every call to the federal list. Many are tiny or nothing, and some stay open for days, so they cause no message here.") }
            Section { Text("Sources: National Weather Service, and the federal wildfire list (WFIGS). Floods, storms and surf are left out. Evacuation orders often appear only on county sites.") }.font(.footnote)
        }
        .refreshable { await model.sync() }
        .safeAreaInset(edge: .top) { OfflineNote() }
    }

    private func checked(_ what: String, _ at: Date?, _ time: Date) -> some View {
        let fresh = Now.fresh(at, at: time)
        return Label {
            LabeledContent(what) { Text(at.map { time.timeIntervalSince($0) < 60 ? "checked just now" : "checked \($0.formatted(.relative(presentation: .numeric)))" } ?? "never checked") }
        } icon: { Image(systemName: fresh ? "checkmark.circle" : "exclamationmark.triangle.fill").foregroundStyle(fresh ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange)) }
            .accessibilityElement(children: .combine)
    }

    /// "Nothing" is only said while it can be believed.
    private func none(_ checked: Date?, _ text: String, _ time: Date) -> some View {
        Text(Now.fresh(checked, at: time) ? text : "Not known: the last check is too old").foregroundStyle(.secondary)
    }
}

private struct PlaceRow: View {
    var place: SavedPlace
    var status: PlaceStatus
    var trusted: Bool
    var town: String?

    var body: some View {
        let bad = status.close || !status.warnings.isEmpty
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: bad ? "exclamationmark.triangle.fill" : trusted ? "checkmark.circle" : "questionmark.circle")
                .foregroundStyle(bad ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(place.name).font(.headline)
                ForEach(status.warnings) { Text($0.event).fontWeight(.semibold) }
                ForEach(status.maybe) { Text("\($0.event), exact area not known") }
                if status.warnings.isEmpty && status.maybe.isEmpty { Text(trusted ? "No fire weather warning here" : "Not known: the last check is too old") }
                if let n = status.nearest { Text("Nearest confirmed fire: \(n.fire.name), \(SavedPlace.text(n.miles))").fontWeight(status.close ? .semibold : .regular) }
                else if trusted { Text("No confirmed fire in the list") }
                Text([town, "Message within \(SavedPlace.text(place.miles))"].compactMap(\.self).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct WarningRow: View {
    var warning: Warning
    var body: some View {
        DisclosureGroup {
            Text(warning.area)
            if let advice = warning.advice { Text(advice) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(warning.event).font(.headline)
                Text("\(warning.startsAt > .now ? "Starts \(Say.fireTime(warning.startsAt)), ends" : "Until") \(Say.fireTime(warning.endsAt))").font(.subheadline).foregroundStyle(.secondary)
                if warning.geometry == nil { Text("Not on the map: its exact area is not known.").font(.caption) }
            }
        }
        .font(.subheadline)
    }
}

private struct LiveFireRow: View {
    var fire: LiveFire
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(fire.name).font(.headline)
            Text(Say.acres(fire.acres) + (fire.containedPercent.map { ", \(Int($0))% contained" } ?? ""))
            if let t = fire.startedAt { Text("Reported \(Say.fireTime(t))").foregroundStyle(.secondary) }
        }
        .font(.subheadline).accessibilityElement(children: .combine)
    }
}

private struct NowMap: View {
    var warnings: [Warning], fires: [LiveFire], places: [SavedPlace]

    var body: some View {
        FireMap(shapes: warnings.compactMap { w in areas(w.geometry).map { MapShape(id: w.id, areas: $0, look: .warning) } }
                    + fires.compactMap { f in areas(f.outline).map { MapShape(id: f.id.uuidString, areas: $0, look: .fire(open: true)) } },
                pins: fires.map { f in MapPin(id: f.id.uuidString, title: f.name, place: point(f.geometry), kind: .fire) }
                    + places.map { MapPin(id: $0.id.uuidString, title: $0.name, place: $0.at, kind: .home) },
                insets: .init(top: 8, left: 8, bottom: 8, right: 8))
            .accessibilityElement().accessibilityLabel("Map of Los Angeles County with \(warnings.count) warnings, \(fires.count) confirmed fires and \(places.count) saved places. All are listed on this page.")
    }

    private func areas(_ g: Geometry?) -> [[[Coordinate]]]? { if case .areas(let a) = g { a } else { nil } }
    private func point(_ g: Geometry) -> Coordinate {
        switch g { case .point(let p): p; case .areas(let a): a.first?.first?.first ?? Coordinate(lon: -118.25, lat: 34.2) }
    }
}

private struct PlaceForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var place = Coordinate(lon: -118.25, lat: 34.2)
    @State private var miles = 10.0
    private var text: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("For example: home, school", text: $name).accessibilityIdentifier("place name") }
                PlacePicker(place: $place)
                Section { Picker("Tell me about fires within", selection: $miles) { ForEach([5.0, 10, 25, 50], id: \.self) { Text("\(Int($0)) miles").tag($0) } } }
            }
            .navigationTitle("New place").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            await Notify.shared.ask()
                            await model.save(places: model.places + [SavedPlace(name: text, at: place, miles: miles)])
                            dismiss()
                        }
                    }.disabled(text.isEmpty)
                }
            }
        }
    }
}
