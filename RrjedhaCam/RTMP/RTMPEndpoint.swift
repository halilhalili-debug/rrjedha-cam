import Foundation

/// Destinacioni RTMP i zbërthyer nga URL-ja e serverit dhe çelësi i stream-it.
///
/// Shembuj:
///   rtmp://a.rtmp.youtube.com/live2            + çelës  -> app "live2"
///   rtmps://live-api-s.facebook.com:443/rtmp/  + çelës  -> app "rtmp", porta 443, TLS
///   rtmp://192.168.1.10:1935/live/test         (pa çelës) -> app "live", stream "test"
struct RTMPEndpoint: Equatable {
    let isSecure: Bool
    let host: String
    let port: Int
    let app: String
    let streamName: String
    /// tcUrl dërgohet te komanda `connect` (si te OBS/librtmp: URL deri në fund të app-it).
    let tcUrl: String

    var scheme: String { isSecure ? "rtmps" : "rtmp" }

    /// Adresa pa çelësin (e sigurt për t'u shfaqur në ekran).
    var displayAddress: String { "\(scheme)://\(host):\(port)/\(app)" }

    static func parse(url rawURL: String, streamKey rawKey: String) throws -> RTMPEndpoint {
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let lower = url.lowercased()
        let isSecure: Bool
        let schemeLength: Int
        if lower.hasPrefix("rtmps://") {
            isSecure = true
            schemeLength = "rtmps://".count
        } else if lower.hasPrefix("rtmp://") {
            isSecure = false
            schemeLength = "rtmp://".count
        } else {
            throw RTMPURLError.invalidScheme
        }

        let rest = String(url.dropFirst(schemeLength))
        let hostPart: String
        var path: String
        if let slash = rest.firstIndex(of: "/") {
            hostPart = String(rest[..<slash])
            path = String(rest[rest.index(after: slash)...])
        } else {
            hostPart = rest
            path = ""
        }

        // Host dhe porta (mbështet edhe [IPv6]:porta)
        var host = hostPart
        var port = isSecure ? 443 : 1935
        if hostPart.hasPrefix("["), let close = hostPart.firstIndex(of: "]") {
            host = String(hostPart[hostPart.index(after: hostPart.startIndex)..<close])
            let after = hostPart[hostPart.index(after: close)...]
            if after.hasPrefix(":") {
                guard let p = Int(after.dropFirst()), (1...65535).contains(p) else { throw RTMPURLError.invalidPort }
                port = p
            }
        } else if let colon = hostPart.lastIndex(of: ":") {
            host = String(hostPart[..<colon])
            guard let p = Int(hostPart[hostPart.index(after: colon)...]), (1...65535).contains(p) else {
                throw RTMPURLError.invalidPort
            }
            port = p
        }
        guard !host.isEmpty else { throw RTMPURLError.missingHost }

        while path.hasSuffix("/") { path.removeLast() }

        var app = path
        var streamName = key
        if streamName.isEmpty {
            // Pa çelës të veçantë: pjesa e fundit e URL-së është emri i stream-it.
            guard let lastSlash = path.lastIndex(of: "/") else {
                throw path.isEmpty ? RTMPURLError.missingApp : RTMPURLError.missingStreamKey
            }
            app = String(path[..<lastSlash])
            streamName = String(path[path.index(after: lastSlash)...])
        }
        guard !app.isEmpty else { throw RTMPURLError.missingApp }
        guard !streamName.isEmpty else { throw RTMPURLError.missingStreamKey }

        let schemeText = String(url.prefix(schemeLength - 3)).lowercased()
        let tcUrl = "\(schemeText)://\(hostPart)/\(app)"
        return RTMPEndpoint(isSecure: isSecure, host: host, port: port, app: app, streamName: streamName, tcUrl: tcUrl)
    }
}

enum RTMPURLError: LocalizedError, Equatable {
    case invalidScheme
    case missingHost
    case invalidPort
    case missingApp
    case missingStreamKey

    var errorDescription: String? {
        switch self {
        case .invalidScheme: return "URL-ja duhet të nisë me rtmp:// ose rtmps://"
        case .missingHost: return "Mungon adresa e serverit në URL."
        case .invalidPort: return "Porta në URL nuk është e vlefshme."
        case .missingApp: return "Mungon emri i aplikacionit në URL (p.sh. /live)."
        case .missingStreamKey: return "Mungon çelësi i stream-it (stream key)."
        }
    }
}
