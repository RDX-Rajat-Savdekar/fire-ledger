import Foundation

/// How one weather layer is shown: its unit on screen, its class limits and its class names.
/// Limits are fixed, so a colour means the same number at every hour. They are not official danger levels.
public struct Scale: Sendable, Hashable {
    public var layer: String
    public var title: String
    public var unit: String
    public var limits: [Double]   // four limits make five classes; a class owns its lower limit
    public var names: [String]    // from low values to high values
    public var lowIsWorse = false
    var factor = 1.0, offset = 0.0  // from the unit of the server to the unit on screen

    public static let all = [
        Scale(layer: "ffwi", title: "Fire weather index", unit: "", limits: [20, 40, 60, 80],
              names: ["Lowest", "Low", "Middle", "High", "Highest"]),
        Scale(layer: "gust_ms", title: "Wind gust", unit: "mph", limits: [20, 30, 45, 60],
              names: ["Light", "Moderate", "Strong", "Very strong", "Strongest"], factor: 2.23694),
        Scale(layer: "wind_ms", title: "Wind", unit: "mph", limits: [10, 20, 30, 40],
              names: ["Light", "Moderate", "Strong", "Very strong", "Strongest"], factor: 2.23694),
        Scale(layer: "rh", title: "Humidity", unit: "%", limits: [10, 20, 30, 50],
              names: ["Very dry", "Dry", "Fairly dry", "Moderate", "Moist"], lowIsWorse: true),
        Scale(layer: "temp_c", title: "Temperature", unit: "°F", limits: [45, 55, 65, 75],
              names: ["Cold", "Cool", "Mild", "Warm", "Hot"], factor: 1.8, offset: 32),
    ]
    public static func of(_ layer: String) -> Scale { all.first { $0.layer == layer }! }

    public func shown(_ raw: Double) -> Double { raw * factor + offset }

    /// 0 to 4, from low values to high values. Takes a value in the unit on screen, and rounds it as the screen does:
    /// otherwise 39.6 would be written as "40" next to a class that ends at 40.
    public func band(_ value: Double) -> Int { limits.firstIndex { value.rounded() < $0 } ?? limits.count }

    /// 0 to 4, where 4 is always the more fire-prone end, whichever way the numbers run.
    public func severity(_ band: Int) -> Int { lowIsWorse ? limits.count - band : band }

    public func range(_ band: Int) -> String {
        let u = unit == "%" ? "%" : unit.isEmpty ? "" : " \(unit)"
        if band == 0 { return "under \(Int(limits[0]))\(u)" }
        if band == limits.count { return "\(Int(limits[band - 1]))\(u) or more" }
        return "\(Int(limits[band - 1])) to \(Int(limits[band]))\(u)"
    }

    /// "42 mph", or the words "no data". Never a zero in place of a missing value.
    public func text(_ value: Double?) -> String {
        guard let value else { return "no data" }
        let number = String(Int(value.rounded()))
        return unit.isEmpty ? number : unit == "%" ? number + "%" : "\(number) \(unit)"
    }
}

/// One hour of the county, over all squares. nil means no square had data.
public struct CountyHour: Sendable, Equatable {
    public var middleIndex: Double?      // median of the fire weather index
    public var strongestGust: Double?    // mph
    public var lowestHumidity: Double?   // %
    public var shareHigh: Double?        // part of the squares with data whose index is 60 or more
    public var missing: Int              // squares without an index
}

/// A download of the weather grid, prepared for drawing and reading.
public struct WeatherGrid: Sendable {
    public struct Square: Sendable { public var corners: [Coordinate] }

    public let grid: RiskGrid
    public let squares: [Square]
    private let places: [String: Int]
    public let county: [CountyHour]

    public init(_ grid: RiskGrid) {
        self.grid = grid
        let corner = { (i: Int) in Coordinate(lon: grid.corners[2 * i], lat: grid.corners[2 * i + 1]) }
        squares = grid.cellIds.indices.map { i in Square(corners: (0..<4).map { corner(grid.cellCorners[4 * i + $0]) }) }
        places = Dictionary(uniqueKeysWithValues: grid.layers.enumerated().map { ($1.name, $0) })
        var weight = [Int](repeating: 0, count: (grid.cellPoints.max() ?? -1) + 1)  // squares per forecast point
        for p in grid.cellPoints { weight[p] += 1 }
        let layer = { [places] (name: String) in places[name].map { grid.layers[$0].values } }
        county = grid.times.indices.map { hour in
            let index = zip(layer("ffwi")?[hour] ?? [], weight).compactMap { v, w in v.map { ($0, w) } }.sorted { $0.0 < $1.0 }
            let total = index.reduce(0) { $0 + $1.1 }
            var seen = 0
            let middle = index.first { seen += $0.1; return 2 * seen >= total }?.0
            return CountyHour(
                middleIndex: middle,
                strongestGust: layer("gust_ms")?[hour].compactMap { $0 }.max().map(Scale.of("gust_ms").shown),
                lowestHumidity: layer("rh")?[hour].compactMap { $0 }.min(),
                shareHigh: total == 0 ? nil : Double(index.filter { $0.0.rounded() >= 60 }.reduce(0) { $0 + $1.1 }) / Double(total),
                missing: grid.cellIds.count - total)
        }
    }

    /// Value on screen for one square and hour.
    public func value(_ scale: Scale, square: Int, hour: Int) -> Double? {
        places[scale.layer].flatMap { grid.layers[$0].values[hour][grid.cellPoints[square]] }.map(scale.shown)
    }

    /// Value and band for every square at one hour; nil is missing.
    public func bands(_ scale: Scale, hour: Int) -> [Int?] {
        guard let place = places[scale.layer] else { return Array(repeating: nil, count: squares.count) }
        let points = grid.layers[place].values[hour].map { $0.map { scale.band(scale.shown($0)) } }
        return grid.cellPoints.map { points[$0] }
    }

    public func series(_ scale: Scale, square: Int) -> [Double?] {
        grid.times.indices.map { value(scale, square: square, hour: $0) }
    }

    /// The square under a finger. Squares lean a little on a longitude and latitude map, so test all four sides.
    public func square(at p: Coordinate) -> Int? {
        squares.firstIndex { s in
            var left = false, right = false
            for i in 0..<4 {
                let a = s.corners[i], b = s.corners[(i + 1) % 4]
                let side = (b.lon - a.lon) * (p.lat - a.lat) - (b.lat - a.lat) * (p.lon - a.lon)
                if side > 0 { left = true } else if side < 0 { right = true }
            }
            return !(left && right)
        }
    }

    /// The outer edges of a group of squares. Lines between two squares of the group are left out, so the inside stays visible.
    public func edge(around group: [Int]) -> [[Coordinate]] {
        var found: [Set<Int>: Int] = [:]
        for s in group { for i in 0..<4 { found[[grid.cellCorners[4 * s + i], grid.cellCorners[4 * s + (i + 1) % 4]], default: 0] += 1 } }
        return found.filter { $0.value == 1 }.map { pair, _ in pair.sorted().map { Coordinate(lon: grid.corners[2 * $0], lat: grid.corners[2 * $0 + 1]) } }
    }

    public func rose(square: Int) -> WindRose {
        let from = places["wind_from_deg"].map { grid.layers[$0].values.map { $0[grid.cellPoints[square]] } } ?? []
        return WindRose(from: from, speed: series(.of("wind_ms"), square: square))
    }
}

/// How many hours the wind came from each of eight directions, split by speed.
public struct WindRose: Sendable, Equatable {
    public static let directions = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
    public static let longNames = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
    public static let speeds = ["under 10 mph", "10 to 20", "20 to 30", "30 or more"]

    public var hours: [[Int]]  // direction, then speed group
    public var missing = 0
    public var total: Int { hours.joined().reduce(0, +) }
    public var most: Int { hours.map { $0.reduce(0, +) }.max() ?? 0 }
    /// Where the wind came from most often; nil without data.
    public var main: Int? { most == 0 ? nil : hours.firstIndex { $0.reduce(0, +) == most } }

    public init(from: [Double?], speed: [Double?]) {
        hours = Array(repeating: Array(repeating: 0, count: 4), count: 8)
        for (d, s) in zip(from, speed) {
            guard let d, let s else { missing += 1; continue }
            hours[Int((d / 45).rounded()) % 8][min(max(Int(s / 10), 0), 3)] += 1  // north is 337.5 to 22.5
        }
    }
}
