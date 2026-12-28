import Foundation

/// Sends one request. The app uses URLSession; tests use a pretend server.
public protocol Transport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

extension URLSession: Transport {
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

public enum SyncError: Error, LocalizedError, Equatable {
    case noAnswer(String)  // the server may or may not have done the work, so everything unsent is sent again
    case refused(Int)
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .noAnswer: "The server did not answer."
        case .refused(404): "The server does not have this yet."
        case .refused(let code): "The server answered with error \(code)."
        case .unreadable: "The server's answer could not be read. The app may need an update."
        }
    }
}

/// Talks to the one server. Order of a sync: send what is waiting, fetch what changed, refresh the four documents.
public actor SyncEngine {
    public static let losAngelesCounty = "-119,32.7,-117.6,34.9"  // west, south, east, north; includes Catalina

    private let store: Store
    private let server: URL
    private let transport: Transport
    private var running: Task<Void, Error>?

    public init(store: Store, server: URL, transport: Transport) {
        (self.store, self.server, self.transport) = (store, server, transport)
    }

    /// Two callers at once share one sync.
    public func sync() async throws {
        if let running { return try await running.value }
        let task = Task { try await push(); try await pull(); try await documents(); try await store.syncFinished() }
        running = task
        defer { running = nil }
        try await task.value
    }

    private func push() async throws {
        while true {
            let actions = try await store.nextBatch()
            if actions.isEmpty { return }
            var request = URLRequest(url: server.appending(path: "v1/ops"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try Wire.encode(Push(deviceId: try await store.deviceId(), ops: actions))
            let (body, code) = try await call(request)
            guard code == 200 else { throw SyncError.refused(code) }
            let settled = try await store.record(try read(PushResult.self, body).results)
            if settled == 0 { return }  // only "try later" answers: wait for the next sync
        }
    }

    private func pull() async throws {
        var again = 0
        while true {
            var query = [URLQueryItem(name: "bbox", value: Self.losAngelesCounty)]
            if let cursor = try await store.cursor() { query.append(.init(name: "cursor", value: cursor)) }
            let (body, code) = try await call(URLRequest(url: server.appending(path: "v1/changes").appending(queryItems: query)))
            if code == 410, again == 0 {
                again += 1
                try await store.startAgain()
                continue
            }
            guard code == 200 else { throw SyncError.refused(code) }
            let page = try read(Changes.self, body)
            try await store.apply(page)
            if !page.more { return }
        }
    }

    private func documents() async throws {
        for name in ["now", "risk", "spread", "checks"] {
            do { try await refresh(name) } catch SyncError.refused(404) {}  // not imported yet; the screen says so
        }
    }

    /// Download a document unless the phone already has this version.
    private func refresh(_ name: String) async throws {
        var request = URLRequest(url: server.appending(path: "v1/\(name)"))
        if let etag = try await store.document(name)?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (body, code, etag) = try await exchange(request)
        if code == 304 { return }
        guard code == 200 else { throw SyncError.refused(code) }
        switch name {  // never keep a broken one
        case "now": _ = try read(Now.self, body)
        case "risk": _ = try read(RiskGrid.self, body)
        case "spread": _ = try read(SpreadRuns.self, body)
        default: _ = try read(Checks.self, body)
        }
        try await store.save(name, etag: etag, body: body)
    }

    /// Every agency's value for one fire. The last answer is kept, for reading without signal.
    public func detail(_ fire: UUID) async throws {
        let (body, code) = try await call(URLRequest(url: server.appending(path: "v1/fires/\(fire.uuidString.lowercased())")))
        guard code == 200 else { throw SyncError.refused(code) }
        _ = try read(FireDetail.self, body)
        try await store.save("fire/\(fire.uuidString)", etag: nil, body: body)
    }

    /// How one fire grew, flight by flight. Kept like `detail`.
    public func outlines(_ fire: UUID) async throws {
        let (body, code) = try await call(URLRequest(url: server.appending(path: "v1/fires/\(fire.uuidString.lowercased())/outlines")))
        guard code == 200 else { throw SyncError.refused(code) }
        _ = try read(FlightOutlines.self, body)
        try await store.save("outlines/\(fire.uuidString)", etag: nil, body: body)
    }

    private func call(_ request: URLRequest) async throws -> (Data, Int) {
        let (body, code, _) = try await exchange(request)
        return (body, code)
    }

    private func exchange(_ request: URLRequest) async throws -> (Data, Int, String?) {
        let body: Data, http: HTTPURLResponse
        do { (body, http) = try await transport.send(request) } catch { throw SyncError.noAnswer(error.localizedDescription) }
        if http.statusCode >= 500 { throw SyncError.noAnswer("error \(http.statusCode)") }
        return (body, http.statusCode, http.value(forHTTPHeaderField: "ETag"))
    }

    private func read<T: Decodable>(_ type: T.Type, _ body: Data) throws -> T {
        do { return try Wire.decode(type, body) } catch { throw SyncError.unreadable(String(describing: error)) }
    }
}
