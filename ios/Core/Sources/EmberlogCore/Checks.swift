import Foundation

/// How good the forecasts were, measured on past fires. Nothing in it is live.
public struct Checks: Codable, Sendable {
    /// How well one score sorts squares. For days: 0.5 is a coin toss, 1 is perfect.
    public struct Ranking: Codable, Hashable, Sendable {
        public var label: String
        public var trained: Bool
        public var topShare: Double
        public var smallDays: Double
        public var bigDays: Double
    }
    public struct Spread: Codable, Hashable, Sendable {
        public var name: String
        public var hours: Double
        public var modelOverlap: Double
        public var ringOverlap: Double
        public var seenHa: Double
        public var modelHa: Double
        public var townShare: Double?
    }
    public struct SaidAndBurned: Codable, Hashable, Sendable { public var said: Double, burned: Double }
    public struct Wind: Codable, Hashable, Sendable { public var label: String, hours: Int, measuredMs: Double, forecastMs: Double }
    public struct TestDay: Codable, Hashable, Sendable {
        public var day: String        // a calendar day in Los Angeles, not a moment, so it stays text
        public var classes: [Int?]
        public var burned: [Int]
    }

    public var source: String
    public var days: Int
    public var burning: Int
    public var twoDayShare: Double
    public var bigDaySquares: Int
    public var smallDays: Int
    public var bigDays: Int
    public var rankings: [Ranking]
    public var spread: [Spread]
    public var reliability: [SaidAndBurned]
    public var wind: [Wind]
    public var detections: Int
    public var detectionsWithoutSnpp: Int
    public var cellIds: [Int]
    public var townEdge: [Int?]
    public var testDays: [TestDay]

    /// Whether any trained score sorted squares better on big days than every simple one. nil: nothing to compare.
    public var trainedWinsBigDays: Bool? {
        guard let trained = rankings.filter(\.trained).map(\.bigDays).max(),
              let simple = rankings.filter({ !$0.trained }).map(\.bigDays).max() else { return nil }
        return trained > simple
    }

    /// The classes belong to `cellIds`; if the map has other squares, drawing them would put colours in the wrong places.
    public func fits(_ weather: WeatherGrid) -> Bool {
        cellIds == weather.grid.cellIds && townEdge.count == cellIds.count && testDays.allSatisfy { $0.classes.count == cellIds.count }
    }

    public static func count(_ classes: [Int?], _ kind: Int?) -> Int { classes.count { $0 == kind } }
}
