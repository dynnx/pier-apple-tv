import Foundation

/// One parsed HTTP/1.1 request. Header names are lowercased.
struct PhoneLinkHTTPRequest: Sendable {
    enum Method: String, Sendable { case get = "GET", post = "POST" }
    let method: Method
    /// The path without the query string, exactly as sent (never mapped to a file).
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    var jsonObject: [String: Any]? {
        guard !body.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }
}

struct PhoneLinkHTTPResponse: Sendable {
    var status: Int
    var contentType: String
    var body: Data
    var extraHeaders: [(String, String)] = []

    static func text(_ status: Int, _ message: String) -> PhoneLinkHTTPResponse {
        PhoneLinkHTTPResponse(status: status, contentType: "text/plain; charset=utf-8", body: Data((message + "\n").utf8))
    }

    static func html(_ page: String) -> PhoneLinkHTTPResponse {
        PhoneLinkHTTPResponse(status: 200, contentType: "text/html; charset=utf-8", body: Data(page.utf8), extraHeaders: [
            ("Content-Security-Policy",
             "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; img-src https: data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
        ])
    }

    static func json(_ object: [String: Any]) -> PhoneLinkHTTPResponse { json(200, object) }

    static func json(_ status: Int, _ object: [String: Any]) -> PhoneLinkHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return PhoneLinkHTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: data)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 202: return "Accepted"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 408: return "Request Timeout"
        case 411: return "Length Required"
        case 413: return "Content Too Large"
        case 414: return "URI Too Long"
        case 415: return "Unsupported Media Type"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        case 501: return "Not Implemented"
        case 503: return "Service Unavailable"
        case 505: return "HTTP Version Not Supported"
        default: return "Error"
        }
    }

    /// The bytes to put on the wire. Every response closes the connection, which keeps the server free of keep-alive state.
    func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        // The page URL carries the session token; never leak it to an addon site through a Referer header.
        head += "Referrer-Policy: no-referrer\r\n"
        for (name, value) in extraHeaders { head += "\(name): \(value)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        return out
    }
}

/// A deliberately small HTTP/1.1 request parser: request line, headers and a Content-Length body. No chunked bodies,
/// no keep-alive, no pipelining. Feed it everything received so far; it answers "need more", a request, or the error to send.
enum PhoneLinkHTTPParser {
    static let maxHeaderBytes = 8 * 1024
    static let maxBodyBytes = 64 * 1024
    /// Routes that take more than that. A paired iPhone's choices; channel lists and keys arrive sealed, a third longer.
    static let largeBodies = ["/api/restore": 2 * 1024 * 1024, "/remote/v1/sync": 512 * 1024, "/remote/v1/manga/sync": 512 * 1024, "/remote/v1/vault": 700 * 1024]
    static let maxTargetBytes = 2048
    static let maxHeaderCount = 64

    enum Outcome {
        case incomplete
        case request(PhoneLinkHTTPRequest)
        case failure(PhoneLinkHTTPResponse)
    }

    static func parse(_ buffer: Data) -> Outcome {
        let terminator = Data([13, 10, 13, 10])
        guard let headEnd = buffer.range(of: terminator) else {
            return buffer.count > maxHeaderBytes ? .failure(.text(431, "Request headers are too large.")) : .incomplete
        }
        let headLength = buffer.distance(from: buffer.startIndex, to: headEnd.lowerBound)
        if headLength > maxHeaderBytes { return .failure(.text(431, "Request headers are too large.")) }
        guard let head = String(data: buffer[buffer.startIndex..<headEnd.lowerBound], encoding: .utf8) else {
            return .failure(.text(400, "Malformed request."))
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst()

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, isToken(parts[0]) else { return .failure(.text(400, "Malformed request line.")) }
        let version = parts[2]
        guard version.hasPrefix("HTTP/") else { return .failure(.text(400, "Malformed request line.")) }
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else { return .failure(.text(505, "Use HTTP/1.1.")) }
        let target = parts[1]
        if target.utf8.count > maxTargetBytes { return .failure(.text(414, "Request target is too long.")) }
        guard target.hasPrefix("/"), !target.unicodeScalars.contains(where: { $0.value < 0x21 || $0.value == 0x7f }) else {
            return .failure(.text(400, "Malformed request target."))
        }
        guard let method = PhoneLinkHTTPRequest.Method(rawValue: parts[0]) else {
            var response = PhoneLinkHTTPResponse.text(405, "Only GET and POST are supported.")
            response.extraHeaders = [("Allow", "GET, POST")]
            return .failure(response)
        }

        if lines.count > maxHeaderCount { return .failure(.text(431, "Too many request headers.")) }
        var headers: [String: String] = [:]
        for line in lines {
            // Folded header lines (starting with whitespace) are obsolete and a classic smuggling vector: refuse them.
            guard let colon = line.firstIndex(of: ":"), let first = line.unicodeScalars.first, first != " ", first != "\t" else {
                return .failure(.text(400, "Malformed header."))
            }
            let name = String(line[..<colon])
            guard isToken(name) else { return .failure(.text(400, "Malformed header.")) }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            let key = name.lowercased()
            if let existing = headers[key] {
                if key == "content-length" {
                    if existing != value { return .failure(.text(400, "Conflicting Content-Length headers.")) }
                } else {
                    headers[key] = existing + ", " + value
                }
            } else {
                headers[key] = value
            }
        }

        if headers["transfer-encoding"] != nil { return .failure(.text(501, "Chunked request bodies are not supported.")) }
        var length = 0
        if let raw = headers["content-length"] {
            guard !raw.isEmpty, raw.utf8.count <= 12, raw.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = Int(raw) else {
                return .failure(.text(400, "Malformed Content-Length."))
            }
            if n > largeBodies[splitTarget(target).0] ?? maxBodyBytes { return .failure(.text(413, "Request body is too large.")) }
            length = n
        } else if method == .post {
            return .failure(.text(411, "POST needs a Content-Length."))
        }

        let bodyStart = headEnd.upperBound
        let available = buffer.distance(from: bodyStart, to: buffer.endIndex)
        guard available >= length else { return .incomplete }
        let body = Data(buffer[bodyStart..<buffer.index(bodyStart, offsetBy: length)])

        let (path, query) = splitTarget(target)
        return .request(PhoneLinkHTTPRequest(method: method, path: path, query: query, headers: headers, body: body))
    }

    /// RFC 9110 "token": the characters allowed in a method or header name.
    private static func isToken(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        let extra = Set("!#$%&'*+-.^_`|~".utf8)
        return s.utf8.allSatisfy { c in
            (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || extra.contains(c)
        }
    }

    private static func splitTarget(_ target: String) -> (String, [String: String]) {
        guard let mark = target.firstIndex(of: "?") else { return (target, [:]) }
        let path = String(target[..<mark])
        var query: [String: String] = [:]
        for pair in target[target.index(after: mark)...].split(separator: "&") {
            let bits = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let rawName = bits.first, let name = String(rawName).removingPercentEncoding, !name.isEmpty else { continue }
            let rawValue = bits.count > 1 ? String(bits[1]).replacingOccurrences(of: "+", with: " ") : ""
            if query[name] == nil { query[name] = rawValue.removingPercentEncoding ?? "" }
        }
        return (path, query)
    }
}
