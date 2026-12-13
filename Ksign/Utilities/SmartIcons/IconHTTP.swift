import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
import Glibc
#else
import Darwin
#endif

enum IconFailure: Error, Equatable {
    case invalidURL, invalidContent, oversized, noMatch, offline, badJSON
    case http(Int), transport(Int)
    var temporary: Bool {
        switch self {
        case .http(let code): return [408, 429, 500, 502, 503, 504].contains(code)
        case .transport(let code):
            return [NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
                    NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost].contains(code)
        case .offline: return true
        default: return false
        }
    }
}

enum IconAddress {
    static func allowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, url.absoluteString.utf8.count <= 4096,
              let host = url.host?.lowercased(), host.count < 254, host.contains("."),
              host.range(of: #"^[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,63}$"#, options: .regularExpression) != nil
        else { return false }
        return ![".local", ".localhost", ".internal", ".lan", ".home.arpa", ".onion"].contains { host.hasSuffix($0) }
    }

    static func publicAddress(_ ip: String) -> Bool {
        if ip.contains(":") {
            var six = in6_addr()
            guard inet_pton(AF_INET6, ip, &six) == 1 else { return false }
            return withUnsafeBytes(of: six) { bytes in
                // Only global unicast, excluding tunnelling and documentation prefixes.
                bytes[0] & 0xe0 == 0x20 && !(bytes[0] == 0x20 && bytes[1] == 0x02)
                    && !(bytes[0] == 0x20 && bytes[1] == 1 && (bytes[2] == 0 || (bytes[2] == 13 && bytes[3] == 184)))
            }
        }
        let parts = ip.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        let a = parts[0], b = parts[1], c = parts[2]
        if a == 0 || a == 10 || a == 127 || a >= 224 { return false }
        if a == 100 && (64...127).contains(b) || a == 169 && b == 254 || a == 172 && (16...31).contains(b) { return false }
        if a == 192 && (b == 168 || b == 0 || (b == 88 && c == 99)) { return false }
        if a == 198 && (b == 18 || b == 19 || b == 51 && c == 100) || a == 203 && b == 0 && c == 113 { return false }
        return true
    }

    static func verify(_ host: String) async throws {
        let valid: Bool? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var head: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, nil, &head) == 0, let start = head else {
                    continuation.resume(returning: nil)
                    return
                }
                defer { freeaddrinfo(start) }
                var cursor = head
                while let entry = cursor?.pointee {
                    var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    guard getnameinfo(entry.ai_addr, entry.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0,
                          publicAddress(String(cString: buf)) else {
                        continuation.resume(returning: false)
                        return
                    }
                    cursor = entry.ai_next
                }
                continuation.resume(returning: true)
            }
        }
        guard let valid else { throw IconFailure.transport(NSURLErrorCannotFindHost) }
        if !valid { throw IconFailure.invalidURL }
    }
}

struct IconResponse: Sendable {
    let status: Int
    let data: Data
    let mime: String
    var cacheControl = ""
    var retryAfter: String?
    var redirect: URL?
    var age: TimeInterval = 0
    var expires: Date?

    static func httpDate(_ string: String?) -> Date? {
        guard let string else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        return format.date(from: string)
    }

    var lifetime: TimeInterval {
        let directives = cacheControl.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if directives.contains(where: { $0.hasPrefix("no-store") || $0.hasPrefix("no-cache") || $0.hasPrefix("private") }) { return 0 }
        var limit = 30.0 * 86400
        if let directive = directives.first(where: { $0.hasPrefix("max-age=") }) {
            let seconds = TimeInterval(directive.dropFirst(8).filter { $0 != "\"" }) ?? 0
            limit = min(limit, seconds - age)
        } else if let expires { limit = min(limit, expires.timeIntervalSinceNow) }
        return max(0, limit)
    }
}

private final class IconSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // The transport verifies the new destination before connecting.
    }
}

enum IconTransport {
    static let maxBytes = 6 * 1024 * 1024
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config, delegate: IconSessionDelegate(), delegateQueue: nil)
    }()

    static func load(_ url: URL, limit: Int) async throws -> IconResponse {
        guard let host = url.host else { throw IconFailure.invalidURL }
        try await IconAddress.verify(host)
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.setValue(limit == maxBytes ? "image/*" : "application/json", forHTTPHeaderField: "Accept")
        #if canImport(FoundationNetworking)
        let (data, response) = try await session.data(for: request)
        #else
        let (stream, response) = try await session.bytes(for: request)
        #endif
        guard let http = response as? HTTPURLResponse else { throw IconFailure.invalidContent }
        func header(_ name: String) -> String? { http.value(forHTTPHeaderField: name) }
        let location = header("Location").flatMap { URL(string: $0, relativeTo: url)?.absoluteURL }
        let mime = http.mimeType?.lowercased() ?? ""
        #if !canImport(FoundationNetworking)
        var data = Data()
        defer { stream.task.cancel() }
        if http.statusCode == 200 {
            guard http.expectedContentLength <= Int64(limit) else { throw IconFailure.oversized }
            guard mime.hasPrefix("image/") || mime.contains("json") || mime == "text/javascript" else { throw IconFailure.invalidContent }
            for try await byte in stream {
                if data.count >= limit { throw IconFailure.oversized }
                data.append(byte)
            }
        }
        #endif
        return IconResponse(status: http.statusCode, data: data, mime: mime,
                            cacheControl: header("Cache-Control") ?? "", retryAfter: header("Retry-After"),
                            redirect: location, age: Double(header("Age") ?? "") ?? 0, expires: IconResponse.httpDate(header("Expires")))
    }
}

actor IconHTTP {
    typealias Transport = @Sendable (URL, Int) async throws -> IconResponse
    private let transport: Transport
    private let pause: @Sendable (TimeInterval) async throws -> Void
    private let transfers = IconRequestQueue<Result<IconResponse, IconFailure>>()
    private var blockedUntil: [String: Date] = [:]
    private var consecutive: [String: Int] = [:]
    private var nextImage: [String: Date] = [:]
    private var nextLookup = Date.distantPast
    private(set) var requests = 0
    private(set) var failures: [String: Int] = [:]

    init(transport: @escaping Transport = { try await IconTransport.load($0, limit: $1) },
         pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        self.transport = transport
        self.pause = pause
    }

    func get(_ url: URL, json: Bool = false) async throws -> IconResponse {
        guard IconAddress.allowed(url) else { throw IconFailure.invalidURL }
        let key = (json ? "metadata:" : "image:") + url.absoluteString
        let response = await transfers.load(key) { [self] in
            do { return .success(try await fetch(url, json: json)) }
            catch is CancellationError { return nil }
            catch let failure as IconFailure { return .failure(failure) }
            catch { return .failure(.transport((error as NSError).code)) }
        }
        guard let response, !Task.isCancelled else { throw CancellationError() }
        return try response.get()
    }

    private func fetch(_ url: URL, json: Bool) async throws -> IconResponse {
        let limit = json ? 512 * 1024 : IconTransport.maxBytes
        var target = url
        var redirects = 0
        var retries = 0
        while true {
            try Task.checkCancellation()
            guard IconAddress.allowed(target), let host = target.host?.lowercased(),
                  !json || host == "itunes.apple.com" else { throw IconFailure.invalidURL }
            if let until = blockedUntil[host], until > Date() { throw IconFailure.http(429) }
            if json {
                let wait = nextLookup.timeIntervalSinceNow
                if wait > 0 { try await pause(wait); continue }
                nextLookup = Date().addingTimeInterval(3.3)
            } else {
                let now = Date()
                let start = max(nextImage[host] ?? now, now)
                nextImage[host] = start.addingTimeInterval(0.05)
                if start > now { try await pause(start.timeIntervalSince(now)) }
                try Task.checkCancellation()
                if (blockedUntil[host] ?? .distantPast) > Date() { throw IconFailure.http(429) }
            }
            do {
                requests += 1
                let response = try await transport(target, limit)
                try Task.checkCancellation()
                if [301,302,303,307,308].contains(response.status) {
                    guard let next = response.redirect, redirects < 3 else { throw IconFailure.invalidURL }
                    target = next
                    redirects += 1
                    continue
                }
                if response.status == 429 || response.status == 503 && response.retryAfter != nil {
                    let delay = Double(response.retryAfter ?? "") ?? IconResponse.httpDate(response.retryAfter)?.timeIntervalSinceNow ?? 60
                    blockedUntil[host] = Date().addingTimeInterval(max(1, delay))
                }
                guard response.status == 200 else { throw IconFailure.http(response.status) }
                guard response.data.count <= limit else { throw IconFailure.oversized }
                let mimeOK = json ? response.mime.contains("json") || response.mime == "text/javascript" : response.mime.hasPrefix("image/")
                guard mimeOK && !response.data.isEmpty else { throw IconFailure.invalidContent }
                consecutive[host] = nil
                return response
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                let failure = (error as? IconFailure) ?? IconFailure.transport((error as NSError).code)
                failures[String(describing: failure), default: 0] += 1
                guard failure.temporary, retries < 2, (blockedUntil[host] ?? .distantPast) <= Date(),
                      failure != .transport(NSURLErrorNotConnectedToInternet) else {
                    if failure == .http(403) || failure.temporary {
                        consecutive[host, default: 0] += 1
                        if consecutive[host, default: 0] >= 4 {
                            blockedUntil[host] = max(blockedUntil[host] ?? .distantPast, Date().addingTimeInterval(45))
                            consecutive[host] = nil
                        }
                    }
                    throw failure
                }
                try await pause(0.4 * pow(2.0, Double(retries)))
                retries += 1
            }
        }
    }
}

struct AppStoreIconProvider {
    struct Record: Decodable {
        let trackId: Int64?
        let trackName, bundleId, artistName, sellerName: String?
        let artworkUrl512, artworkUrl100, artworkUrl60, trackViewUrl: String?
        let version, primaryGenreName: String?
    }
    struct Results: Decodable { let results: [Record] }
    let http: IconHTTP
    let permitted: Set<Int64>

    static func endpoints(_ item: IconIdentity) -> [URL] {
        var urls: [URL] = []
        func add(_ path: String, _ parameters: [(String,String)]) {
            var parts = URLComponents()
            parts.scheme = "https"
            parts.host = "itunes.apple.com"
            parts.path = "/" + path
            parts.queryItems = (parameters + [("country", "us")]).map { URLQueryItem(name: $0.0, value: $0.1) }
            if let url = parts.url { urls.append(url) }
        }
        if item.bundle.range(of: #"^[a-z0-9-]+(?:\.[a-z0-9-]+)+$"#, options: .regularExpression) != nil {
            add("lookup", [("bundleId", item.bundle)])
        }
        if let id = item.storeID { add("lookup", [("id", String(id))]) }
        if !item.title.isEmpty { add("search", [("term", item.title), ("entity", "software"), ("limit", "10")]) }
        return urls
    }

    func candidates(_ item: IconIdentity) async throws -> [ArtworkCandidate] {
        guard !permitted.isEmpty, item.platform == nil, IconName.variants(item.title).isEmpty else { return [] }
        for url in Self.endpoints(item) {
            let response = try await http.get(url, json: true)
            guard let records = try? JSONDecoder().decode(Results.self, from: response.data) else { throw IconFailure.badJSON }
            let entries = records.results.prefix(10).compactMap { row -> ArtworkCandidate? in
                guard let id = row.trackId, permitted.contains(id), let name = row.trackName,
                      let page = row.trackViewUrl.flatMap(URL.init(string:)), page.host == "apps.apple.com", IconAddress.allowed(page),
                      let url = [row.artworkUrl512,row.artworkUrl100,row.artworkUrl60].compactMap({ $0.flatMap(URL.init(string:)) })
                        .first(where: { IconAddress.allowed($0) && $0.host?.hasSuffix(".mzstatic.com") == true }) else { return nil }
                return ArtworkCandidate(provider: .apple, url: url, title: name, bundle: row.bundleId ?? "",
                                        storeID: id, developers: [row.artistName,row.sellerName].compactMap { $0 },
                                        game: row.primaryGenreName.map { $0 == "Games" }, storePage: page, mayStore: false)
            }
            if !entries.isEmpty { return entries }
        }
        return []
    }
}
