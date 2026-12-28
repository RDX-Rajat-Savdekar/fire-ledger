import Foundation
import Testing
@testable import EmberlogCore

func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")!)
}

struct WireTests {
    @Test func everyAnswerCanBeRead() throws {
        let page = try Wire.decode(Changes.self, fixture("changes"))
        #expect(page.fires.map(\.name) == ["Ridge Fire", "Canyon Fire"])
        #expect(page.fires[1].acres == nil)  // not reported stays not reported
        #expect(page.fires[0].damage.buildings?["Destroyed (>50%)"] == 3)
        #expect(try Wire.decode(FireDetail.self, fixture("fire")).facts.filter { $0.field == "acres" }.map(\.source) == ["frap", "calfire", "wfigs"])
        #expect(try Wire.decode(SpreadRuns.self, fixture("spread")).runs[0].outlines.count == 6)
    }

    @Test func whatIsStoredCanBeReadAgain() throws {
        let fires = try Wire.decode(Changes.self, fixture("changes")).fires
        #expect(try Wire.decode([Fire].self, Wire.encode(fires)) == fires)
    }

    @Test func actionsAreSentExactlyAsTheServerExpects() throws {
        let sent = try fixture("push")
        let push = try Wire.decode(Push.self, sent)
        let ours = try JSONSerialization.jsonObject(with: Wire.encode(push)) as! NSDictionary
        let expected = String(decoding: sent, as: UTF8.self)
        // UUIDs may differ in case; everything else, including which fields are absent, must match.
        let text = String(decoding: try JSONSerialization.data(withJSONObject: ours, options: .sortedKeys), as: UTF8.self).lowercased()
        let want = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: Data(expected.utf8)), options: .sortedKeys)
        #expect(text == String(decoding: want, as: UTF8.self).lowercased())
    }
}

struct WeatherTests {
    let weather: WeatherGrid
    init() throws { weather = WeatherGrid(try Wire.decode(RiskGrid.self, fixture("risk"))) }

    @Test(arguments: [(19.4, 0), (19.6, 1), (20, 1), (79.4, 3), (80, 4), (100, 4)])
    func aClassOwnsItsLowerLimit(value: Double, band: Int) { #expect(Scale.of("ffwi").band(value) == band) }

    @Test func dryAirIsTheSevereEnd() {
        let rh = Scale.of("rh")
        #expect(rh.names[rh.band(5)] == "Very dry" && rh.severity(rh.band(5)) == 4)
        #expect(rh.severity(rh.band(90)) == 0)
    }

    @Test func unitsOnScreen() {
        #expect(Scale.of("gust_ms").text(Scale.of("gust_ms").shown(10)) == "22 mph")
        #expect(Scale.of("temp_c").text(Scale.of("temp_c").shown(100)) == "212 °F")
        #expect(Scale.of("ffwi").text(nil) == "no data")
    }

    @Test func missingIsNeverZero() {
        #expect(weather.county[5] == CountyHour(middleIndex: nil, strongestGust: nil, lowestHumidity: nil, shareHigh: nil, missing: 144))
        #expect(weather.county[0].missing == 9)  // one forecast point without data covers nine squares
        #expect(weather.bands(.of("ffwi"), hour: 5).allSatisfy { $0 == nil })
    }

    @Test func countyNumbersCountSquares() {
        // Hour 0: points 0 to 14 have index 10, 15 ... 80, each on nine squares. The middle one is 45; five are 60 or more.
        #expect(weather.county[0].middleIndex == 45)
        #expect(abs(weather.county[0].shareHigh! - 5.0 / 15) < 1e-9)
    }

    @Test func aTapFindsItsSquare() {
        #expect(weather.square(at: Coordinate(lon: -118.62 + 0.0108 * 2.5, lat: 34.02 + 0.009 * 1.5)) == 14)
        #expect(weather.square(at: Coordinate(lon: -117, lat: 34)) == nil)
    }

    @Test func aGroupOfSquaresKeepsOnlyItsOuterEdge() {
        #expect(weather.edge(around: [14]).count == 4)
        let next = (0..<144).first { $0 != 14 && weather.edge(around: [14, $0]).count == 6 }
        #expect(next != nil)  // a true neighbour loses the shared line
        #expect(weather.edge(around: []).isEmpty)
    }

    @Test func roseCountsHoursFromEachDirection() {
        let rose = WindRose(from: [350, 10, 90, nil, 180], speed: [5, 25, 45, 10, nil])
        #expect(rose.hours[0] == [1, 0, 1, 0])  // 350 and 10 degrees are both north
        #expect(rose.hours[2] == [0, 0, 0, 1])
        #expect((rose.total, rose.missing, rose.main) == (3, 2, 0))
    }
}

struct ChecksTests {
    let checks: Checks
    init() throws { checks = try Wire.decode(Checks.self, fixture("checks")) }

    @Test func missingStaysMissing() {
        #expect(checks.townEdge[0] == nil && checks.spread[1].townShare == nil)
        #expect(Checks.count(checks.townEdge, nil) == 1)
        #expect((0..<4).map { Checks.count(checks.townEdge, $0) }.reduce(1, +) == checks.cellIds.count)
    }

    @Test func theVerdictFollowsTheNumbers() {
        #expect(checks.trainedWinsBigDays == false)
        var other = checks
        other.rankings[2].bigDays = 0.9
        #expect(other.trainedWinsBigDays == true)
        other.rankings.removeAll { $0.trained }
        #expect(other.trainedWinsBigDays == nil)
    }

    @Test func classesAreOnlyDrawnOnTheirOwnSquares() throws {
        let grid = try Wire.decode(RiskGrid.self, fixture("risk"))
        #expect(checks.fits(WeatherGrid(grid)))
        var moved = grid
        moved.cellIds.swapAt(0, 1)
        #expect(!checks.fits(WeatherGrid(moved)))
    }
}
