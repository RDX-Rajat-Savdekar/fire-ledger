import EmberlogCore
import SwiftUI

struct RiskScreen: View {
    @Environment(AppModel.self) private var model
    @State private var scale = Scale.of("ffwi")
    @State private var hour = UserDefaults.standard.object(forKey: "hour") as? Int ?? Int(UserDefaults.standard.string(forKey: "hour") ?? "") ?? 36
    @State private var picked: Int?
    @State private var legend = !UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory  // with very large text it would cover the map
    @State private var view = MapView.county
    @State private var about = false

    var body: some View {
        ZStack {
            FireMap(weather: model.weather, scale: scale, hour: now, shapes: outline, view: view, onTap: tap)
                .ignoresSafeArea()
                .accessibilityElement().accessibilityLabel(spokenMap)
                .accessibilityHint("The button Strongest squares lists values without the map.")
            if let weather = model.weather { controls(weather) } else { Waiting(what: "weather") }
        }
        .sheet(item: Binding { picked.map(Picked.init) } set: { picked = $0?.id }) { p in
            if let weather = model.weather {
                SquareSheet(weather: weather, square: p.id, hour: now, scale: $scale)
                    .presentationDetents([.fraction(0.45), .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.45)))
            }
        }
        .sheet(isPresented: $about) { if let weather = model.weather { AboutWeather(weather: weather, scale: scale, hour: now) { go(to: $0) } } }
    }

    private struct Picked: Identifiable { var id: Int }
    private var now: Int { min(hour, (model.weather?.grid.times.count ?? 1) - 1) }

    private var outline: [MapShape] {
        guard let picked, let s = model.weather?.squares[picked] else { return [] }
        return [MapShape(id: "picked", areas: [[s.corners + [s.corners[0]]]], look: .picked)]
    }

    private func tap(_ p: Coordinate) { picked = model.weather?.square(at: p) }

    private func go(to square: Int) {
        about = false
        guard let s = model.weather?.squares[square], let near = MapView(around: s.corners) else { return }
        move(near, wider: 0.06)
        picked = square
    }

    private func move(_ to: MapView, wider: Double = 0) {
        var v = to
        v.south -= wider; v.north += wider; v.west -= wider; v.east += wider
        v.turn = view.turn + 1
        view = v
    }

    private func controls(_ weather: WeatherGrid) -> some View {
        VStack(spacing: 10) {
            Menu {
                Picker("Layer", selection: $scale) { ForEach(Scale.all, id: \.self) { Text($0.title).tag($0) } }
            } label: {
                HStack(spacing: 6) { Text(scale.title).font(.headline); Image(systemName: "chevron.down").font(.caption.bold()) }
                    .padding(.horizontal, 18).padding(.vertical, 11).panel(22)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Layer: \(scale.title)")
            CountyCards(county: weather.county[now], squares: weather.squares.count)
            OfflineNote()
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                if legend { Legend(scale: scale, missing: weather.county[now].missing > 0) }
                Spacer()
                VStack(spacing: 0) {
                    ToolButton(name: "Legend", icon: "list.bullet.rectangle", on: legend) { legend.toggle() }
                    ToolButton(name: "Show the whole county", icon: "scope") { move(.county) }
                    ToolButton(name: "Strongest squares and source", icon: "list.number") { about = true }
                }
                .panel(22)
            }
            TimeBar(step: $hour, last: weather.grid.times.count - 1, title: Say.fireTime(weather.grid.times[now]), marks: days(weather))
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)  // larger text lives in the sheets, where there is room
    }

    private func days(_ w: WeatherGrid) -> [String] {
        let t = w.grid.times
        return [0, t.count / 3, 2 * t.count / 3].map { Say.shortDay(t[$0]) } + [Say.hour(t[t.count - 1])]
    }

    private var spokenMap: String {
        guard let w = model.weather else { return "Map of Los Angeles County, no weather yet" }
        let c = w.county[now], index = Scale.of("ffwi")
        let middle = c.middleIndex.map { "\(index.text($0)), \(index.names[index.band($0)])" } ?? "no data"
        return "Map of Los Angeles County, \(scale.title). \(Say.fireTime(w.grid.times[now])). Fire weather index in the middle of the county: \(middle)."
    }
}

private struct CountyCards: View {
    var county: CountyHour
    var squares: Int
    private let index = Scale.of("ffwi"), gust = Scale.of("gust_ms"), rh = Scale.of("rh")

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                card("Index, middle", index, county.middleIndex)
                card("Strongest gust", gust, county.strongestGust)
                card("Driest air", rh, county.lowestHumidity)
                StatCard(title: "Index 60 or more", value: county.shareHigh.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "no data", note: "of the county")
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden).scrollClipDisabled()
    }

    private func card(_ title: String, _ scale: Scale, _ value: Double?) -> some View {
        let band = value.map(scale.band)
        return StatCard(title: title, value: scale.text(value), note: band.map { scale.names[$0] } ?? "missing", step: band.map(scale.severity))
    }
}

struct Legend: View {
    var scale: Scale
    var missing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach((0..<5).sorted { scale.severity($0) > scale.severity($1) }, id: \.self) { band in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3).fill(Ramp.color(scale.severity(band))).stroke(.secondary, lineWidth: 0.5).frame(width: 16, height: 16)
                    Text(scale.names[band]).fontWeight(.medium)
                    Text(scale.range(band)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if missing {
                HStack(spacing: 6) { HatchSample().frame(width: 16, height: 16); Text("No data") }.accessibilityElement(children: .combine)
            }
        }
        .font(.caption2)
        .padding(10).panel(14)
    }
}

struct HatchSample: View {
    var body: some View {
        Canvas { context, size in
            for x in stride(from: -size.height, to: size.width, by: 5) {
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x + size.height, y: size.height)) }, with: .style(.secondary), lineWidth: 1)
            }
        }
        .background(.gray.opacity(0.2)).clipShape(.rect(cornerRadius: 3)).overlay { RoundedRectangle(cornerRadius: 3).stroke(.secondary, lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}

/// The map as words: the strongest squares, what the number means and where it comes from.
private struct AboutWeather: View {
    var weather: WeatherGrid
    var scale: Scale
    var hour: Int
    var go: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    private var top: [(square: Int, value: Double)] {
        // Neighbours share a forecast point, so show one square per point.
        var seen = Set<Int>()
        let all = weather.squares.indices.compactMap { i -> (square: Int, value: Double)? in
            guard seen.insert(weather.grid.cellPoints[i]).inserted else { return nil }
            return weather.value(scale, square: i, hour: hour).map { (i, $0) }
        }
        return Array(all.sorted { scale.lowIsWorse ? $0.value < $1.value : $0.value > $1.value }.prefix(8))
    }

    var body: some View {
        NavigationStack {
            List {
                Section(scale.lowIsWorse ? "Lowest at this hour" : "Highest at this hour") {
                    if top.isEmpty { Text("No data for this hour") }
                    ForEach(top, id: \.square) { item in
                        Button { go(item.square) } label: {
                            LabeledContent(Say.place(weather.squares[item.square].corners[0]), value: "\(scale.text(item.value)), \(scale.names[scale.band(item.value)])")
                        }
                    }
                }
                Section("What this is") {
                    Text(weather.grid.layers.first { $0.name == scale.layer }?.meaning ?? "")
                    Text("Class names say where a number sits on its scale. They are not official danger levels.")
                    LabeledContent("Hour shown", value: Say.fireTime(weather.grid.times[hour]))
                    LabeledContent("Forecast made", value: weather.grid.issued[hour].map(Say.fireTime) ?? "not known")
                    LabeledContent("Source", value: weather.grid.source)
                    Text("Weather is known every 3 km. Squares are 1 km, so neighbours often share a value.")
                }
                Section { Text(Say.notOfficial) }
            }
            .navigationTitle(scale.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
