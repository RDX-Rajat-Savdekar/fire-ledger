import EmberlogCore
import SwiftUI

// MARK: - colours

/// Five steps with steadily changing lightness, so they stay in order for colour-blind eyes and in grey.
/// By day dark means more; at night bright means more, because dark steps would vanish on a dark map.
nonisolated enum Ramp {
    static let day: [UInt32] = [0xF4EBCB, 0xE9C46A, 0xDB8A3C, 0xB4463C, 0x5E1F49]
    static let night: [UInt32] = [0x3D2F5B, 0x82356B, 0xC74A50, 0xEE8B3B, 0xF9DE78]

    static func ui(_ step: Int, dark: Bool) -> UIColor { UIColor(hex: (dark ? night : day)[step]) }
    static func color(_ step: Int) -> Color { Color(UIColor { ui(step, dark: $0.userInterfaceStyle == .dark) }) }

    /// Early arrival is the strong end. `part` runs from 0 (first hour) to 1 (last hour).
    static func arrival(_ part: Double, dark: Bool) -> UIColor {
        let place = (1 - min(max(part, 0), 1)) * 4, low = min(Int(place), 3)
        return ui(low, dark: dark).mixed(with: ui(low + 1, dark: dark), by: place - Double(low))
    }
    static func arrivalColor(_ part: Double) -> Color { Color(UIColor { arrival(part, dark: $0.userInterfaceStyle == .dark) }) }
}

nonisolated extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    func mixed(with other: UIColor, by part: Double) -> UIColor {
        let a = cgColor.components!, b = other.cgColor.components!  // red, green, blue, alpha: every colour here is made from hex
        let m = zip(a, b).map { $0 + ($1 - $0) * part }
        return UIColor(red: m[0], green: m[1], blue: m[2], alpha: m[3])
    }
}

// MARK: - words

enum Say {
    static let losAngeles = TimeZone(identifier: "America/Los_Angeles")!

    /// "Tue, Jan 7, 2025 at 10:30 AM PST". Fire data is always shown in Los Angeles time, wherever the phone is.
    static func fireTime(_ t: Date) -> String { text(t, losAngeles) }
    /// The phone's own zone, for what happened on this phone.
    static func phoneTime(_ t: Date) -> String { text(t, .current) }

    private static func text(_ t: Date, _ zone: TimeZone) -> String {
        var style = Date.FormatStyle(locale: Locale(identifier: "en_US"), timeZone: zone)
        style = style.weekday(.abbreviated).month(.abbreviated).day().year().hour().minute()
        return "\(t.formatted(style)) \(zoneName(zone, t))"
    }

    static func shortDay(_ t: Date) -> String {
        t.formatted(Date.FormatStyle(locale: Locale(identifier: "en_US"), timeZone: losAngeles).month(.abbreviated).day())
    }
    static func hour(_ t: Date) -> String {
        t.formatted(Date.FormatStyle(locale: Locale(identifier: "en_US"), timeZone: losAngeles).hour())
    }
    static func zoneName(_ zone: TimeZone, _ t: Date) -> String {
        // iOS shortens some zones to "GMT+5:30"; that is still a clear zone.
        zone.localizedName(for: zone.isDaylightSavingTime(for: t) ? .shortDaylightSaving : .shortStandard, locale: Locale(identifier: "en_US")) ?? zone.identifier
    }

    static func acres(_ a: Double?) -> String {
        guard let a else { return "Size not reported" }
        return a.formatted(.number.precision(.fractionLength(a < 10 ? 1 : 0))) + (a == 1 ? " acre" : " acres")
    }
    static func acres(hectares: Double) -> String { acres(hectares * 2.47105) }

    static func place(_ p: Coordinate) -> String { String(format: "%.4f, %.4f", p.lat, p.lon) }

    static let notOfficial = "Not an official source. For evacuation or safety, follow local officials and call 911 in an emergency."
}

// MARK: - shared pieces

/// A small number on top of the map.
struct StatCard: View {
    var title: String
    var value: String
    var note: String?
    var step: Int?  // colour of the class, always next to its name

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
            if let note {
                HStack(spacing: 4) {
                    if let step { RoundedRectangle(cornerRadius: 3).fill(Ramp.color(step)).stroke(.secondary, lineWidth: 0.5).frame(width: 10, height: 10) }
                    Text(note).font(.caption2)
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, 12).padding(.vertical, 8)
        .panel(14)
        .accessibilityElement(children: .combine)
    }
}

/// Round buttons in a column at the edge of a map.
struct ToolButton: View {
    var name: String
    var icon: String
    var on = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.body.weight(.medium)).frame(width: 44, height: 44)
                .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension View {
    /// The one surface used for everything that floats on a map. Nearly opaque: text on top of map colours must stay readable.
    func panel(_ radius: CGFloat = 20) -> some View {
        background(Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x16211F) : .white }).opacity(0.94), in: .rect(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).stroke(.primary.opacity(0.12), lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
    }
}

/// Says that the numbers come from the phone's own copy.
struct OfflineNote: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if model.noAnswer {
            Label(model.lastSync.map { "Offline. Saved \(Say.phoneTime($0))" } ?? "Offline. Nothing saved yet", systemImage: "wifi.slash")
                .font(.caption).padding(.horizontal, 12).padding(.vertical, 6).panel(14)
        }
    }
}

/// Loading, or an explanation with a way to try again.
struct Waiting: View {
    @Environment(AppModel.self) private var model
    var what: String

    var body: some View {
        if model.syncing || !model.loaded {
            VStack(spacing: 10) { ProgressView(); Text("Loading \(what)") }.padding(24).panel()
        } else {
            ContentUnavailableView {
                Label("No \(what) yet", systemImage: model.noAnswer ? "wifi.slash" : "tray")
            } description: {
                Text(model.syncError.map { "\($0) Once downloaded, this stays on the phone." } ?? "The server has no \(what) to send.")
            } actions: {
                Button("Try again") { Task { await model.sync() } }.buttonStyle(.borderedProminent)
            }
            .fixedSize(horizontal: false, vertical: true).padding(8).panel().padding(24)
        }
    }
}
