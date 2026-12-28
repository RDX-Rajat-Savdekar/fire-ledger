import Charts
import EmberlogCore
import SwiftUI

/// One tapped square: its numbers now, its trend, and where the wind came from.
struct SquareSheet: View {
    var weather: WeatherGrid
    var square: Int
    var hour: Int
    @Binding var scale: Scale
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(Say.fireTime(weather.grid.times[hour])).font(.subheadline).foregroundStyle(.secondary)
                    values
                    TrendChart(weather: weather, square: square, hour: hour, scale: scale)
                    RoseCard(rose: weather.rose(square: square), hours: weather.grid.times.count)
                }
                .padding(.horizontal, 20).padding(.bottom, 30)
            }
            .navigationTitle("Square at \(Say.place(middle))").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var middle: Coordinate {
        let c = weather.squares[square].corners
        return Coordinate(lon: c.map(\.lon).reduce(0, +) / 4, lat: c.map(\.lat).reduce(0, +) / 4)
    }

    /// The five numbers are also the buttons that choose the chart.
    private var values: some View {
        ForEach(Scale.all, id: \.self) { s in
            let value = weather.value(s, square: square, hour: hour)
            Button { scale = s } label: {
                HStack {
                    Image(systemName: s == scale ? "largecircle.fill.circle" : "circle").foregroundStyle(.tint).accessibilityHidden(true)
                    Text(s.title)
                    Spacer()
                    if let value {
                        Text(s.names[s.band(value)]).foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 3).fill(Ramp.color(s.severity(s.band(value)))).stroke(.secondary, lineWidth: 0.5).frame(width: 14, height: 14)
                    }
                    Text(s.text(value)).fontWeight(.semibold).monospacedDigit().frame(minWidth: 72, alignment: .trailing)
                }
                .frame(minHeight: 32).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(s == scale ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint("Shows its chart")
        }
    }
}

private struct TrendChart: View {
    var weather: WeatherGrid
    var square: Int
    var hour: Int
    var scale: Scale

    private struct Point: Identifiable { var id: Int; var time: Date; var value: Double; var part: Int }
    /// A gap starts a new line, so the chart never draws across hours without data.
    private var points: [Point] {
        var part = 0
        return zip(weather.grid.times, weather.series(scale, square: square)).enumerated().compactMap { i, pair in
            guard let value = pair.1 else { part += 1; return nil }
            return Point(id: i, time: pair.0, value: value, part: part)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(scale.unit.isEmpty ? scale.title : "\(scale.title), \(scale.unit)").font(.headline)
            if points.isEmpty {
                ContentUnavailableView("No data for this square", systemImage: "chart.xyaxis.line")
            } else {
                Chart {
                    ForEach(points) { p in
                        LineMark(x: .value("Time", p.time), y: .value(scale.title, p.value), series: .value("Part", p.part))
                            .foregroundStyle(.tint).lineStyle(.init(lineWidth: 2))
                    }
                    RuleMark(x: .value("Shown hour", weather.grid.times[hour])).foregroundStyle(.secondary).lineStyle(.init(lineWidth: 1, dash: [4, 3]))
                    if let now = points.first(where: { $0.id == hour }) {
                        PointMark(x: .value("Time", now.time), y: .value(scale.title, now.value)).foregroundStyle(.tint)
                            .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart))) { Text(scale.text(now.value)).font(.caption.bold()) }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: weather.grid.times.filter { Calendar.losAngeles.component(.hour, from: $0) % 12 == 0 }) { mark in
                        AxisGridLine()
                        AxisValueLabel {
                            if let t = mark.as(Date.self) {
                                Text(Calendar.losAngeles.component(.hour, from: t) == 0 ? Say.shortDay(t) : "noon")
                            }
                        }
                    }
                }
                .frame(height: 190)
                Text("Hours in \(Say.zoneName(Say.losAngeles, weather.grid.times[hour])). Dashed line: the hour on the map.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension Calendar {
    static let losAngeles: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = Say.losAngeles; return c }()
}

private struct RoseCard: View {
    var rose: WindRose
    var hours: Int
    /// Dark to light teal by day and the reverse at night; the longest reach is the strongest wind.
    private let shades = [0.3, 0.5, 0.75, 1.0]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Where the wind came from").font(.headline)
            if let main = rose.main {
                Text("Most often from the \(WindRose.longNames[main]): \(rose.hours[main].reduce(0, +)) of \(rose.total) hours.")
                HStack(spacing: 20) {
                    drawing.frame(width: 180, height: 180)
                        .accessibilityElement()
                        .accessibilityLabel(WindRose.longNames.indices.map { "\(WindRose.longNames[$0]) \(rose.hours[$0].reduce(0, +)) hours" }.joined(separator: ", "))
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach((0..<4).reversed(), id: \.self) { s in
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 3).fill(.tint.opacity(shades[s])).stroke(.secondary, lineWidth: 0.5).frame(width: 14, height: 14)
                                Text(WindRose.speeds[s])
                            }
                        }
                        Text("Outer ring: \(rose.most) hours").foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
                if rose.missing > 0 { Text("\(rose.missing) of \(hours) hours have no data.").font(.caption).foregroundStyle(.secondary) }
            } else {
                Text("No wind data for this square.").foregroundStyle(.secondary)
            }
        }
    }

    private var drawing: some View {
        Canvas { context, size in
            let middle = CGPoint(x: size.width / 2, y: size.height / 2), reach = size.width / 2 - 16
            for ring in [0.5, 1.0] {
                context.stroke(Path(ellipseIn: CGRect(x: middle.x - reach * ring, y: middle.y - reach * ring, width: 2 * reach * ring, height: 2 * reach * ring)),
                               with: .style(.secondary.opacity(0.5)), lineWidth: 0.5)
            }
            for d in 0..<8 {
                var inner = 0.0
                for s in 0..<4 where rose.hours[d][s] > 0 {
                    let outer = inner + reach * Double(rose.hours[d][s]) / Double(rose.most)
                    let from = Angle.degrees(Double(d) * 45 - 90 - 18), to = Angle.degrees(Double(d) * 45 - 90 + 18)
                    var wedge = Path()
                    wedge.addArc(center: middle, radius: outer, startAngle: from, endAngle: to, clockwise: false)
                    wedge.addArc(center: middle, radius: inner, startAngle: to, endAngle: from, clockwise: true)
                    wedge.closeSubpath()
                    context.fill(wedge, with: .style(.tint.opacity(shades[s])))
                    context.stroke(wedge, with: .style(.background), lineWidth: 1)
                    inner = outer
                }
                let angle = (Double(d) * 45 - 90) * .pi / 180
                context.draw(Text(WindRose.directions[d]).font(.system(size: 11, weight: d % 2 == 0 ? .bold : .regular)),
                             at: CGPoint(x: middle.x + cos(angle) * (reach + 9), y: middle.y + sin(angle) * (reach + 9)))
            }
        }
    }
}
