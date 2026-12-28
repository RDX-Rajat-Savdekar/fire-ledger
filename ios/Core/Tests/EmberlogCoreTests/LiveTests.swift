import Foundation
import Testing
@testable import EmberlogCore

struct LiveTests {
    var now: Now
    let time = Date(timeIntervalSince1970: 1_798_480_800)
    let home = SavedPlace(name: "Home", at: Coordinate(lon: -118.3, lat: 34.2), miles: 5)
    init() throws { now = try Wire.decode(Now.self, fixture("now")) }

    @Test func distancesAreMeasuredToTheEdgeAndZeroInside() {
        let square = Geometry.areas([[[(0, 0), (1, 0), (1, 1), (0, 1), (0, 0)].map { Coordinate(lon: $0.0, lat: $0.1) },
                                      [(0.4, 0.4), (0.6, 0.4), (0.6, 0.6), (0.4, 0.6), (0.4, 0.4)].map { Coordinate(lon: $0.0, lat: $0.1) }]])
        #expect(square.miles(from: Coordinate(lon: 0.2, lat: 0.2)) == 0)
        #expect(abs(square.miles(from: Coordinate(lon: 0.5, lat: 0.5)) - 6.9) < 0.1)   // in the hole
        #expect(abs(square.miles(from: Coordinate(lon: 0.5, lat: 1.1)) - 6.9) < 0.1)   // straight up from an edge, not from a corner
        #expect(abs(Geometry.point(Coordinate(lon: -118, lat: 34)).miles(from: Coordinate(lon: -118, lat: 35)) - 69) < 0.1)
    }

    @Test func aPlaceKnowsItsWarningsAndTheNearestConfirmedFire() {
        let s = home.status(now, at: time)
        #expect(s.warnings.map(\.event) == ["Red Flag Warning"] && s.maybe.map(\.event) == ["Air Quality Alert"])
        // The dispatch call is nearer than the fire, and does not count.
        #expect(s.nearest?.fire.name == "Canyon" && s.close)
        #expect(home.status(now, at: .distantFuture).warnings.isEmpty)
        let far = SavedPlace(name: "Desert", at: Coordinate(lon: -117.8, lat: 34.7), miles: 5).status(now, at: time)
        #expect(far.warnings.isEmpty && !far.close && far.nearest != nil && far.maybe.count == 1)
    }

    @Test func anUpdateOfTheSameWarningHasTheSameKey() {
        let first = home.news(now, at: time)
        #expect(first.count == 3)
        #expect(first.contains { $0.title == "Fire near Home" && $0.body.contains("Canyon, 120 acres") })
        var later = now
        later.warnings[0].id = "w1-update"
        #expect(home.news(later, at: time).map(\.key) == first.map(\.key))
    }

    @Test func oldChecksAreNotTrusted() {
        #expect(Now.fresh(time, at: time + 60) && !Now.fresh(time, at: time + 3600) && !Now.fresh(nil, at: time))
    }

    @Test func eachMessageIsGivenOnceAndAgainAfterItEnded() async throws {
        let store = try Store(path: ":memory:")
        try await store.save(places: [home])
        #expect(try await store.places() == [home])
        #expect(try await store.untold(now, at: time).count == 3)
        #expect(try await store.untold(now, at: time).isEmpty)
        var calm = now
        (calm.warnings, calm.fires) = ([], [])
        #expect(try await store.untold(calm, at: time).isEmpty)
        #expect(try await store.untold(now, at: time).count == 3)
    }

    @Test func growthCanBeRead() throws {
        let g = try Wire.decode(FlightOutlines.self, fixture("outlines"))
        #expect(g.outlines.map(\.acres) == [309, 806, 2677])
    }
}
