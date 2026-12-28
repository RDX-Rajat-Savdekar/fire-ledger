import EmberlogCore
import SwiftUI

/// One fire, and every value each agency gave, chosen or not.
struct FireDetailScreen: View {
    @Environment(AppModel.self) private var model
    var id: UUID
    @State private var detail: FireDetail?
    @State private var savedAt: Date?
    @State private var problem: String?
    @State private var loading = true
    @State private var flights: [FlightOutline] = []

    var body: some View {
        if let fire = model.fires.first(where: { $0.id == id }) {
            List {
                Section { map(fire).frame(height: 220).listRowInsets(EdgeInsets()) }
                Section {
                    LabeledContent("Size", value: Say.acres(fire.acres))
                    LabeledContent("Start", value: fire.startText)
                    LabeledContent("County", value: fire.county ?? "Not reported")
                    if fire.needsReview { Label("Another record might be this same fire. A person has not decided yet.", systemImage: "questionmark.circle") }
                }
                if !flights.isEmpty {
                    Section {
                        NavigationLink { GrowthScreen(name: fire.name, flights: flights) } label: { Label("Growth, \(flights.count) \(flights.count == 1 ? "flight" : "flights")", systemImage: "airplane") }
                    }
                }
                facts
                damage(fire)
                satellites(fire)
                Section { Text(Say.notOfficial) }
            }
            .navigationTitle(fire.name).navigationBarTitleDisplayMode(.inline)
            .task { await load() }
            .refreshable { await load() }
        } else {
            ContentUnavailableView("This fire was removed", systemImage: "flame", description: Text("The server no longer lists it in this area."))
        }
    }

    private func load() async {
        (detail, savedAt) = await model.savedDetail(id).map { ($0, $1) } ?? (nil, nil)
        do { try await model.downloadDetail(id); problem = nil } catch { problem = error.localizedDescription }
        if let fresh = await model.savedDetail(id) { (detail, savedAt) = fresh }
        loading = false
        flights = await model.flights(id)
    }

    private func map(_ fire: Fire) -> some View {
        var shapes: [MapShape] = [], places = [fire.middle]
        if case .areas(let a) = fire.geometry { shapes = [MapShape(id: "fire", areas: a, look: .fire(open: true))]; places = a.flatMap { $0.flatMap { $0 } } }
        let pins = shapes.isEmpty ? [MapPin(id: "fire", title: fire.name, place: fire.middle, kind: .fire)] : []
        return FireMap(shapes: shapes, pins: pins, view: MapView(around: places) ?? .county, insets: .init(top: 8, left: 8, bottom: 8, right: 8))
            .accessibilityElement().accessibilityLabel(shapes.isEmpty ? "Map with one point. No agency published an outline." : "Map with the outline of the \(fire.name)")
    }

    private static let fields = [("acres", "Size"), ("started_at", "Start"), ("name", "Name"), ("county", "County"), ("geom", "Outline")]

    @ViewBuilder private var facts: some View {
        if let detail {
            ForEach(Self.fields, id: \.0) { field, title in
                let rows = detail.facts.filter { $0.field == field }
                if !rows.isEmpty {
                    Section {
                        ForEach(rows, id: \.self) { FactRow(fact: $0) }
                    } header: { Text("\(title): \(rows.count) \(rows.count == 1 ? "source" : "sources")") } footer: {
                        if let why = rows.first(where: \.chosen)?.reason { Text("Rule: \(why).") }
                    }
                }
            }
            if !detail.needsAPerson.isEmpty {
                Section("Waiting for a person") {
                    ForEach(detail.needsAPerson, id: \.self) { q in
                        VStack(alignment: .leading) { Text("\(Agency.name(q.aSource)) and \(Agency.name(q.bSource))"); Text(q.reason).font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
            }
            if let problem, let savedAt { Section { Label("\(problem) Showing the copy saved \(Say.phoneTime(savedAt)).", systemImage: "wifi.slash") } }
        } else if loading {
            Section { HStack(spacing: 10) { ProgressView(); Text("Loading what each agency said") } }
        } else {
            Section {
                Label("\(problem ?? "") What each agency said is not saved on this phone yet. Open this fire once with signal to keep it.", systemImage: "wifi.slash")
                Button("Try again") { Task { loading = true; await load() } }
            }
        }
    }

    private func damage(_ fire: Fire) -> some View {
        Section("Buildings inspected") {
            if fire.damage.checked, let found = fire.damage.buildings, !found.isEmpty {
                ForEach(found.sorted { $0.value > $1.value }, id: \.key) { LabeledContent($0.key, value: $0.value.formatted()) }
            } else { Text("No inspection record. That means unknown, not zero damage.").foregroundStyle(.secondary) }
        }
    }

    private func satellites(_ fire: Fire) -> some View {
        Section("Seen by satellite") {
            if fire.satellite.checked {
                LabeledContent("Detections", value: fire.satellite.detections?.formatted() ?? "not known")
                if let first = fire.satellite.firstSeen { LabeledContent("First seen", value: Say.fireTime(first)) }
            } else { Text("Not checked. That means unknown, not zero detections.").foregroundStyle(.secondary) }
        }
    }
}

enum Agency {
    static func name(_ source: String) -> String {
        ["calfire": "CAL FIRE incident list", "frap": "FRAP final map", "wfigs": "WFIGS, federal", "air": "Aircraft mapping", "dins": "Damage inspection"][source] ?? source
    }
}

private struct FactRow: View {
    var fact: Fact

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: fact.chosen ? "checkmark.circle.fill" : "circle.dotted").foregroundStyle(fact.chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(value).fontWeight(fact.chosen ? .bold : .regular)
                    if fact.chosen { Text("Used").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 1).background(.tint.opacity(0.18), in: .capsule) }
                }
                Text(Agency.name(fact.source)).font(.subheadline)
                Text(fact.reportedAt.map { "Reported \(Say.fireTime($0))" } ?? "Report time not given. Downloaded \(Say.fireTime(fact.fetchedAt))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var value: String {
        switch fact.field {
        case "acres": Double(fact.value).map { $0.formatted(.number.precision(.fractionLength(0...1))) + " acres" } ?? fact.value
        case "started_at": (try? Date(fact.value, strategy: .iso8601)).map(Say.fireTime) ?? fact.value
        case "geom": (fact.method ?? "method not given").capitalizedFirst  // the stored value is only a record number
        default: fact.value
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
