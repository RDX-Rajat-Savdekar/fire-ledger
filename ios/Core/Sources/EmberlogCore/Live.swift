import Foundation

public struct Warning: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var event: String
    public var headline: String
    public var area: String
    public var severity: String
    public var startsAt: Date
    public var endsAt: Date
    public var advice: String?
    public var geometry: Geometry?  // nil: the shape is unknown, so nobody may be told they are outside it
}

public struct LiveFire: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var acres: Double?
    public var containedPercent: Double?
    public var startedAt: Date?
    public var updatedAt: Date?
    public var confirmed: Bool      // false: only a dispatch call, which may be nothing
    public var geometry: Geometry
    public var outline: Geometry?
}

/// Official warnings and current fires. The two parts are checked separately, and either can be old.
public struct Now: Codable, Sendable {
    public var warningsCheckedAt: Date?
    public var warnings: [Warning]
    public var firesCheckedAt: Date?
    public var fires: [LiveFire]

    /// The server looks every five minutes. After half an hour, "no warning" can no longer be believed.
    public static let trusted: TimeInterval = 30 * 60
    public static func fresh(_ checked: Date?, at now: Date) -> Bool { checked.map { now.timeIntervalSince($0) < trusted } ?? false }
}

public struct FlightOutline: Codable, Hashable, Sendable {
    public var seenAt: Date
    public var acres: Double?
    public var source: String
    public var geometry: Geometry
}

public struct FlightOutlines: Codable, Sendable {
    public var fireId: UUID
    public var outlines: [FlightOutline]
}

/// A place the person cares about. It is stored on this phone and never sent.
public struct SavedPlace: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var lon: Double
    public var lat: Double
    public var miles: Double
    public var at: Coordinate { Coordinate(lon: lon, lat: lat) }

    public init(id: UUID = UUID(), name: String, at: Coordinate, miles: Double) {
        (self.id, self.name, lon, lat, self.miles) = (id, name, at.lon, at.lat, miles)
    }
}

public struct PlaceStatus: Sendable {
    public var warnings: [Warning] = []       // cover the place
    public var maybe: [Warning] = []          // shape unknown: could cover it
    public var nearest: (fire: LiveFire, miles: Double)?  // confirmed fires only
    public var close = false                  // the nearest one is within the person's distance
}

/// Something to tell the person. The key stays the same for as long as the situation lasts.
public struct News: Hashable, Sendable {
    public var key: String
    public var title: String
    public var body: String
}

extension SavedPlace {
    public func status(_ now: Now, at time: Date) -> PlaceStatus {
        var s = PlaceStatus()
        for w in now.warnings where w.endsAt > time {
            guard let shape = w.geometry else { s.maybe.append(w); continue }
            if shape.miles(from: at) == 0 { s.warnings.append(w) }
        }
        for fire in now.fires where fire.confirmed {
            let far = min(fire.geometry.miles(from: at), fire.outline?.miles(from: at) ?? .infinity)
            if far < s.nearest?.miles ?? .infinity { s.nearest = (fire, far) }
            if far <= miles { s.close = true }
        }
        return s
    }

    /// Everything worth a message now. One message per warning type and place: the weather service sends a new id with every update.
    public func news(_ now: Now, at time: Date) -> [News] {
        let s = status(now, at: time)
        let warned = (s.warnings + s.maybe).map { w in
            News(key: "\(id) \(w.event)", title: "\(w.event): \(name)",
                 body: s.warnings.contains(w) ? w.headline : "\(w.area). The exact area is not known.")
        }
        let fires = now.fires.filter(\.confirmed).compactMap { f -> News? in
            let far = min(f.geometry.miles(from: at), f.outline?.miles(from: at) ?? .infinity)
            guard far <= miles else { return nil }
            let size = f.acres.map { ", \(Int($0.rounded()).formatted(.number.locale(Locale(identifier: "en_US")))) acres" } ?? ""
            return News(key: "\(id) \(f.id)", title: "Fire near \(name)", body: "\(f.name)\(size), about \(Self.text(far)) away.")
        }
        return Array(Dictionary((warned + fires).map { ($0.key, $0) }) { first, _ in first }.values).sorted { $0.key < $1.key }
    }

    public static func text(_ miles: Double) -> String { miles < 1 ? "less than 1 mile" : "\(Int(miles.rounded())) \(Int(miles.rounded()) == 1 ? "mile" : "miles")" }
}

extension Geometry {
    /// Distance to the nearest part, zero inside. Flat arithmetic around the place: fine for the size of a county.
    public func miles(from p: Coordinate) -> Double {
        let east = cos(p.lat * .pi / 180) * 69.172, north = 69.0
        let flat = { (c: Coordinate) in ((c.lon - p.lon) * east, (c.lat - p.lat) * north) }
        switch self {
        case .point(let c): let (x, y) = flat(c); return (x * x + y * y).squareRoot()
        case .areas(let areas):
            var best = Double.infinity
            for rings in areas {
                var inside = false  // crossing every ring, holes too, flips it
                for ring in rings where ring.count > 1 {
                    for (a, b) in zip(ring, ring.dropFirst() + ring.prefix(1)) {
                        let (ax, ay) = flat(a), (bx, by) = flat(b)
                        if (ay > 0) != (by > 0), ax + (0 - ay) / (by - ay) * (bx - ax) > 0 { inside.toggle() }
                        let dx = bx - ax, dy = by - ay, long = dx * dx + dy * dy
                        let t = long == 0 ? 0 : min(max(-(ax * dx + ay * dy) / long, 0), 1)
                        let x = ax + t * dx, y = ay + t * dy
                        best = min(best, (x * x + y * y).squareRoot())
                    }
                }
                if inside { return 0 }
            }
            return best
        }
    }
}
