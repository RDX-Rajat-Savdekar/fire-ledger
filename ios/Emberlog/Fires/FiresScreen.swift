import EmberlogCore
import SwiftUI

struct FiresScreen: View {
    enum Order: String, CaseIterable { case newest = "Newest", largest = "Largest", name = "Name" }
    @Environment(AppModel.self) private var model
    @State private var asMap = UserDefaults.standard.string(forKey: "fires") != "list"
    @State private var search = ""
    @State private var order = Order.newest
    @State private var onlyReview = false
    @State private var path: [UUID] = []
    @State private var view = MapView.county

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if model.fires.isEmpty { Waiting(what: "fires").frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if asMap { map } else { list }
            }
            .navigationTitle("Fires").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show as", selection: $asMap) { Text("Map").tag(true); Text("List").tag(false) }.pickerStyle(.segmented).frame(width: 180)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Sort and filter", systemImage: "line.3.horizontal.decrease") {
                        Picker("Order", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue) } }
                        Toggle("Only fires waiting for a person", isOn: $onlyReview)
                    }
                }
            }
            .navigationDestination(for: UUID.self) { FireDetailScreen(id: $0) }
        }
    }

    private var shown: [Fire] {
        let found = model.fires.filter { (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) && (!onlyReview || $0.needsReview) }
        return switch order {
        case .newest: found.sorted { ($0.startedOn ?? "", $0.name) > ($1.startedOn ?? "", $1.name) }
        case .largest: found.sorted { ($0.acres ?? -1) > ($1.acres ?? -1) }
        case .name: found.sorted { $0.name < $1.name }
        }
    }

    private var list: some View {
        List {
            Section {
                ForEach(shown) { fire in NavigationLink(value: fire.id) { FireRow(fire: fire) } }
            } header: { Text("\(shown.count) of \(model.fires.count) fires, Los Angeles County, 2025 and 2026") } footer: { Text(Say.notOfficial) }
        }
        .overlay { if shown.isEmpty { ContentUnavailableView.search(text: search) } }
        .searchable(text: $search, prompt: "Fire name")
        .refreshable { await model.sync() }
        .safeAreaInset(edge: .top) { OfflineNote() }
    }

    private var map: some View {
        FireMap(shapes: shown.compactMap { f in
            if case .areas(let a) = f.geometry { MapShape(id: f.id.uuidString, areas: a, look: .fire(open: false)) } else { nil }
        }, pins: shown.map { MapPin(id: $0.id.uuidString, title: $0.name, place: $0.middle, kind: .fire) }, view: view,
                insets: UIEdgeInsets(top: 110, left: 12, bottom: 100, right: 12),
                onPin: { UUID(uuidString: $0).map { path.append($0) } })
            .ignoresSafeArea()
            .overlay(alignment: .top) { OfflineNote().padding(.top, 8) }
            .overlay(alignment: .bottomTrailing) {
                ToolButton(name: "Show the whole county", icon: "scope") { view = .county.turned(after: view) }.panel(22).padding(12)
            }
            .overlay(alignment: .bottomLeading) {
                Text("\(shown.count) fires. Tap a marker.").font(.caption).padding(.horizontal, 12).padding(.vertical, 8).panel(14).padding(12)
            }
    }
}

extension MapView {
    func turned(after other: MapView) -> MapView { var v = self; v.turn = other.turn + 1; return v }
}

extension Fire {
    /// The point of a fire, or the middle of its largest area.
    var middle: Coordinate {
        switch geometry {
        case .point(let p): return p
        case .areas(let areas):
            let ring = areas.compactMap(\.first).max { $0.count < $1.count } ?? []
            let lon = ring.map(\.lon), lat = ring.map(\.lat)
            return Coordinate(lon: ((lon.min() ?? 0) + (lon.max() ?? 0)) / 2, lat: ((lat.min() ?? 0) + (lat.max() ?? 0)) / 2)
        }
    }

    var startText: String {
        if let startedAt { return Say.fireTime(startedAt) }
        guard let startedOn, let day = Self.day.date(from: startedOn) else { return "Start not reported" }
        return day.formatted(Date.FormatStyle(locale: Locale(identifier: "en_US"), timeZone: Say.losAngeles).month(.abbreviated).day().year()) + ", time not reported"
    }
    private static let day: DateFormatter = {
        let f = DateFormatter()
        (f.locale, f.timeZone, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), Say.losAngeles, "yyyy-MM-dd")
        return f
    }()
}

private struct FireRow: View {
    var fire: Fire
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(fire.name).font(.headline)
            Text(Say.acres(fire.acres)).monospacedDigit().foregroundStyle(fire.acres == nil ? .secondary : .primary)
            Text(fire.startText).font(.subheadline).foregroundStyle(.secondary)
            if fire.needsReview { Label("May be the same as another record", systemImage: "questionmark.circle").font(.caption).foregroundStyle(.orange) }
        }
        .accessibilityElement(children: .combine)
    }
}
