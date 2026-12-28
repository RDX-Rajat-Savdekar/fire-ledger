import EmberlogCore
import SwiftUI

/// Where houses meet land that can burn. The spread simulator stops at that line.
struct TownEdgeMap: View {
    @Environment(AppModel.self) private var model
    private let names = ["Wild land", "Town meets wild land", "Town", "Little that burns"]

    var body: some View {
        ClassMap(title: "Town edge", classes: model.checks?.townEdge, id: "town", short: ["wild", "edge", "town", "bare"], names: names,
                 day: [0x1F7A4D, 0xE08A1E, 0x6E63A8, 0xB9C2CC], night: [0x2E8F60, 0xF0A03C, 0x8E84C9, 0x5C6670]) {
            Text("Our spread simulator cannot burn town squares. Real fires crossed this line in January 2025.").font(.caption)
        }
    }
}

/// What a trained model said for a day it had not seen, against what burned.
struct TestDayMap: View {
    @Environment(AppModel.self) private var model
    @State private var chosen = "2025-01-08"

    private var day: Checks.TestDay? { model.checks?.testDays.first { $0.day == chosen } ?? model.checks?.testDays.first }

    var body: some View {
        ClassMap(title: "Test day", classes: day?.classes, id: "test \(day?.day ?? "")", short: ["<0.1%", "0.1%+", "0.5%+", "2%+", "5%+"],
                 names: ["under 0.1%", "0.1 to 0.5%", "0.5 to 2%", "2 to 5%", "5% or more"], day: Ramp.day, night: Ramp.night, burned: day?.burned ?? []) {
            VStack(alignment: .leading, spacing: 6) {
                Menu {
                    Picker("Day", selection: $chosen) { ForEach(model.checks?.testDays ?? [], id: \.day) { Text(name($0.day)).tag($0.day) } }
                } label: { HStack(spacing: 6) { Text(name(day?.day ?? chosen)).font(.headline); Image(systemName: "chevron.down").font(.caption.bold()) } }
                if let n = day?.burned.count { Text("\(n) \(n == 1 ? "square" : "squares") newly burning, drawn with an outline.").font(.caption) }
                Text("Colour: the chance given by the blend of trained models, from a run that had not seen this day.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// "January 8, 2025". The day has no clock time, so it is read and written in one fixed zone.
    private func name(_ day: String) -> String {
        guard let date = try? Date("\(day)T00:00:00Z", strategy: .iso8601) else { return day }
        return date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Locale(identifier: "en_US"), timeZone: .gmt))
    }
}

/// The county's squares in a few named classes, with a count for each.
private struct ClassMap<Note: View>: View {
    @Environment(AppModel.self) private var model
    var title: String
    var classes: [Int?]?
    var id: String
    var short: [String], names: [String]
    var day: [UInt32], night: [UInt32]
    var burned: [Int] = []
    @ViewBuilder var note: Note

    var body: some View {
        ZStack {
            if let weather = model.weather, let classes, let checks = model.checks, checks.fits(weather) {
                FireMap(weather: weather, paint: Paint(id: id, bands: classes, day: day, night: night, names: short), shapes: outlines(weather),
                        insets: UIEdgeInsets(top: 20, left: 12, bottom: 250, right: 12))
                    .ignoresSafeArea(edges: .bottom)
                    .accessibilityElement().accessibilityLabel("Map of Los Angeles County, \(title). The counts are listed below.")
                VStack { OfflineNote(); Spacer(); panel(classes) }.padding(.horizontal, 12).padding(.bottom, 8)
            } else if model.weather != nil, model.checks != nil {
                ContentUnavailableView("The map and the checks do not match", systemImage: "square.grid.3x3", description: Text("They are from two different downloads. Sync again."))
            } else { Waiting(what: "map") }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }

    private func outlines(_ w: WeatherGrid) -> [MapShape] {
        burned.isEmpty ? [] : [MapShape(id: "\(id) seen", areas: w.edge(around: burned).map { [[$0[0], $0[1], $0[0]]] }, look: .seen)]  // each line there and back
    }

    private func panel(_ classes: [Int?]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            note
            VStack(spacing: 4) {
                ForEach(names.indices, id: \.self) { i in
                    row(names[i], Checks.count(classes, i)) {
                        RoundedRectangle(cornerRadius: 3).fill(Color(UIColor { UIColor(hex: ($0.userInterfaceStyle == .dark ? night : day)[i]) })).stroke(.secondary, lineWidth: 0.5)
                    }
                }
                if classes.contains(nil) { row("No data", Checks.count(classes, nil)) { HatchSample() } }
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).panel()
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func row(_ name: String, _ count: Int, @ViewBuilder key: () -> some View) -> some View {
        HStack(spacing: 8) {
            key().frame(width: 16, height: 16)
            Text(name)
            Spacer()
            Text("\(count.formatted()) \(count == 1 ? "square" : "squares")").foregroundStyle(.secondary).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
