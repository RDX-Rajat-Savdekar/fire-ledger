import EmberlogCore
import SwiftUI

/// How a fire grew, as mapped from aircraft. Between two flights nobody measured, and the screen says so.
struct GrowthScreen: View {
    var name: String
    var flights: [FlightOutline]  // oldest first, never empty
    @State private var step = 0

    private var now: FlightOutline { flights[min(step, flights.count - 1)] }

    var body: some View {
        ZStack {
            FireMap(shapes: shapes, view: view, insets: .init(top: 90, left: 24, bottom: 190, right: 24))
                .ignoresSafeArea(edges: .bottom)
                .accessibilityElement().accessibilityLabel("Map with the outline of the \(name). \(Say.acres(now.acres)) on \(Say.fireTime(now.seenAt)).")
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    StatCard(title: "Mapped by \(now.source)", value: Say.acres(now.acres), note: "flight \(step + 1) of \(flights.count)")
                    if let change { StatCard(title: "Since the flight before", value: change.size, note: change.time) }
                }
                OfflineNote()
                Spacer()
                Text("Solid: this flight. Dashed: the flight before. Between flights nobody measured. A smaller number later is usually better mapping, not a smaller fire.")
                    .font(.caption).padding(.horizontal, 12).padding(.vertical, 8).panel(14)
                TimeBar(step: $step, last: flights.count - 1, title: Say.fireTime(now.seenAt), marks: [Say.shortDay(flights[0].seenAt), Say.shortDay(flights[flights.count - 1].seenAt)], pace: .milliseconds(1200))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .navigationTitle("Growth of the \(name)").navigationBarTitleDisplayMode(.inline)
    }

    private func shape(_ i: Int, _ look: MapShape.Look) -> MapShape? {
        guard flights.indices.contains(i), case .areas(let a) = flights[i].geometry else { return nil }
        return MapShape(id: "flight \(i) \(look)", areas: a, look: look)
    }
    private var shapes: [MapShape] { [shape(step, .fire(open: true)), shape(step - 1, .mapped)].compactMap(\.self) }

    private var view: MapView {
        MapView(around: flights.flatMap { f in if case .areas(let a) = f.geometry { a.flatMap { $0.flatMap { $0 } } } else { [Coordinate]() } }) ?? .county
    }

    private var change: (size: String, time: String)? {
        guard step > 0, let a = flights[step - 1].acres, let b = now.acres else { return nil }
        let gap = Duration.seconds(now.seenAt.timeIntervalSince(flights[step - 1].seenAt))
        let sign = b >= a ? "+" : "−"
        return (sign + Say.acres(abs(b - a)), "in " + gap.formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2).locale(Locale(identifier: "en_US"))))
    }
}
