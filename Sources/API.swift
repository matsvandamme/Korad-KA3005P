// Local JSON API so scripts (ka3005p.py, the MCP server) can drive the supply
// while the app owns the serial port. Bound to 127.0.0.1 only.
//
// This API can energize the outputs, so it refuses anything a web page could send:
// requests carrying an Origin header (browser CSRF), a Host other than
// 127.0.0.1/localhost (DNS rebinding), and POSTs that aren't application/json.

import Foundation
import Network

final class APIServer {
    /// A test copy (KA3005P_DEMO=1) gets its own port, so it can run beside the installed app.
    static let port: UInt16 = UInt16(ProcessInfo.processInfo.environment["KA3005P_API_PORT"] ?? "") ?? (Prefs.testCopy ? 53999 : 53005)

    private let model: PSUModel
    private let queue = DispatchQueue(label: "ka3005p.api")
    private var listener: NWListener?

    init(model: PSUModel) { self.model = model }

    func start() {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] state in
                let text: String?
                switch state {
                case .ready: text = "http://127.0.0.1:\(Self.port)"
                case let .failed(e): text = "Not running: \(e.localizedDescription)"
                default: text = nil
                }
                if let text { DispatchQueue.main.async { self?.model.apiStatus = text } }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            model.apiStatus = "Not running: \(error.localizedDescription)"
        }
    }

    // MARK: HTTP

    private struct Request {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let body: Data
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        receive(c, Data())
    }

    private func receive(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let req = Self.parse(buf) {
                self.handle(req, c)
            } else if complete || error != nil || buf.count > 1 << 20 {
                c.cancel()
            } else {
                self.receive(c, buf)
            }
        }
    }

    /// Returns nil until the headers and the full Content-Length body have arrived.
    private static func parse(_ buf: Data) -> Request? {
        guard let sep = buf.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: buf[..<sep.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = buf[sep.upperBound...]
        guard body.count >= length else { return nil }
        let target = String(first[1])
        let parts = target.split(separator: "?", maxSplits: 1)
        var query: [String: String] = [:]
        if parts.count == 2 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
                query[kv[0]] = kv.count > 1 ? kv[1] : ""
            }
        }
        return Request(method: String(first[0]), path: String(parts.first ?? ""), query: query,
                       headers: headers, body: Data(body.prefix(length)))
    }

    private func send(_ c: NWConnection, _ status: Int, _ obj: Any) {
        let body = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        let reasons = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found",
                       405: "Method Not Allowed", 409: "Conflict", 415: "Unsupported Media Type", 503: "Service Unavailable"]
        let head = "HTTP/1.1 \(status) \(reasons[status] ?? "Error")\r\nContent-Type: application/json\r\n" +
            "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
    }

    private func handle(_ req: Request, _ c: NWConnection) {
        if req.headers["origin"] != nil {
            return send(c, 403, ["error": "Browser requests are not allowed"])
        }
        let host = (req.headers["host"] ?? "").split(separator: ":").first.map(String.init) ?? ""
        guard host == "127.0.0.1" || host == "localhost" else {
            return send(c, 403, ["error": "Bad Host header"])
        }
        var json: [String: Any] = [:]
        if req.method == "POST" {
            guard (req.headers["content-type"] ?? "").hasPrefix("application/json") else {
                return send(c, 415, ["error": "POST bodies must be application/json"])
            }
            if !req.body.isEmpty {
                guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
                    return send(c, 400, ["error": "Body must be a JSON object"])
                }
                json = obj
            }
        }
        DispatchQueue.main.async {
            self.route(req, json) { status, obj in self.send(c, status, obj) }
        }
    }

    // MARK: Routes (main thread)

    private func route(_ req: Request, _ json: [String: Any], reply: @escaping (Int, Any) -> Void) {
        let m = model
        let respond: PSUModel.Done = { err in
            if let err { reply(409, ["error": err]) } else { reply(200, m.statusDict()) }
        }
        func bad(_ msg: String) { reply(400, ["error": msg]) }

        switch (req.method, req.path) {
        case ("GET", "/status"):
            reply(200, m.statusDict())
        case ("GET", "/history"):
            let seconds = Double(req.query["seconds"] ?? "") ?? 60
            let samples = m.history(seconds: seconds).map { [$0.time, $0.v, $0.i] }
            reply(200, ["columns": ["unix_time", "volts", "amps"], "samples": samples])
        case ("POST", "/debug/input") where Prefs.testCopy:
            reply(200, DebugInput.handle(json))
        case ("GET", "/stats"):
            // From every reading in the window, not the thinned /history samples.
            let seconds = Double(req.query["seconds"] ?? "") ?? 60
            let now = Date().timeIntervalSince1970
            guard let s = m.store.stats(from: now - seconds, to: nil) else {
                reply(409, ["error": "No readings in the last \(Fmt.field(seconds, maxDecimals: 1)) s"])
                return
            }
            func quantity(_ q: QuantityStats) -> [String: Any] { ["min": q.min, "max": q.max, "mean": q.mean, "rms": q.rms] }
            reply(200, ["from": s.start, "to": s.end, "duration_s": s.duration, "samples": s.count, "gaps": s.gaps,
                        "volts": quantity(s.volts), "amps": quantity(s.amps), "watts": quantity(s.watts),
                        "mah": s.ampHours * 1000, "wh": s.wattHours, "joules": s.wattHours * 3600])
        case ("POST", "/set"):
            let volts = json["volts"] as? Double, amps = json["amps"] as? Double
            if volts == nil && amps == nil { return bad("Give volts and/or amps") }
            m.apply(volts: volts, amps: amps, done: respond)
        case ("POST", "/output"):
            guard let on = json["on"] as? Bool else { return bad("Give on: true/false") }
            // Soft start applies by default; an off from a script is meant now, so soft end is opt-in.
            m.setOutput(on, soft: json["soft"] as? Bool ?? on, done: respond)
        case ("POST", "/protection"):
            let ovp = json["ovp"] as? Bool, ocp = json["ocp"] as? Bool
            if ovp == nil && ocp == nil { return bad("Give ovp and/or ocp") }
            m.setProtection(ovp: ovp, ocp: ocp, done: respond)
        case ("POST", "/recall"):
            guard let slot = json["slot"] as? Int else { return bad("Give slot: 1-5") }
            m.recall(slot, done: respond)
        case ("POST", "/save"):
            guard let slot = json["slot"] as? Int else { return bad("Give slot: 1-5") }
            m.save(slot, done: respond)
        case ("POST", "/sequence/stop"):
            m.stopSequence(turnOff: json["output_off"] as? Bool ?? true)
            reply(200, m.statusDict())
        case ("POST", "/sequence/run"):
            // Replaces the app's sequence (it shows in the Sequence panel) and starts it.
            guard let raw = json["steps"] as? [[String: Any]], !raw.isEmpty, raw.count <= 1000 else {
                return bad("Give steps: [{volts, amps, seconds, output}], 1-1000 of them")
            }
            var steps: [Step] = []
            for (k, r) in raw.enumerated() {
                guard let v = r["volts"] as? Double, let a = r["amps"] as? Double, let s = r["seconds"] as? Double, s > 0 else {
                    return bad("Step \(k + 1) needs volts, amps and seconds > 0")
                }
                steps.append(Step(volts: v, amps: a, seconds: s, output: r["output"] as? Bool ?? true))
            }
            guard !m.seqRunning, !m.chargeActive else { return reply(409, ["error": "A sequence or charge is already running"]) }
            m.steps = steps
            m.seqLoop = json["loop"] as? Bool ?? false
            m.seqOffAtEnd = json["output_off_at_end"] as? Bool ?? true
            if let err = m.startSequence() { reply(409, ["error": err]) } else { reply(200, m.statusDict()) }
        case ("GET", "/memories"):
            reply(200, m.memoriesDict())
        case ("POST", "/memories/read"):
            m.readMemories { err in
                if let err { reply(409, ["error": err]) } else { reply(200, m.memoriesDict()) }
            }
        case ("POST", "/memory"):
            guard let slot = json["slot"] as? Int, let v = json["volts"] as? Double, let a = json["amps"] as? Double else {
                return bad("Give slot (1-5), volts and amps")
            }
            m.writeMemory(slot, volts: v, amps: a) { err in
                if let err { reply(409, ["error": err]) } else { reply(200, m.memoriesDict()) }
            }
        case ("POST", "/charge/start"):
            // Everything explicit: a charger guessing chemistry or current is how cells get hurt.
            guard let chem = (json["chemistry"] as? String).flatMap(Chemistry.init(rawValue:)),
                  let cells = json["cells"] as? Int, let amps = json["amps"] as? Double,
                  let end = json["end_amps"] as? Double, let hours = json["max_hours"] as? Double else {
                return bad("Give chemistry (li-ion, lifepo4, lead-acid), cells, amps, end_amps and max_hours")
            }
            let s = ChargeSettings(chemistry: chem, cells: cells, amps: amps, endAmps: end, maxHours: hours,
                                   float: json["float"] as? Bool ?? false, storage: json["storage"] as? Bool ?? false)
            m.startCharge(s, done: respond)
        case ("POST", "/charge/stop"):
            m.stopCharge(done: respond)
        case (_, "/status"), (_, "/history"), (_, "/stats"), (_, "/set"), (_, "/output"), (_, "/protection"),
             (_, "/recall"), (_, "/save"), (_, "/sequence/stop"), (_, "/sequence/run"),
             (_, "/memories"), (_, "/memories/read"), (_, "/memory"), (_, "/charge/start"), (_, "/charge/stop"):
            reply(405, ["error": "Wrong method for \(req.path)"])
        default:
            reply(404, ["error": "Unknown endpoint \(req.path)"])
        }
    }
}
