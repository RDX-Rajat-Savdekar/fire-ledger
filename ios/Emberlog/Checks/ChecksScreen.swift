import Charts
import EmberlogCore
import SwiftUI

/// How good were the forecasts? Scores from past fires, the bad ones included.
struct ChecksScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            Group {
                if let checks = model.checks { list(checks) } else { Waiting(what: "checks") }
            }
            .navigationTitle("Checks")
            .safeAreaInset(edge: .top) { OfflineNote() }
        }
    }

    private func list(_ c: Checks) -> some View {
        List {
            Section {
                Text(verdict(c)).font(.title3.bold())
                RankingChart(rankings: c.rankings)
                Text("How to read it: 0.5 is a coin toss, 1 is perfect. A big day has \(c.bigDaySquares) or more newly burning squares.").font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Which squares will burn?") } footer: {
                Text("\(c.days) days of 2025, picked partly because they had fires. Only \(c.bigDays) were big, and two days hold \(percent(c.twoDayShare)) of the fire, so this can still change with more years.")
            }
            Section("See it on a map") {
                NavigationLink { TestDayMap() } label: { Label("Test day map", systemImage: "map") }
                NavigationLink { TownEdgeMap() } label: { Label("Town edge map", systemImage: "house.and.flag") }
            }
            Section {
                ForEach(c.rankings, id: \.self) { r in LabeledContent(r.label, value: percent(r.topShare)) }
            } header: { Text("Fire caught in the riskiest 5%") } footer: { Text("Of all squares on all days, each score marks 5% as riskiest. This is the part of the fire inside them.") }
            Section {
                SpreadChart(spread: c.spread)
                ForEach(c.spread, id: \.self) { s in
                    LabeledContent { Text(times(s)).monospacedDigit() } label: {
                        Text(s.name)
                        Text("Seen \(Say.acres(hectares: s.seenHa)), simulated \(Say.acres(hectares: s.modelHa))")
                    }
                }
            } header: { Text("Fire spread against satellites") } footer: {
                Text("The chart shows overlap with the ground that newly burned, for the simulator and for a plain ring of the same size. The list shows how much ground the simulator burned compared with what was seen.")
            }
            Section {
                SaidChart(points: c.reliability)
            } header: { Text("Do the chances mean what they say?") } footer: {
                Text("The dashed line would be right. \(top(c))The part of runs that agree is not a chance.")
            }
            Section {
                ForEach(c.wind, id: \.self) { w in
                    LabeledContent { Text("\(mph(w.measuredMs)) measured\n\(mph(w.forecastMs)) forecast").multilineTextAlignment(.trailing).monospacedDigit() } label: {
                        Text("\(w.label) wind")
                        Text("\(w.hours.formatted()) hours")
                    }
                }
            } header: { Text("Forecast wind against weather stations") } footer: {
                Text("Hours are sorted by the measured wind. That alone makes any forecast look too low on windy hours, so part of the gap is expected.")
            }
            Section {
                LabeledContent("All three satellites", value: c.detections.formatted())
                LabeledContent("Without Suomi NPP", value: c.detectionsWithoutSnpp.formatted())
            } header: { Text("Fire detections in 2025") } footer: {
                Text("Suomi NPP stopped sending fire data in November 2026. Counts drop by \(percent(1 - Double(c.detectionsWithoutSnpp) / Double(max(c.detections, 1)))) without it, with no change in the fires themselves.")
            }
            Section { Text("Source: \(c.source)"); Text(Say.notOfficial) }.font(.footnote)
        }
    }

    private func verdict(_ c: Checks) -> String {
        switch c.trainedWinsBigDays {
        case true: "Trained models did better on big fire days"
        case false: "The simple index did better on big fire days"
        default: "Nothing to compare yet"
        }
    }
    private func top(_ c: Checks) -> String {
        c.reliability.last.map { "Where \($0.said.formatted(.percent.precision(.fractionLength(1)))) of runs burned the ground, \(percent($0.burned)) of it burned. " } ?? ""
    }
    private func times(_ s: Checks.Spread) -> String {
        guard s.seenHa > 0 else { return "none seen" }
        let t = s.modelHa / s.seenHa
        return t.formatted(.number.precision(.fractionLength(t < 10 ? 1 : 0))) + "×"
    }
    private func mph(_ ms: Double) -> String { "\((ms * 2.23694).formatted(.number.precision(.fractionLength(0)))) mph" }
}

private func percent(_ part: Double) -> String { part.formatted(.percent.precision(.fractionLength(0))) }

/// Two marks per score. Shape and words tell them apart, not only colour.
private struct RankingChart: View {
    var rankings: [Checks.Ranking]

    var body: some View {
        Chart {
            RuleMark(x: .value("Coin toss", 0.5)).foregroundStyle(.secondary).lineStyle(.init(lineWidth: 1, dash: [4, 3]))
            ForEach(rankings, id: \.self) { r in
                ForEach([("Big fire days", r.bigDays), ("Small days", r.smallDays)], id: \.0) { kind, value in
                    PointMark(x: .value("Ranking", value), y: .value("Score", r.label))
                        .foregroundStyle(by: .value("Days", kind)).symbol(by: .value("Days", kind)).symbolSize(110)
                        .annotation(position: .top, spacing: 1) { Text(value.formatted(.number.precision(.fractionLength(2)))).font(.caption2.monospacedDigit()) }
                        .accessibilityLabel("\(r.label), \(kind)")
                }
            }
        }
        .chartXScale(domain: 0.3...0.95)
        .chartForegroundStyleScale(["Big fire days": Ramp.color(3), "Small days": Color.teal])
        .chartYAxis { AxisMarks(position: .leading) { _ in AxisValueLabel().font(.caption2.weight(.semibold)).foregroundStyle(.primary) } }
        .frame(height: CGFloat(rankings.count) * 54 + 60)
    }
}

private struct SpreadChart: View {
    var spread: [Checks.Spread]

    var body: some View {
        Chart(spread, id: \.self) { s in
            ForEach([("Simulator", s.modelOverlap), ("Plain ring", s.ringOverlap)], id: \.0) { kind, value in
                BarMark(x: .value("Overlap", value), y: .value("Test", s.name), height: 8)
                    .foregroundStyle(by: .value("Kind", kind)).position(by: .value("Kind", kind))
                    .accessibilityLabel("\(s.name), \(kind)").accessibilityValue("overlap \(percent(value))")
            }
        }
        .chartForegroundStyleScale(["Simulator": Ramp.color(3), "Plain ring": Color.gray])
        .chartXAxis { AxisMarks { mark in AxisGridLine(); AxisValueLabel { if let v = mark.as(Double.self) { Text(percent(v)) } } } }
        .chartYAxis { AxisMarks(preset: .extended, position: .leading) { _ in AxisValueLabel().font(.caption2) } }
        .frame(height: CGFloat(spread.count) * 30 + 60)
    }
}

private struct SaidChart: View {
    var points: [Checks.SaidAndBurned]

    var body: some View {
        Chart {
            ForEach([0.0, 1.0], id: \.self) { LineMark(x: .value("Said", $0), y: .value("Burned", $0), series: .value("Line", "right")) }
                .foregroundStyle(.secondary).lineStyle(.init(lineWidth: 1, dash: [4, 3])).accessibilityHidden(true)
            ForEach(points, id: \.self) { p in
                LineMark(x: .value("Said", p.said), y: .value("Burned", p.burned), series: .value("Line", "simulator")).foregroundStyle(Ramp.color(3))
                PointMark(x: .value("Said", p.said), y: .value("Burned", p.burned)).foregroundStyle(Ramp.color(3))
                    .accessibilityLabel("\(percent(p.said)) of runs").accessibilityValue("\(percent(p.burned)) burned")
            }
        }
        .chartXScale(domain: 0...1).chartYScale(domain: 0...1)
        .chartXAxis { AxisMarks(values: [0, 0.25, 0.5, 0.75, 1]) { mark in AxisGridLine(); AxisValueLabel { if let v = mark.as(Double.self) { Text(percent(v)) } } } }
        .chartYAxis { AxisMarks(values: [0, 0.25, 0.5, 0.75, 1]) { mark in AxisGridLine(); AxisValueLabel { if let v = mark.as(Double.self) { Text(percent(v)) } } } }
        .chartXAxisLabel("Part of the runs that burned it").chartYAxisLabel("Part that burned")
        .frame(height: 220)
    }
}
