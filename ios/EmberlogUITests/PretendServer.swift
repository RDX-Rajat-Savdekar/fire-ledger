import Foundation
import Network

/// A web server inside the test, on this computer only. The app reaches it over real HTTP and does not know it is a test.
final class PretendServer: @unchecked Sendable {  // every property is touched only on `queue`
    private let queue = DispatchQueue(label: "server")
    private var listener: NWListener!
    private var reports: [String: [String: Any]] = [:]
    private var down = false
    private(set) var port: UInt16 = 0

    init() throws {
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: options)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [unowned self] c in c.start(queue: queue); read(c, Data()) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let p = listener.port else { throw URLError(.cannotConnectToHost) }
        port = p.rawValue
        let page = try fixture("changes")
        for r in page["reports"] as! [[String: Any]] { reports[(r["id"] as! String).lowercased()] = r }
    }

    deinit { listener.cancel() }

    func go(down: Bool) { queue.sync { self.down = down } }
    func notes() -> [String] { queue.sync { reports.values.compactMap { $0["note"] as? String }.sorted() } }

    /// Someone else edits every report on their own phone.
    func otherPersonWrites(_ note: String) {
        queue.sync { for id in reports.keys { reports[id]!["note"] = note; reports[id]!["version"] = reports[id]!["version"] as! Int + 1 } }
    }

    private func fixture(_ name: String) throws -> [String: Any] {
        let url = Bundle(for: PretendServer.self).url(forResource: name, withExtension: "json", subdirectory: "Fixtures")!
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    private func read(_ c: NWConnection, _ before: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, _ in
            guard let self else { return }
            let all = before + (data ?? Data())
            guard !down, let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                if down || done { c.cancel() } else { read(c, all) }
                return
            }
            let head = String(decoding: all[..<end.lowerBound], as: UTF8.self), body = all[end.upperBound...]
            let length = head.lowercased().split(separator: "\r\n").first { $0.hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            if body.count < length { read(c, all); return }
            let (code, answer) = (try? reply(String(head.split(separator: " ")[1]), Data(body))) ?? (500, [:])
            let out = try! JSONSerialization.data(withJSONObject: answer)
            let top = "HTTP/1.1 \(code) X\r\nContent-Type: application/json\r\nContent-Length: \(out.count)\r\nConnection: close\r\n\r\n"
            c.send(content: Data(top.utf8) + out, completion: .contentProcessed { _ in c.cancel() })
        }
    }

    private func reply(_ path: String, _ body: Data) throws -> (Int, [String: Any]) {
        if path.hasPrefix("/v1/changes") {
            var page = try fixture("changes")
            page["reports"] = Array(reports.values)
            return (200, page)
        }
        if ["/v1/now", "/v1/risk", "/v1/spread", "/v1/checks"].contains(path) { return (200, try fixture(String(path.dropFirst(4)))) }
        if path.hasSuffix("/outlines") { return (200, try fixture("outlines")) }
        if path.hasPrefix("/v1/fires/") { return (200, try fixture("fire")) }
        guard path == "/v1/ops" else { return (404, ["detail": "no such page"]) }
        let push = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        return (200, ["results": (push["ops"] as! [[String: Any]]).map(decide)])
    }

    private func decide(_ op: [String: Any]) -> [String: Any] {
        let id = (op["report_id"] as! String).lowercased(), answer = ["op_id": op["op_id"]!, "report_id": id]
        let version = reports[id]?["version"] as? Int ?? 0
        if op["type"] as! String != "create", op["base_version"] as! Int != version {
            let r = reports[id]!
            return answer.merging(["result": "conflict", "current": ["version": version, "note": r["note"]!, "status": r["status"]!, "deleted": false, "device_id": "phone-other"]]) { $1 }
        }
        if op["type"] as! String == "delete" { reports[id] = nil } else {
            var r = reports[id] ?? ["id": id, "device_id": "me", "geometry": ["type": "Point", "coordinates": [op["lon"], op["lat"]]]]
            for (k, v) in ["version": version + 1, "note": op["note"]!, "status": op["status"]!, "device_time": op["device_time"]!, "changed_at": op["device_time"]!] { r[k] = v }
            reports[id] = r
        }
        return answer.merging(["result": "applied", "version": version + 1]) { $1 }
    }
}
