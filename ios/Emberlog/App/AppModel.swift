import EmberlogCore
import Foundation
import Network
import Observation

/// What the screens read. The truth is in `Store`; this is a copy of it on the main thread, renewed after every change.
@Observable
final class AppModel {
    private(set) var fires: [Fire] = []
    private(set) var reports: [FieldReport] = []
    private(set) var weather: WeatherGrid?
    private(set) var spread: SpreadRuns?
    private(set) var checks: Checks?
    private(set) var now: Now?
    private(set) var places: [SavedPlace] = []
    private(set) var loaded = false          // the phone's own storage has been read at least once
    private(set) var syncing = false
    private(set) var lastSync: Date?
    private(set) var syncError: String?
    private(set) var noAnswer = false        // the last try got no answer: treat the phone as offline
    private(set) var storageError: String?
    private(set) var deviceId = ""

    let server: URL
    private let store: Store
    private let engine: SyncEngine
    private var savedDuringSync = false
    private var failures = 0
    private var nextTry = Date.now            // set after every sync, whoever asked for it
    private var shownDocuments: [String: Date] = [:]

    /// `-serverURL` and `-storeName` can be given at launch, for tests and for a phone on another network.
    init() {
        let given = UserDefaults.standard
        server = given.string(forKey: "serverURL").flatMap(URL.init(string:)) ?? URL(string: "http://127.0.0.1:8010")!
        let name = given.string(forKey: "storeName") ?? "emberlog"
        let path = URL.applicationSupportDirectory.appending(path: "\(name).sqlite").path
        do {
            try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
            store = try Store(path: path)
        } catch {
            fatalError("Cannot open the phone's storage at \(path): \(error)")  // nothing in the app can work without it
        }
        let quick = URLSessionConfiguration.ephemeral  // the store is the cache; a second one would only confuse
        quick.timeoutIntervalForRequest = 15
        engine = SyncEngine(store: store, server: server, transport: URLSession(configuration: quick))
    }

    var waiting: [FieldReport] { reports.filter { if case .waiting = $0.state { true } else { false } } }
    var undecided: [FieldReport] { reports.filter(\.needsDecision) }

    // MARK: - staying up to date while the app is open

    func run() async {
        await refresh()
        async let network: Void = syncWhenNetworkReturns()
        nextTry = .now
        while !Task.isCancelled {
            if nextTry <= .now { await sync() }
            try? await Task.sleep(for: .seconds(1))
        }
        await network
    }

    private func syncWhenNetworkReturns() async {
        var before = true
        for await path in NWPathMonitor() {
            let now = path.status == .satisfied
            if now && !before { await sync() }
            before = now
        }
    }

    func sync() async {
        if syncing { savedDuringSync = true; return }
        syncing = true
        repeat {
            savedDuringSync = false
            do {
                try await engine.sync()
                (syncError, noAnswer) = (nil, false)
            } catch {
                syncError = error.localizedDescription
                if case SyncError.noAnswer = error { noAnswer = true } else { noAnswer = false }
            }
            await refresh()
            await tellNews()
        } while savedDuringSync && syncError == nil
        failures = syncError == nil ? 0 : failures + 1
        let pause = failures == 0 ? 60 : min(60, 5 << min(failures - 1, 4))  // 5, 10, 20, 40, then 60 seconds
        nextTry = .now + Double(pause)
        syncing = false
    }

    private func refresh() async {
        do {
            (fires, reports) = (try await store.fires(), try await store.reports())
            (lastSync, deviceId) = (try await store.lastSync(), try await store.deviceId())
            places = try await store.places()
            if let new = try await changed("now", Now.self) { now = new }
            if let new = try await changed("checks", Checks.self) { checks = new }  // small, so it does not wait for the weather
            if let new = try await changed("risk", RiskGrid.self) { weather = await Self.prepare(new) }
            if let new = try await changed("spread", SpreadRuns.self) { spread = new }
            storageError = nil
        } catch { storageError = error.localizedDescription }
        loaded = true
    }

    /// Reading the weather takes a moment, so do it only when the stored copy is a new one.
    private func changed<T: Decodable & Sendable>(_ name: String, _ type: T.Type) async throws -> T? {
        guard let saved = try await store.savedAt(name), saved != shownDocuments[name] else { return nil }
        let value = try await store.document(name, as: type)
        shownDocuments[name] = saved
        return value
    }

    @concurrent private static func prepare(_ grid: RiskGrid) async -> WeatherGrid { WeatherGrid(grid) }

    // MARK: - places

    func save(places new: [SavedPlace]) async {
        do { try await store.save(places: new); places = new } catch { storageError = error.localizedDescription }
        await tellNews()
    }

    private func tellNews() async {
        guard let now, let news = try? await store.untold(now, at: .now) else { return }
        await Notify.shared.send(news)
    }

    func townEdge(at p: Coordinate) -> String? {
        guard let weather, let checks, checks.fits(weather), let i = weather.square(at: p), let kind = checks.townEdge[i] else { return nil }
        return ["Wild land", "Town meets wild land", "Town", "Little that burns"][kind]
    }

    // MARK: - reports

    func create(note: String, status: ReportStatus, at place: Coordinate) async throws {
        try await store.create(note: note, status: status, at: place)
        await saved()
    }

    func edit(_ id: UUID, note: String, status: ReportStatus) async throws {
        try await store.edit(id, note: note, status: status)
        await saved()
    }

    func delete(_ id: UUID) async throws {
        try await store.delete(id)
        await saved()
    }

    func resolve(_ id: UUID, seen: Int?, _ choice: Choice) async throws {
        try await store.resolve(id, seen: seen, choice)
        await saved()
    }

    /// Show the change at once; sending it must never keep the person waiting.
    private func saved() async {
        await refresh()
        Task { await sync() }
    }

    // MARK: - one fire

    func savedDetail(_ fire: UUID) async -> (FireDetail, Date)? {
        let name = "fire/\(fire.uuidString)"
        guard let body = try? await store.document(name, as: FireDetail.self), let at = try? await store.savedAt(name) else { return nil }
        return (body, at)
    }

    func downloadDetail(_ fire: UUID) async throws { try await engine.detail(fire) }

    /// The flights over one fire: the newest list if there is signal, else the saved one.
    func flights(_ fire: UUID) async -> [FlightOutline] {
        try? await engine.outlines(fire)
        return (try? await store.document("outlines/\(fire.uuidString)", as: FlightOutlines.self))?.outlines ?? []
    }
}
