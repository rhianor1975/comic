import Foundation
import Network

struct Request {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]
    var body: Data
}

struct Response {
    var status = 200
    var type = "application/json"
    var body = Data()
    var cache = false
    var cookie: String?

    static func json(_ v: Any) -> Response {
        Response(body: (try? JSONSerialization.data(withJSONObject: v)) ?? Data("null".utf8))
    }
    static func error(_ code: Int, _ message: String) -> Response {
        var r = json(["error": message]); r.status = code; return r
    }
}

/// Just enough HTTP/1.1 for a browser: GET and small POSTs, connections kept open.
final class HTTPServer {
    private let listener: NWListener
    private let handler: (Request) -> Response
    private let lan: Bool
    private let queue = DispatchQueue(label: "comicserver.http")
    private let work = DispatchQueue(label: "comicserver.work", qos: .userInitiated, attributes: .concurrent)

    init(port: UInt16, lan: Bool, handler: @escaping (Request) -> Response) throws {
        let p = NWParameters.tcp
        p.allowLocalEndpointReuse = true
        p.requiredLocalEndpoint = .hostPort(host: lan ? "0.0.0.0" : "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: p)
        self.handler = handler
        self.lan = lan
    }

    func start(_ state: @escaping (NWListener.State) -> Void) {
        listener.stateUpdateHandler = state
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return c.cancel() }
            c.start(queue: self.queue)
            self.read(c, Data())
        }
        listener.start(queue: queue)
    }

    func stop() { listener.cancel() }

    private func read(_ c: NWConnection, _ buffer: Data) {
        if let (req, rest) = parse(buffer, c) { return serve(c, req, rest) }
        if buffer.count > 1_100_000 || c.state == .cancelled { return c.cancel() }
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, done, err in
            guard let self, let d, !d.isEmpty, err == nil else { return c.cancel() }
            if done { return c.cancel() }
            self.read(c, buffer + d)
        }
    }

    private func parse(_ data: Data, _ c: NWConnection) -> (Request, Data)? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2 else { c.cancel(); return nil }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            if let i = l.firstIndex(of: ":") {
                headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0, length <= 1_000_000 else { c.cancel(); return nil }
        guard data.distance(from: end.upperBound, to: data.endIndex) >= length else { return nil }
        let bodyEnd = data.index(end.upperBound, offsetBy: length)
        let parts = URLComponents(string: String(first[1]))
        var q: [String: String] = [:]
        for i in parts?.queryItems ?? [] { q[i.name] = i.value ?? "" }
        return (Request(method: String(first[0]), path: parts?.path ?? "/", query: q, headers: headers,
                        body: Data(data[end.upperBound..<bodyEnd])), Data(data[bodyEnd...]))
    }

    private func allowed(_ r: Request) -> Response? {
        // Without this another web page could reach a this-Mac-only server through a trick domain name.
        if !lan {
            let host = (r.headers["host"] ?? "").split(separator: ":").first.map(String.init) ?? ""
            if host != "127.0.0.1" && host != "localhost" { return .error(403, "This server only answers on this Mac") }
        }
        // Other sites cannot send this type without asking permission first, which we never give.
        if r.method == "POST", r.headers["content-type"]?.hasPrefix("application/json") != true {
            return .error(415, "JSON only")
        }
        return ["GET", "HEAD", "POST"].contains(r.method) ? nil : .error(405, "Not supported")
    }

    private func serve(_ c: NWConnection, _ req: Request, _ rest: Data) {
        work.async { [weak self] in
            guard let self else { return c.cancel() }
            let r = self.allowed(req) ?? autoreleasepool { self.handler(req) }
            let reason = r.status == 200 ? "OK" : "Error"
            let head = "HTTP/1.1 \(r.status) \(reason)\r\nContent-Type: \(r.type)\r\nContent-Length: \(r.body.count)\r\n"
                + "Cache-Control: \(r.cache && r.status == 200 ? "private, max-age=31536000, immutable" : "no-store")\r\n"
                + (r.cookie.map { "Set-Cookie: \($0)\r\n" } ?? "")
                + "X-Content-Type-Options: nosniff\r\nConnection: keep-alive\r\n\r\n"
            c.send(content: Data(head.utf8) + (req.method == "HEAD" ? Data() : r.body), completion: .contentProcessed { err in
                if err != nil { return c.cancel() }
                self.queue.async { self.read(c, rest) }
            })
        }
    }
}
