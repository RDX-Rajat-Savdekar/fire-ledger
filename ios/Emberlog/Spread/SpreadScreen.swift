import EmberlogCore
import SwiftUI

struct SpreadScreen: View {
    @Environment(AppModel.self) private var model
    @State private var chosen: UUID?
    @State private var step = 5
    @State private var showMapped = true
    @State private var legend = !UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory  // with very large text it would cover the map
    @State private var about = false
    @State private var turn = 0

    private var run: SpreadRun? { model.spread?.runs.first { $0.id == chosen } ?? model.spread?.runs.first }

    var body: some View {
        ZStack {
            FireMap(shapes: shapes, pins: pins, view: view)
                .ignoresSafeArea()
                .accessibilityElement().accessibilityLabel(spoken)
            if let run { controls(run) } else if let refused = model.spread?.notSimulated, !refused.isEmpty {
                ContentUnavailableView("No fire could be simulated", systemImage: "flame", description: Text(refused.map { "\($0.name): \($0.reason)" }.joined(separator: "\n")))
            } else { Waiting(what: "fire spread") }
        }
        .sheet(isPresented: $about) { if let run, let all = model.spread { AboutSpread(run: run, all: all, mapped: mapped(run)) } }
    }

    private func hour(_ run: SpreadRun) -> Int { min(step + 1, run.hours) }

    /// The outline agencies drew afterwards, from the merged fire record. A bare point is not an outline.
    private func mapped(_ run: SpreadRun) -> (areas: [[[Coordinate]]], fire: Fire)? {
        guard let fire = model.fires.first(where: { $0.id == run.fireId }), case .areas(let areas) = fire.geometry else { return nil }
        return (areas, fire)
    }

    private var shapes: [MapShape] {
        guard let run else { return [] }
        let h = hour(run)
        var out: [MapShape] = []
        func add(_ o: Outline, _ look: MapShape.Look) {
            if case .areas(let a) = o.geometry { out.append(MapShape(id: "\(run.id) \(o.kind) \(o.hour)", areas: a, look: look)) }
        }
        run.outlines.filter { $0.kind == .half && $0.hour == h }.forEach { add($0, .half) }
        run.outlines.filter { $0.kind == .reached && $0.hour <= h }.forEach { add($0, .reached(part($0.hour, run))) }
        if showMapped, let m = mapped(run) { out.append(MapShape(id: "\(run.id) mapped", areas: m.areas, look: .mapped)) }
        return out
    }

    private func part(_ hour: Int, _ run: SpreadRun) -> Double { run.hours > 1 ? Double(hour - 1) / Double(run.hours - 1) : 0 }
    private var pins: [MapPin] { run.map { [MapPin(id: "start", title: "Reported start", place: Coordinate(lon: $0.lon, lat: $0.lat), kind: .start)] } ?? [] }

    /// Fits the whole simulation, so the picture does not jump while it plays.
    private var view: MapView {
        guard let run else { return .county }
        let places = run.outlines.filter { $0.hour == run.hours && $0.kind == .half }.flatMap { o -> [Coordinate] in
            if case .areas(let a) = o.geometry { a.flatMap { $0.flatMap { $0 } } } else { [] }
        }
        var v = MapView(around: places + [Coordinate(lon: run.lon, lat: run.lat)]) ?? .county
        v.turn = turn
        return v
    }

    private func controls(_ run: SpreadRun) -> some View {
        let h = hour(run)
        return VStack(spacing: 10) {
            Menu {
                Picker("Fire", selection: Binding { run.id } set: { chosen = $0; step = min(step, 5) }) {
                    ForEach(model.spread?.runs ?? []) { Text($0.name).tag($0.id) }
                }
            } label: {
                HStack(spacing: 6) { Text(run.name).font(.headline); Image(systemName: "chevron.down").font(.caption.bold()) }
                    .padding(.horizontal, 18).padding(.vertical, 11).panel(22)
            }
            .buttonStyle(.plain).accessibilityLabel("Fire: \(run.name)")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    StatCard(title: "Nearly all runs agree", value: Say.acres(hectares: run.nearlyAllHa[h - 1]), note: "9 in 10 runs or more")
                    StatCard(title: "At least half agree", value: Say.acres(hectares: run.halfHa[h - 1]), note: "5 in 10 runs or more")
                    if let m = mapped(run) { StatCard(title: "Final mapped size", value: Say.acres(m.fire.acres), note: "whole fire, not this hour") }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden).scrollClipDisabled()
            OfflineNote()
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                if legend { SpreadLegend(run: run, hour: h, mapped: showMapped && mapped(run) != nil) }
                Spacer()
                VStack(spacing: 0) {
                    ToolButton(name: "Legend", icon: "list.bullet.rectangle", on: legend) { legend.toggle() }
                    ToolButton(name: "Final mapped outline", icon: "circle.dashed", on: showMapped) { showMapped.toggle() }
                        .disabled(mapped(run) == nil)
                    ToolButton(name: "Show the whole simulation", icon: "scope") { turn += 1 }
                    ToolButton(name: "About this simulation", icon: "info.circle") { about = true }
                }
                .panel(22)
            }
            TimeBar(step: $step, last: run.hours - 1,
                    title: "\(h) h after start · \(Say.fireTime(run.start.addingTimeInterval(Double(h) * 3600)))",
                    marks: ["1 h", "\((run.hours + 1) / 2) h", "\(run.hours) h"], pace: .milliseconds(600))
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var spoken: String {
        guard let run else { return "Map, no fire spread yet" }
        let h = hour(run)
        return "Simulated spread of the \(run.name), \(h) hours after the start. Nearly all runs agree on \(Say.acres(hectares: run.nearlyAllHa[h - 1])), at least half on \(Say.acres(hectares: run.halfHa[h - 1]))."
    }
}

private struct SpreadLegend: View {
    var run: SpreadRun
    var hour: Int
    var mapped: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nearly all agree, reached after").fontWeight(.medium)
            VStack(alignment: .leading, spacing: 1) {
                LinearGradient(colors: (0..<6).map { Ramp.arrivalColor(Double($0) / 5) }, startPoint: .leading, endPoint: .trailing)
                    .frame(width: 130, height: 12).clipShape(.rect(cornerRadius: 3))
                HStack { Text("1 h"); Spacer(); Text("\(run.hours) h") }.frame(width: 130)
            }
            HStack(spacing: 6) {
                HatchSample().frame(width: 22, height: 14)
                Text("At least half agree")
            }
            if mapped {
                HStack(spacing: 6) {
                    Line().stroke(style: .init(lineWidth: 2.5, dash: [6, 3])).frame(width: 22, height: 3)
                    Text("Final mapped outline")
                }
            }
            HStack(spacing: 6) { Image(systemName: "star.fill").frame(width: 22); Text("Reported start") }
        }
        .font(.caption2).padding(10).panel(14)
        .accessibilityElement(children: .combine)
    }

    private nonisolated struct Line: Shape {
        func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: 0, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
    }
}

private struct AboutSpread: View {
    var run: SpreadRun
    var all: SpreadRuns
    var mapped: (areas: [[[Coordinate]]], fire: Fire)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Read this first") {
                    ForEach(run.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle") }
                    Text("Runs that agree are not the same as runs that are right.")
                }
                Section("This simulation") {
                    LabeledContent("Reported start", value: Say.fireTime(run.start))
                    LabeledContent("Runs", value: "\(run.runs), each with slightly different wind and dryness")
                    LabeledContent("Length", value: "\(run.hours) hours")
                    ForEach(run.issued, id: \.self) { LabeledContent("Forecast made", value: Say.fireTime($0)) }
                    LabeledContent("Source", value: all.source)
                }
                Section("The dashed outline") {
                    if let mapped {
                        Text("Agencies mapped it after the fire: \(Say.acres(mapped.fire.acres)). It shows the whole fire, not where the fire was at this hour, so it cannot say whether an hour is right.")
                    } else { Text("No agency published an outline for this fire, only a point.") }
                }
                if !all.notSimulated.isEmpty {
                    Section("Could not be simulated") { ForEach(all.notSimulated, id: \.self) { LabeledContent($0.name, value: $0.reason) } }
                }
                Section { Text(Say.notOfficial) }
            }
            .navigationTitle(run.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
