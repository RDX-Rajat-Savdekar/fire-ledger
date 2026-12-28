import Foundation
import Synchronization
import Testing
@testable import EmberlogCore

/// A pretend server with the same rules as the real one for reports. It can lose requests and answers.
final class PretendServer: Transport {
    struct Kept { var version: Int, note: String, status: ReportStatus, deleted = false, device: String, place: Coordinate }
    enum Fault { case none, down, loseAnswer }
    struct State {
        var reports: [UUID: Kept] = [:]
        var answered: [UUID: (Action, Answer)] = [:]
        var fault = Fault.none
        var epoch = 1
        var pushed: [[Action]] = []
        var sawEtag: [String?] = []
        var refuseAll = false
        var beforePush: (@Sendable () async throws -> Void)?
    }
    let state = Mutex(State())

    func set(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
    func note(_ id: UUID) -> String? { state.withLock { $0.reports[id].flatMap { $0.deleted ? nil : $0.note } } }

    /// Someone else changes a report on their own phone.
    func other(_ id: UUID, _ note: String?) {
        set { $0.reports[id]!.version += 1; $0.reports[id]!.device = "phone-other"
            if let note { $0.reports[id]!.note = note } else { $0.reports[id]!.deleted = true } }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.url!.path == "/v1/ops", let hook = state.withLock({ $0.beforePush }) { set { $0.beforePush = nil }; try await hook() }
        let (code, body, etag): (Int, Data, String?) = try state.withLock { s in
            if s.fault == .down { throw URLError(.cannotConnectToHost) }
            switch request.url!.path {
            case "/v1/ops":
                let push = try Wire.decode(Push.self, request.httpBody!)
                s.pushed.append(push.ops)
                let answers = push.ops.map { Self.decide(&s, $0, push.deviceId) }
                if s.fault == .loseAnswer { throw URLError(.networkConnectionLost) }
                return (200, try Wire.encode(PushResult(results: answers)), nil)
            case "/v1/changes":
                let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "cursor" }?.value
                if let cursor, cursor != "epoch-\(s.epoch)" { return (410, Data(#"{"detail":"start again"}"#.utf8), nil) }
                var page = try Wire.decode(Changes.self, fixture("changes"))
                page.cursor = "epoch-\(s.epoch)"
                page.reports = s.reports.filter { !$0.value.deleted }.map { id, r in
                    Report(id: id, version: r.version, note: r.note, status: r.status, deviceId: r.device, deviceTime: Date(timeIntervalSince1970: 0),
                           changedAt: Date(timeIntervalSince1970: 0), geometry: .point(r.place)) }
                if cursor != nil { page.removed = s.reports.filter { $0.value.deleted }.map { Removed(kind: .report, id: $0.key) } }
                return (200, try Wire.encode(page), nil)
            case "/v1/now", "/v1/risk", "/v1/spread", "/v1/checks":
                let known = request.value(forHTTPHeaderField: "If-None-Match")
                s.sawEtag.append(known)
                return known == "\"v1\"" ? (304, Data(), known) : (200, try fixture(request.url!.lastPathComponent), "\"v1\"")
            default: return (404, Data(), nil)
            }
        }
        let headers = etag.map { ["ETag": $0] }
        return (body, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!)
    }

    private static func decide(_ s: inout State, _ a: Action, _ device: String) -> Answer {
        if let (before, answer) = s.answered[a.opId] {
            return before == a ? answer : Answer(opId: a.opId, result: .rejected, reason: "this op_id was used for something else")
        }
        if s.refuseAll { return Answer(opId: a.opId, result: .rejected, reason: "not allowed") }
        var answer = Answer(opId: a.opId, result: .applied, version: 1)
        if a.type == .create {
            s.reports[a.reportId] = Kept(version: 1, note: a.note!, status: a.status!, device: device, place: Coordinate(lon: a.lon!, lat: a.lat!))
        } else {
            guard var r = s.reports[a.reportId], a.baseVersion! <= r.version else { return Answer(opId: a.opId, result: .retry, reason: "not arrived") }
            if r.deleted || a.baseVersion! < r.version {
                answer = Answer(opId: a.opId, result: .conflict, current: ServerReport(version: r.version, note: r.note, status: r.status,
                                                                                    deleted: r.deleted, deviceId: r.device))
            } else {
                r.version += 1
                if a.type == .delete { r.deleted = true } else { (r.note, r.status) = (a.note!, a.status!) }
                s.reports[a.reportId] = r
                answer.version = r.version
            }
        }
        s.answered[a.opId] = (a, answer)
        return answer
    }
}

struct SyncTests {
    let server = PretendServer()
    let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".sqlite").path
    let store: Store
    let engine: SyncEngine
    let here = Coordinate(lon: -118.5, lat: 34.1)

    init() throws {
        store = try Store(path: path)
        engine = SyncEngine(store: store, server: URL(string: "http://test")!, transport: server)
    }

    private func only() async throws -> FieldReport { let all = try await store.reports(); #expect(all.count == 1); return all[0] }

    /// A report the server already has.
    private func sent(_ note: String = "one") async throws -> UUID {
        let id = try await store.create(note: note, at: here)
        try await engine.sync()
        #expect(try await only().state == .sent)
        return id
    }

    @Test func aReportMadeOfflineIsSentLater() async throws {
        server.set { $0.fault = .down }
        let id = try await store.create(note: "smoke", at: here)
        await #expect(throws: SyncError.self) { try await engine.sync() }
        #expect(try await only().state == .waiting(.create))
        server.set { $0.fault = .none }
        try await engine.sync()
        #expect(try await only().state == .sent)
        #expect(server.note(id) == "smoke")
        #expect(try await store.lastSync() != nil)
    }

    @Test func reportsSurviveClosingTheApp() async throws {
        let id = try await store.create(note: "smoke", at: here)
        let reopened = try Store(path: path)
        #expect(try await reopened.reports().map(\.id) == [id])
        #expect(try await reopened.deviceId() == store.deviceId())
    }

    @Test func aLostAnswerIsSentAgainAndStoredOnce() async throws {
        server.set { $0.fault = .loseAnswer }
        let id = try await store.create(note: "smoke", at: here)
        await #expect(throws: SyncError.self) { try await engine.sync() }
        #expect(server.note(id) == "smoke")  // the server has it, the phone cannot know
        #expect(try await only().state == .waiting(.create))
        try await store.edit(id, note: "thicker smoke", status: .open)  // must not alter the action already sent
        server.set { $0.fault = .none }
        try await engine.sync()
        #expect(try await only().state == .sent)
        #expect(server.note(id) == "thicker smoke")
        let first = server.state.withLock { ($0.pushed[0][0], $0.pushed[1][0]) }
        #expect(first.0 == first.1)  // word for word the same
    }

    @Test func changesBeforeSendingBecomeOneAction() async throws {
        let id = try await store.create(note: "a", at: here)
        try await store.edit(id, note: "b", status: .open)
        try await store.edit(id, note: "c", status: .closed)
        let gone = try await store.create(note: "mistake", at: here)
        try await store.delete(gone)
        try await engine.sync()
        #expect(server.state.withLock { $0.pushed.joined().map(\.note) } == ["c"])
        #expect(server.state.withLock { $0.reports[gone] } == nil)
    }

    @Test func deleteReachesTheServer() async throws {
        let id = try await sent()
        try await store.edit(id, note: "two", status: .open)
        try await store.delete(id)
        #expect(try await only().state == .waiting(.delete))
        try await engine.sync()
        #expect(server.note(id) == nil)
        #expect(try await store.reports().isEmpty)
    }

    @Test func aConflictShowsBothTextsAndWaitsForAPerson() async throws {
        let id = try await sent()
        server.other(id, "theirs")
        try await store.edit(id, note: "mine", status: .open)
        try await engine.sync()
        let r = try await only()
        guard case .conflict(let theirs, false) = r.state else { Issue.record("\(r.state)"); return }
        #expect((r.note, theirs.note) == ("mine", "theirs"))
        #expect(server.note(id) == "theirs")
        await #expect(throws: StoreError.decideFirst) { try await store.edit(id, note: "again", status: .open) }

        try await store.resolve(id, seen: theirs.version, .mine(note: "mine and theirs", status: .open))
        try await engine.sync()
        #expect(server.note(id) == "mine and theirs")
        #expect(try await only().state == .sent)
    }

    @Test func keepingTheirsSendsNothing() async throws {
        let id = try await sent()
        server.other(id, "theirs")
        try await store.edit(id, note: "mine", status: .open)
        try await engine.sync()
        try await store.resolve(id, seen: 2, .theirs)
        #expect(try await only().note == "theirs")
        try await engine.sync()
        #expect(server.note(id) == "theirs")
    }

    @Test func aThirdChangeDuringTheDecisionIsAConflictAgain() async throws {
        let id = try await sent()
        server.other(id, "theirs")
        try await store.edit(id, note: "mine", status: .open)
        try await engine.sync()
        server.other(id, "even newer")
        try await engine.sync()
        guard case .conflict(let theirs, _) = try await only().state else { Issue.record("no conflict"); return }
        #expect(theirs.note == "even newer")  // the pull is newer than the answer
        server.other(id, "newest")
        try await store.resolve(id, seen: theirs.version, .mine(note: "mine", status: .open))
        try await engine.sync()
        #expect(server.note(id) == "newest")
        #expect(try await only().needsDecision)
    }

    /// The trap: edit A meets a conflict at version 2, and edit B, built on A, also says "version 2".
    @Test func aSecondEditNeverSlipsPastAConflict() async throws {
        let id = try await sent()
        try await store.edit(id, note: "first", status: .open)
        // While the first edit is on its way, someone else wins and this person types again.
        server.set { [store, server] in $0.beforePush = { server.other(id, "theirs"); try await store.edit(id, note: "second", status: .open) } }
        try await engine.sync()
        #expect(server.note(id) == "theirs")
        let r = try await only()
        #expect(r.note == "second" && r.needsDecision)
        try await engine.sync()
        #expect(server.note(id) == "theirs")
    }

    @Test func editingWhatSomeoneDeletedCanBecomeANewReport() async throws {
        let id = try await sent()
        server.other(id, nil)
        try await store.edit(id, note: "still burning", status: .open)
        try await engine.sync()
        guard case .conflict(let theirs, _) = try await only().state else { Issue.record("no conflict"); return }
        #expect(theirs.deleted)
        try await store.resolve(id, seen: nil, .asNew(note: "still burning", status: .open))
        try await engine.sync()
        let r = try await only()
        #expect(r.id != id && r.state == .sent && server.note(r.id) == "still burning")
    }

    @Test func startAgainKeepsUnsentReports() async throws {
        _ = try await sent()
        server.set { $0.epoch = 2; $0.reports = [:] }
        let made = try await store.create(note: "new", at: here)
        try await engine.sync()
        #expect(server.note(made) == "new")
        #expect(try await store.fires().count == 2)
        #expect(try await store.reports().map(\.id) == [made])  // the rebuilt server never had the old one
    }

    @Test func anEditForAReportTheServerLostAsksThePerson() async throws {
        let id = try await sent()
        try await store.edit(id, note: "two", status: .open)
        server.set { $0.epoch = 2; $0.reports = [:] }
        try await engine.sync()
        #expect(try await only().state == .waiting(.edit))  // the text is still there
        for _ in 1..<Store.maxRefusals { try await engine.sync() }
        #expect(try await only().needsDecision)
        #expect(try await only().note == "two")
    }

    @Test func aRefusedActionDoesNotBlockTheNext() async throws {
        server.set { $0.refuseAll = true }
        _ = try await store.create(note: "a", at: here)
        try await engine.sync()
        #expect(try await only().state == .problem("not allowed"))
        server.set { $0.refuseAll = false }
        let good = try await store.create(note: "b", at: here)
        try await engine.sync()
        #expect(server.note(good) == "b")
    }

    @Test func documentsAreDownloadedOnce() async throws {
        try await engine.sync()
        try await engine.sync()
        #expect(server.state.withLock { $0.sawEtag } == [nil, nil, nil, nil] + Array(repeating: "\"v1\"", count: 4))
        #expect(try await store.document("risk", as: RiskGrid.self)?.cellIds.count == 144)
    }
}
