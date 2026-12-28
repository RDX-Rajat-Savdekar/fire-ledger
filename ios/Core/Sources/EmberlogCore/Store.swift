import Foundation

/// A report as the person should see it: the server's copy with their own unsent changes on top.
public struct FieldReport: Identifiable, Hashable, Sendable {
    public enum State: Hashable, Sendable {
        case sent
        case waiting(Action.Kind)
        /// Someone else changed the report first. `theirs` is what the server has.
        case conflict(theirs: ServerReport, mineDeletes: Bool)
        /// The server will not take it. The person decides what happens next.
        case problem(String)
    }
    public var id: UUID
    public var note: String
    public var status: ReportStatus
    public var place: Coordinate
    public var time: Date
    public var state: State

    public var needsDecision: Bool {
        switch state { case .conflict, .problem: true; default: false }
    }
}

public enum Choice: Sendable {
    case mine(note: String, status: ReportStatus)
    case theirs
    case delete
    case asNew(note: String, status: ReportStatus)
}

public enum StoreError: Error, LocalizedError {
    case unknownReport, decideFirst, alreadyDeleted
    public var errorDescription: String? {
        switch self {
        case .unknownReport: "This report is no longer on the phone."
        case .decideFirst: "Settle the open question on this report first."
        case .alreadyDeleted: "This report is waiting to be deleted."
        }
    }
}

public struct Document: Sendable {
    public var etag: String?
    public var body: Data
    public var savedAt: Date
}

/// Everything the phone remembers. An actor: its functions run one at a time, on no particular thread.
public actor Store {
    static let schema = """
    CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS item (kind TEXT, id TEXT, version INTEGER, body BLOB NOT NULL, PRIMARY KEY (kind, id));
    CREATE TABLE IF NOT EXISTS document (name TEXT PRIMARY KEY, etag TEXT, body BLOB NOT NULL, saved_at REAL NOT NULL);
    -- Every action a person took. Rows are kept after they are settled, so no text disappears.
    CREATE TABLE IF NOT EXISTS outbox (
        n            INTEGER PRIMARY KEY AUTOINCREMENT,
        op_id        TEXT NOT NULL UNIQUE,
        report_id    TEXT NOT NULL,
        type         TEXT NOT NULL,
        note         TEXT NOT NULL,      -- also kept for a delete, to show what is being deleted
        status       TEXT NOT NULL,
        lon          REAL NOT NULL,
        lat          REAL NOT NULL,
        device_time  INTEGER NOT NULL,   -- whole seconds since 1970, as sent
        base_version INTEGER,            -- NULL until the action before it has been accepted
        attempts     INTEGER NOT NULL DEFAULT 0,
        refusals     INTEGER NOT NULL DEFAULT 0,
        state        TEXT NOT NULL DEFAULT 'waiting',  -- then sent, conflict or problem; settled once a person decided
        reason       TEXT,
        current      BLOB);
    CREATE INDEX IF NOT EXISTS outbox_report ON outbox (report_id, n);
    """
    static let open = "state IN ('waiting', 'conflict', 'problem')"
    static let maxRefusals = 3

    private let db: Database
    private let now: @Sendable () -> Date

    public init(path: String, now: @escaping @Sendable () -> Date = { Date() }) throws {
        db = try Database(path: path)
        self.now = now
        try db.script(Self.schema)
    }

    // MARK: - what a person does, with or without signal

    @discardableResult
    public func create(note: String, status: ReportStatus = .open, at place: Coordinate) throws -> UUID {
        let id = UUID()
        try insert(.create, report: id, note: note, status: status, place: place, base: nil)
        return id
    }

    public func edit(_ id: UUID, note: String, status: ReportStatus) throws {
        try db.transaction {
            let last = try lastOpen(id)
            if last?.type == .delete { throw StoreError.alreadyDeleted }
            if let last, last.attempts == 0 {  // nobody has seen it yet, so change it instead of adding a second action
                try db.run("UPDATE outbox SET note = ?, status = ?, device_time = ? WHERE n = ?",
                           .text(note), .text(status.rawValue), .int(seconds()), .int(last.n))
                return
            }
            let (_, place, base) = try basis(id, last)
            try insert(.edit, report: id, note: note, status: status, place: place, base: base)
        }
    }

    public func delete(_ id: UUID) throws {
        try db.transaction {
            let last = try lastOpen(id)
            if last?.type == .delete { return }
            if let last, last.attempts == 0 {
                if last.type == .create {  // it never left the phone, so there is nothing to tell the server
                    try db.run("UPDATE outbox SET state = 'settled', reason = 'deleted before it was sent' WHERE n = ?", .int(last.n))
                } else {
                    try db.run("UPDATE outbox SET type = 'delete', device_time = ? WHERE n = ?", .int(seconds()), .int(last.n))
                }
                return
            }
            let (before, place, base) = try basis(id, last)
            try insert(.delete, report: id, note: before.note, status: before.status, place: place, base: base)
        }
    }

    /// Close every open action of a report and, unless their version is kept, start one new action from the choice.
    /// `seen` is the version that was on screen. Should an even newer one exist, the server reports a conflict again.
    public func resolve(_ id: UUID, seen: Int?, _ choice: Choice) throws {
        try db.transaction {
            guard let last = try openActions(id).last else { throw StoreError.unknownReport }
            try db.run("UPDATE outbox SET state = 'settled' WHERE report_id = ? AND \(Self.open)", .text(id.uuidString))
            switch choice {
            case .theirs: break
            case .asNew(let note, let status):
                try insert(.create, report: UUID(), note: note, status: status, place: last.place, base: nil)
            case .mine(let note, let status):
                guard let seen else { throw StoreError.unknownReport }
                try insert(.edit, report: id, note: note, status: status, place: last.place, base: seen)
            case .delete:
                guard let seen else { throw StoreError.unknownReport }
                try insert(.delete, report: id, note: last.note, status: last.status, place: last.place, base: seen)
            }
        }
    }

    // MARK: - what the screens show

    public func reports() throws -> [FieldReport] {
        var shown: [UUID: FieldReport] = [:]
        var server: [UUID: Report] = [:]
        for r in try items("report", Report.self) {
            guard case .point(let place) = r.geometry else { continue }
            server[r.id] = r
            shown[r.id] = FieldReport(id: r.id, note: r.note, status: r.status, place: place, time: r.deviceTime, state: .sent)
        }
        for (id, open) in Dictionary(grouping: try openActions(), by: \.report) {
            // The first open action says where things stand; the last one holds what the person wants now.
            let first = open[0], last = open[open.count - 1]
            let state: FieldReport.State
            switch first.state {
            case "conflict":
                // A pull may have brought something newer than the server's answer. Always show the newest.
                var theirs = first.current!
                if let r = server[id], r.version > theirs.version {
                    theirs = ServerReport(version: r.version, note: r.note, status: r.status, deleted: false, deviceId: r.deviceId)
                }
                state = .conflict(theirs: theirs, mineDeletes: last.type == .delete)
            case "problem": state = .problem(first.reason ?? "The server refused this change.")
            default: state = .waiting(first.type == .create && last.type == .edit ? .create : last.type)
            }
            shown[id] = FieldReport(id: id, note: last.note, status: last.status, place: last.place, time: last.time, state: state)
        }
        return shown.values.sorted { ($0.time, $0.id.uuidString) > ($1.time, $1.id.uuidString) }
    }

    public func fires() throws -> [Fire] { try items("fire", Fire.self) }

    public func document(_ name: String) throws -> Document? {
        try db.run("SELECT etag, body, saved_at FROM document WHERE name = ?", .text(name)).first.map {
            Document(etag: $0.text("etag"), body: $0.blob("body")!, savedAt: Date(timeIntervalSince1970: $0.double("saved_at")!))
        }
    }

    public func savedAt(_ name: String) throws -> Date? {
        try db.run("SELECT saved_at FROM document WHERE name = ?", .text(name)).first?.double("saved_at").map(Date.init(timeIntervalSince1970:))
    }

    /// Decoding a few megabytes happens here, away from the screen's thread.
    public func document<T: Decodable & Sendable>(_ name: String, as type: T.Type) throws -> T? {
        try document(name).map { try Wire.decode(type, $0.body) }
    }

    public func save(_ name: String, etag: String?, body: Data) throws {
        try db.run("INSERT OR REPLACE INTO document VALUES (?, ?, ?, ?)",
                   .text(name), etag.map { .text($0) } ?? .null, .blob(body), .double(now().timeIntervalSince1970))
    }

    // MARK: - places, only ever on this phone

    public func places() throws -> [SavedPlace] { try document("places", as: [SavedPlace].self) ?? [] }
    public func save(places: [SavedPlace]) throws { try save("places", etag: nil, body: Wire.encode(places)) }

    /// What the person has not been told yet, marked as told. When a situation ends it is forgotten, so its return is news again.
    public func untold(_ now: Now, at time: Date) throws -> [News] {
        let current = try places().flatMap { $0.news(now, at: time) }
        let told = Set(try document("told", as: [String].self) ?? [])
        try save("told", etag: nil, body: Wire.encode(current.map(\.key)))
        return current.filter { !told.contains($0.key) }
    }

    public func deviceId() throws -> String {
        if let known = try meta("device_id") { return known }
        let made = "phone-" + UUID().uuidString.prefix(8).lowercased()
        try setMeta("device_id", made)
        return made
    }

    public func lastSync() throws -> Date? {
        try meta("last_sync").flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
    }

    func syncFinished() throws { try setMeta("last_sync", String(now().timeIntervalSince1970)) }

    // MARK: - push

    /// The oldest open action of each report, if it can go now. Only one per report is ever under way: were two sent
    /// together and the first met a conflict, the second could carry the version number of the other person's change
    /// and overwrite it without anyone being told.
    func nextBatch(limit: Int = 50) throws -> [Action] {
        try db.transaction {
            let rows = try db.run("""
                SELECT * FROM outbox o WHERE state = 'waiting' AND (type = 'create' OR base_version IS NOT NULL)
                AND n = (SELECT min(n) FROM outbox WHERE report_id = o.report_id AND \(Self.open)) ORDER BY n LIMIT ?
                """, .int(limit)).map(Entry.init)
            for r in rows { try db.run("UPDATE outbox SET attempts = attempts + 1 WHERE n = ?", .int(r.n)) }
            return rows.map(\.action)
        }
    }

    /// Store the server's answers. Returns how many actions were settled, so the caller knows whether to go on.
    func record(_ answers: [Answer]) throws -> Int {
        try db.transaction {
            var settled = 0
            for a in answers {
                guard let op = a.opId, let row = try db.run("SELECT * FROM outbox WHERE op_id = ? AND state = 'waiting'",
                                                            .text(op.uuidString)).first else { continue }
                let e = Entry(row)
                switch a.result {
                case .applied:
                    guard let version = a.version else { continue }
                    try mark(e, "sent")
                    if e.type == .delete { try remove("report", e.report) } else { try keep(e, version, e.note, e.status, try deviceId(), e.time) }
                    // The change made meanwhile was based on this one.
                    try db.run("""
                        UPDATE outbox SET base_version = ? WHERE n =
                        (SELECT min(n) FROM outbox WHERE report_id = ? AND state = 'waiting' AND base_version IS NULL)
                        """, .int(version), .text(e.report.uuidString))
                case .conflict:
                    guard let theirs = a.current else { continue }
                    try mark(e, "conflict", current: try Wire.encode(theirs))
                    if theirs.deleted { try remove("report", e.report) } else {
                        try keep(e, theirs.version, theirs.note, theirs.status, theirs.deviceId, now())
                    }
                case .rejected:
                    try mark(e, "problem", reason: a.reason)
                case .retry:
                    // This phone sends in order, so the server should know the report. If it keeps saying no, its database
                    // was probably rebuilt: ask the person instead of trying for ever.
                    if e.refusals + 1 < Self.maxRefusals {
                        try db.run("UPDATE outbox SET refusals = refusals + 1, reason = ? WHERE n = ?",
                                   a.reason.map { .text($0) } ?? .null, .int(e.n))
                        continue
                    }
                    try mark(e, "problem", reason: "The server no longer has this report.")
                }
                settled += 1
            }
            return settled
        }
    }

    // MARK: - pull

    func cursor() throws -> String? { try meta("cursor") }

    /// Forget the bookmark only. The old rows stay on screen until the first new page replaces them, and the outbox is untouched.
    func startAgain() throws { try db.run("DELETE FROM meta WHERE key = 'cursor'") }

    /// Rows and bookmark are saved together. A crash between them would skip or repeat a page.
    func apply(_ page: Changes) throws {
        try db.transaction {
            if try cursor() == nil { try db.run("DELETE FROM item") }
            for f in page.fires { try put("fire", f.id, nil, f) }
            for r in page.reports { try put("report", r.id, r.version, r) }
            for r in page.removed { try remove(r.kind.rawValue, r.id) }
            try setMeta("cursor", page.cursor)
        }
    }

    // MARK: - details

    private struct Entry {
        var n: Int, report: UUID, type: Action.Kind, note: String, status: ReportStatus, place: Coordinate, time: Date
        var attempts: Int, refusals: Int, state: String, reason: String?, current: ServerReport?
        private var opId: UUID, base: Int?

        init(_ r: Database.Row) {
            n = r.int("n")!
            opId = UUID(uuidString: r.text("op_id")!)!
            report = UUID(uuidString: r.text("report_id")!)!
            type = Action.Kind(rawValue: r.text("type")!)!
            note = r.text("note")!
            status = ReportStatus(rawValue: r.text("status")!)!
            place = Coordinate(lon: r.double("lon")!, lat: r.double("lat")!)
            time = Date(timeIntervalSince1970: r.double("device_time")!)
            base = r.int("base_version")
            attempts = r.int("attempts")!
            refusals = r.int("refusals")!
            state = r.text("state")!
            reason = r.text("reason")
            current = r.blob("current").flatMap { try? Wire.decode(ServerReport.self, $0) }
        }

        /// Only the fields the server allows for this kind.
        var action: Action {
            Action(type: type, opId: opId, reportId: report, deviceTime: time, baseVersion: type == .create ? nil : base,
                   note: type == .delete ? nil : note, status: type == .delete ? nil : status,
                   lon: type == .create ? place.lon : nil, lat: type == .create ? place.lat : nil)
        }
    }

    private func seconds() -> Int { Int(now().timeIntervalSince1970) }

    private func openActions(_ report: UUID? = nil) throws -> [Entry] {
        let all = "SELECT * FROM outbox WHERE \(Self.open)"
        if let report { return try db.run(all + " AND report_id = ? ORDER BY n", .text(report.uuidString)).map(Entry.init) }
        return try db.run(all + " ORDER BY n").map(Entry.init)
    }

    private func lastOpen(_ id: UUID) throws -> Entry? {
        let open = try openActions(id)
        if open.contains(where: { $0.state != "waiting" }) { throw StoreError.decideFirst }
        return open.last
    }

    /// What a new action builds on: the action still under way (its version is not known yet), or the server's copy.
    private func basis(_ id: UUID, _ last: Entry?) throws -> ((note: String, status: ReportStatus), Coordinate, Int?) {
        if let last { return ((last.note, last.status), last.place, nil) }
        guard let r = try report(id), case .point(let place) = r.geometry else { throw StoreError.unknownReport }
        return ((r.note, r.status), place, r.version)
    }

    private func insert(_ type: Action.Kind, report: UUID, note: String, status: ReportStatus, place: Coordinate, base: Int?) throws {
        try db.run("""
            INSERT INTO outbox (op_id, report_id, type, note, status, lon, lat, device_time, base_version)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, .text(UUID().uuidString), .text(report.uuidString), .text(type.rawValue), .text(note), .text(status.rawValue),
            .double(place.lon), .double(place.lat), .int(seconds()), base.map { .int($0) } ?? .null)
    }

    private func mark(_ e: Entry, _ state: String, reason: String? = nil, current: Data? = nil) throws {
        try db.run("UPDATE outbox SET state = ?, reason = ?, current = ? WHERE n = ?", .text(state),
                   reason.map { .text($0) } ?? .null, current.map { .blob($0) } ?? .null, .int(e.n))
    }

    /// The server's copy as this phone now knows it, without waiting for the next pull.
    private func keep(_ e: Entry, _ version: Int, _ note: String, _ status: ReportStatus, _ device: String, _ time: Date) throws {
        try put("report", e.report, version, Report(id: e.report, version: version, note: note, status: status, deviceId: device,
            deviceTime: time, changedAt: now(), geometry: .point(e.place)))
    }

    private func report(_ id: UUID) throws -> Report? {
        try db.run("SELECT body FROM item WHERE kind = 'report' AND id = ?", .text(id.uuidString)).first
            .map { try Wire.decode(Report.self, $0.blob("body")!) }
    }

    private func items<T: Decodable>(_ kind: String, _ type: T.Type) throws -> [T] {
        try db.run("SELECT body FROM item WHERE kind = ?", .text(kind)).map { try Wire.decode(type, $0.blob("body")!) }
    }

    private func put(_ kind: String, _ id: UUID, _ version: Int?, _ value: some Encodable) throws {
        try db.run("INSERT OR REPLACE INTO item VALUES (?, ?, ?, ?)", .text(kind), .text(id.uuidString),
                   version.map { .int($0) } ?? .null, .blob(try Wire.encode(value)))
    }

    private func remove(_ kind: String, _ id: UUID) throws {
        try db.run("DELETE FROM item WHERE kind = ? AND id = ?", .text(kind), .text(id.uuidString))
    }

    private func meta(_ key: String) throws -> String? {
        try db.run("SELECT value FROM meta WHERE key = ?", .text(key)).first?.text("value")
    }

    private func setMeta(_ key: String, _ value: String) throws {
        try db.run("INSERT OR REPLACE INTO meta VALUES (?, ?)", .text(key), .text(value))
    }
}
