import XCTest

final class FlowTests: XCTestCase {
    @MainActor private var server: PretendServer!
    @MainActor private var app: XCUIApplication!

    @MainActor override func setUp() async throws {
        continueAfterFailure = false
        server = try PretendServer()
        app = XCUIApplication()
        // A new name gives an empty phone; starting again with the same name is closing and reopening the app.
        app.launchArguments = ["-serverURL", "http://127.0.0.1:\(server.port)", "-storeName", UUID().uuidString, "-sawNotice", "YES", "-noAlerts", "YES"]
    }

    @MainActor private func open(_ tab: String) {
        app.launchArguments += ["-tab", tab]
        app.launch()
    }

    @MainActor private func see(_ text: String, _ seconds: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let found = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: seconds), "not on screen: \(text)", file: file, line: line)
    }

    /// Lists hold only the rows near the screen, so scroll until the text turns up.
    @MainActor private func find(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let found = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        for _ in 0..<6 where !found.waitForExistence(timeout: 1) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(found.exists, "not in the list: \(text)", file: file, line: line)
    }

    @MainActor private func write(_ text: String) {
        app.navigationBars.buttons["New report"].tap()
        let note = app.descendants(matching: .any)["note"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.tap()
        note.typeText(text)
        app.buttons["Save"].tap()
    }

    @MainActor func testAReportWrittenOfflineSurvivesARestartAndIsSentLater() {
        open("reports")
        see("Gate on the north road is locked")
        server.go(down: true)
        write("Smoke behind the ridge")
        see("Waiting to send")
        app.terminate()
        app.launch()
        see("Smoke behind the ridge")
        see("Offline")
        XCTAssertFalse(server.notes().contains("Smoke behind the ridge"))
        server.go(down: false)
        app.navigationBars.buttons["Sync"].tap()
        app.buttons.matching(NSPredicate(format: "label IN {'Try again', 'Sync now'}")).firstMatch.tap()
        see("Up to date")
        XCTAssertTrue(server.notes().contains("Smoke behind the ridge"))
    }

    @MainActor func testAConflictShowsBothTextsAndSendsTheChosenOne() {
        open("reports")
        see("Gate on the north road is locked")
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Gate on'")).firstMatch.tap()
        app.buttons["Edit"].tap()
        server.otherPersonWrites("Gate is open now")
        let note = app.descendants(matching: .any)["note"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.tap()
        note.typeText(" since noon")
        app.buttons["Save"].tap()
        see("Someone else changed this report first")
        see("Gate is open now")
        see("since noon")
        XCTAssertEqual(server.notes(), ["Gate is open now"])  // nothing was overwritten while the person decides
        app.buttons["Use my text"].tap()
        see("Sent")
        XCTAssertTrue(server.notes()[0].contains("since noon"))
    }

    @MainActor func testRiskShowsNumbersInWordsAndMissingDataAsMissing() {
        open("risk")
        app.buttons["Strongest squares and source"].tap()
        see("Highest at this hour")
        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS 'High'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.tap()
        see("Square at")
        see("Where the wind came from")
        app.terminate()
        app.launchArguments += ["-hour", "5"]  // the made-up data has nothing for this hour
        app.launch()
        see("Strongest gust, no data")
    }

    @MainActor func testAFireShowsWhatEachAgencySaid() {
        app.launchArguments += ["-fires", "list"]
        open("fires")
        see("Size not reported")  // Canyon Fire: missing, not 0 acres
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Ridge Fire'")).firstMatch.tap()
        see("102 acres, Used")
        XCTAssertTrue(app.buttons["Growth, 3 flights"].waitForExistence(timeout: 10))
        find("100 acres, CAL FIRE incident list")
        find("Report time not given")
        for _ in 0..<4 where !app.buttons["Growth, 3 flights"].isHittable { app.swipeDown() }
        app.buttons["Growth, 3 flights"].tap()
        see("309 acres")
        app.buttons["Play"].tap()
        see("+1,871 acres")
        see("Between flights nobody measured")
    }

    @MainActor func testASavedPlaceSaysWhichWarningsCoverItAndIsKept() {
        open("now")
        see("Weather warnings, checked")
        app.navigationBars.buttons["Add a place"].tap()
        let name = app.textFields["place name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Home")
        app.buttons["Save"].tap()
        see("Red Flag Warning")
        see("Nearest confirmed fire: Canyon, 3 miles")
        see("Air Quality Alert, exact area not known")
        server.go(down: true)
        app.terminate()
        app.launch()
        see("Nearest confirmed fire: Canyon, 3 miles")
        find("Red Flag Warning, Until")
        find("1 dispatch call without a name or size")
    }

    @MainActor func testChecksSayWhichForecastDidBetterAndDrawBothMaps() {
        open("checks")
        see("The simple index did better on big fire days")
        app.buttons["Test day map"].tap()
        see("2 squares newly burning")
        app.buttons["January 8, 2025"].tap()
        app.buttons["January 22, 2025"].tap()
        see("1 square newly burning")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Town edge map"].tap()
        see("Town meets wild land")
        see("No data")  // one made-up square has none
    }

    @MainActor func testSpreadExplainsItsLimits() {
        open("spread")
        see("Nearly all runs agree")
        see("At least half agree")
        app.buttons["About this simulation"].tap()
        see("Buildings do not burn in this model")
        app.swipeUp()
        see("that spot is urban")
    }
}
