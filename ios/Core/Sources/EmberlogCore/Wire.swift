import Foundation

// The answers of the server, as described in its /openapi.json. Fixtures shared with the server's own tests
// (Tests/EmberlogCoreTests/Fixtures) fail on one side or the other if the two drift apart.

public struct Coordinate: Hashable, Sendable {
    public var lon: Double
    public var lat: Double
    public init(lon: Double, lat: Double) { (self.lon, self.lat) = (lon, lat) }
}

/// GeoJSON, longitude first. The app draws points and areas; anything else is reduced to its first position.
public enum Geometry: Codable, Hashable, Sendable {
    case point(Coordinate)
    case areas([[[Coordinate]]])  // polygons, each a list of rings: the outside first, then holes

    private enum Keys: String, CodingKey { case type, coordinates }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let ring = { (r: [[Double]]) in r.compactMap { $0.count >= 2 ? Coordinate(lon: $0[0], lat: $0[1]) : nil } }
        func first(_ found: [[Double]]?) throws -> Geometry {
            guard let place = ring(found ?? []).first else {
                throw DecodingError.dataCorruptedError(forKey: .coordinates, in: c, debugDescription: "no position")
            }
            return .point(place)
        }
        switch try c.decode(String.self, forKey: .type) {
        case "Point": self = try first([c.decode([Double].self, forKey: .coordinates)])
        case "Polygon": self = .areas([try c.decode([[[Double]]].self, forKey: .coordinates).map(ring)])
        case "MultiPolygon": self = .areas(try c.decode([[[[Double]]]].self, forKey: .coordinates).map { $0.map(ring) })
        case "MultiPoint", "LineString": self = try first(c.decode([[Double]].self, forKey: .coordinates))
        case "MultiLineString": self = try first(c.decode([[[Double]]].self, forKey: .coordinates).first)
        case let other: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown shape \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .point(let p):
            try c.encode("Point", forKey: .type)
            try c.encode([p.lon, p.lat], forKey: .coordinates)
        case .areas(let polygons):
            try c.encode("MultiPolygon", forKey: .type)
            try c.encode(polygons.map { $0.map { $0.map { [$0.lon, $0.lat] } } }, forKey: .coordinates)
        }
    }
}

public struct Damage: Codable, Hashable, Sendable {
    public var checked: Bool
    public var buildings: [String: Int]?
}

public struct Satellite: Codable, Hashable, Sendable {
    public var checked: Bool
    public var detections: Int?
    public var firstSeen: Date?
}

public struct Fire: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var startedOn: String?  // a Los Angeles calendar day, not a moment
    public var startedAt: Date?
    public var acres: Double?
    public var county: String?
    public var damage: Damage
    public var satellite: Satellite
    public var needsReview: Bool
    public var changedAt: Date
    public var geometry: Geometry
}

public enum ReportStatus: String, Codable, CaseIterable, Sendable { case open, closed }

public struct Report: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var version: Int
    public var note: String
    public var status: ReportStatus
    public var deviceId: String
    public var deviceTime: Date
    public var changedAt: Date
    public var geometry: Geometry
}

public struct Removed: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case fire, report }
    public var kind: Kind
    public var id: UUID
}

public struct Changes: Codable, Sendable {
    public var fires: [Fire]
    public var reports: [Report]
    public var removed: [Removed]
    public var cursor: String
    public var more: Bool
}

/// One thing a person did. `opId` never changes once the action has been sent, so a resend is recognised.
public struct Action: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case create, edit, delete }
    public var type: Kind
    public var opId: UUID
    public var reportId: UUID
    public var deviceTime: Date
    public var baseVersion: Int?
    public var note: String?
    public var status: ReportStatus?
    public var lon: Double?
    public var lat: Double?
}

struct Push: Codable {
    var deviceId: String
    var ops: [Action]
}

public struct ServerReport: Codable, Hashable, Sendable {
    public var version: Int
    public var note: String
    public var status: ReportStatus
    public var deleted: Bool
    public var deviceId: String
}

public struct Answer: Codable, Sendable {
    public enum Result: String, Codable, Sendable { case applied, conflict, retry, rejected }
    public var opId: UUID?
    public var result: Result
    public var version: Int?
    public var current: ServerReport?
    public var reason: String?
}

struct PushResult: Codable { var results: [Answer] }

public struct Fact: Codable, Hashable, Sendable {
    public var field: String
    public var value: String
    public var chosen: Bool
    public var reason: String
    public var source: String
    public var method: String?
    public var reportedAt: Date?
    public var fetchedAt: Date
    public var url: String
}

public struct OpenQuestion: Codable, Hashable, Sendable {
    public var aSource: String
    public var aKey: String
    public var bSource: String
    public var bKey: String
    public var reason: String
}

public struct FireDetail: Codable, Sendable {
    public var facts: [Fact]
    public var needsAPerson: [OpenQuestion]
}

public struct Layer: Codable, Sendable {
    public var name: String
    public var unit: String
    public var label: String
    public var meaning: String
    public var values: [[Double?]]  // hour, then forecast point. nil is missing, never zero
}

public struct RiskGrid: Codable, Sendable {
    public var source: String
    public var times: [Date]
    public var issued: [Date?]
    public var corners: [Double]
    public var cellIds: [Int]
    public var cellCorners: [Int]
    public var cellPoints: [Int]
    public var layers: [Layer]
}

public struct Outline: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case reached, half }
    public var kind: Kind
    public var hour: Int
    public var geometry: Geometry
}

public struct SpreadRun: Codable, Hashable, Identifiable, Sendable {
    public var fireId: UUID
    public var name: String
    public var start: Date
    public var lon: Double
    public var lat: Double
    public var hours: Int
    public var runs: Int
    public var issued: [Date]
    public var nearlyAllHa: [Double]
    public var halfHa: [Double]
    public var warnings: [String]
    public var outlines: [Outline]
    public var id: UUID { fireId }
}

public struct NotSimulated: Codable, Hashable, Sendable {
    public var fireId: UUID
    public var name: String
    public var reason: String
}

public struct SpreadRuns: Codable, Sendable {
    public var source: String
    public var runs: [SpreadRun]
    public var notSimulated: [NotSimulated]
}

public enum Wire {
    public static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .iso8601
        return try d.decode(type, from: data)
    }

    public static func encode(_ value: some Encodable) throws -> Data {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = .sortedKeys
        return try e.encode(value)
    }
}
