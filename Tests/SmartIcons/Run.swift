import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

private func check(_ value: Bool, _ message: String) {
    guard value else { fatalError("FAILED: " + message) }
    print("PASS " + message)
}

private actor Probe {
    var calls = 0
    var active = 0
    var peak = 0
    func run() async -> Int {
        calls += 1
        active += 1
        peak = max(peak, active)
        try? await Task.sleep(nanoseconds: 18_000_000)
        active -= 1
        return 7
    }
}

@main
struct Tests {
    static let imageURL = URL(string: "https://art.example.com/x.png")!
    static let item = IconIdentity(scope: "feed", itemID: "41", bundle: "com.example.reader",
                                   storeID: 42, title: "Reader", urls: [imageURL])
    static func fixture(_ n: Int, transparent: Bool = false) -> Data {
        #if canImport(ImageIO)
        let context = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let size = CGFloat(n)
        context.clear(CGRect(x: 0, y: 0, width: size, height: size))
        if !transparent {
            context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: size / 2, height: size))
        }
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(dest))
        return data as Data
        #else
        return Data([transparent ? 0 : (n < 128 ? 1 : 2)])
        #endif
    }

    static func decode(_ data: Data, _ target: Int) -> IconBitmap? {
        #if canImport(ImageIO)
        return IconValidator.decode(data, target: target)
        #else
        // Only Apple hosts have ImageIO. Linux runs the integration tests with a test decoder.
        guard data == Data([1]) || data == Data([2]) else { return nil }
        let n = data == Data([1]) ? 64 : 512
        return IconBitmap(width: n, height: n, quality: n == 64 ? .poor : .high, fingerprint: 1234)
        #endif
    }

    static func identities() {
        check(IconName.clean("خدای جنگ زنجیر های الیمپوس") == "god of war chains of olympus", "Persian Chains of Olympus")
        check(IconName.clean("خدای جنگ روح اسپارتا") == "god of war ghost of sparta", "Persian Ghost of Sparta")
        check(IconName.clean("سینمانە ٢ Plus @foo v3.4.ipa").contains("2 plus"), "Kurdish, Arabic numerals and variants")
        check(IconName.clean("سينمانه") == "cinemana", "Arabic alias")
        let base = ArtworkCandidate(provider: .official, url: imageURL, title: "Reader", bundle: item.bundle)
        check(IconMatching.score(item, base) == 100, "exact bundle with name")
        var altered = base
        altered.bundle += "2"
        check(IconMatching.score(item, altered) == 0, "lookalike bundle with same title")
        altered.bundle = ""
        check(IconMatching.score(item, altered) < 75, "name alone rejected")
        altered.bundle = item.bundle
        altered.title = "Reader New"
        check((75..<90).contains(IconMatching.score(item, altered)), "possible rename goes to review")
        for variant in ["Plus", "Gold", "Premium", "X", "PRO", "Lite", "++"] {
            altered.title = "Reader " + variant
            check(IconMatching.score(item, altered) == 0, "variant " + variant)
        }
        let game = IconIdentity(scope: "a", itemID: "x", bundle: "com.MSSSH.GOWCHAINS",
                                title: "خدای جنگ زنجیر های الیمپوس", version: "1", game: true)
        var art = IconCatalog.choices(for: game)[0]
        check(IconMatching.score(game, art) == 100, "verified PSP game")
        art.platform = .ps2
        check(IconMatching.score(game, art) == 0, "wrong platform")
        art.platform = .psp
        art.edition = "2"
        check(IconMatching.score(game, art) == 0, "wrong edition")
        let platforms = ["PSP", "PlayStation", "PlayStation 2", "Nintendo DS", "Nintendo 3DS", "Game Boy",
                         "Game Boy Advance", "Nintendo 64", "SNES", "NES", "Sega"]
        check(Set(platforms.compactMap(GamePlatform.detect)).count == 11, "eleven platform families")
        let urls = AppStoreIconProvider.endpoints(item)
        check(urls.count == 3 && urls[0].query!.contains("bundleId=") && urls[1].query!.contains("id=42") && urls[2].path == "/search", "lookup precedence")
    }

    static func validate() {
        let big = decode(fixture(512), 256)
        check(big?.width == 512 && big?.quality == .high, "high resolution")
        #if canImport(ImageIO)
        check(big?.image.width == 256, "ImageIO downsampling")
        #endif
        check(decode(fixture(64), 256)?.quality == .poor, "low resolution")
        check(decode(fixture(128, transparent: true), 256) == nil, "transparent image")
        check(decode(Data("invalid".utf8), 256) == nil, "corrupt image")
        check(!IconValidator.safe(8100, 8100) && !IconValidator.safe(Int.max, 10), "oversized pixels")
        let flat = [UInt8](repeating: 255, count: 4096)
        check(IconValidator.inspect(flat, width: 512, height: 512) == nil, "empty solid image")
        var ramp = flat
        for i in 0..<1024 { ramp[i * 4] = UInt8(i % 32) * 5 }
        check(IconValidator.inspect(ramp, width: 512, height: 512)?.0 == .poor, "soft gradient")
        var detector = IconRepetition()
        for i in 1...6 { _ = detector.register(3, title: String(i)) }
        check(detector.repeated(3), "repeated source placeholder")
        let urls = ["http://example.net", "file:///tmp/test", "https://user:pw@example.net", "https://localhost",
                    "https://192.168.1.1", "https://[::1]", "https://internal.local", "https://test.example.com:22"]
        check(!urls.compactMap(URL.init(string:)).contains(where: IconAddress.allowed), "reject unsafe URLs")
        check(!["10.0.0.2","127.0.0.1","169.254.169.254","172.16.1.1","192.168.1.1","::1","fd00::1","fe80::1","::ffff:127.0.0.1"].contains(where: IconAddress.publicAddress), "private address guard")
        check(IconAddress.publicAddress("1.1.1.1") && IconAddress.publicAddress("2606:4700:4700::1111"), "public address guard")
    }

    static func network() async throws {
        for code in [403,404,429,500,502,503] {
            let http = IconHTTP(transport: { _,_ in IconResponse(status: code, data: Data(), mime: "", retryAfter: code == 429 ? "60" : nil) }, pause: { _ in })
            do { _ = try await http.get(imageURL); fatalError("status") }
            catch { check(error as? IconFailure == .http(code), "HTTP \(code)") }
            if code == 429 { _ = try? await http.get(imageURL) }
            check(await http.requests == (code < 500 ? 1 : 3), "retry budget \(code)")
        }
        for code in [NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorSecureConnectionFailed, NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost] {
            let http = IconHTTP(transport: { _,_ in throw IconFailure.transport(code) }, pause: { _ in })
            _ = try? await http.get(imageURL)
            check(await http.requests == (IconFailure.transport(code).temporary ? 3 : 1), "transport \(code)")
        }
        let invalid = [IconResponse(status: 200, data: Data("<html>".utf8), mime: "text/html"),
                       IconResponse(status: 302, data: Data(), mime: "", redirect: URL(string: "https://127.0.0.1/")),
                       IconResponse(status: 200, data: Data(count: IconTransport.maxBytes + 1), mime: "image/jpeg")]
        for bad in invalid {
            let http = IconHTTP(transport: { _,_ in bad })
            check((try? await http.get(imageURL)) == nil, "reject HTML / private redirect / byte overflow")
        }
        let record = #"{"results":[{"trackId":42,"trackName":"Reader","bundleId":"com.example.reader","trackViewUrl":"https://apps.apple.com/us/app/reader/id42","artworkUrl512":"https://is1.mzstatic.com/512.jpg","artworkUrl60":"https://is1.mzstatic.com/60.jpg"}]}"#
        let shared = IconHTTP(transport: { _,_ in
            try await Task.sleep(nanoseconds: 40_000_000)
            return IconResponse(status: 200, data: Data([1]), mime: "image/png")
        })
        async let card = shared.get(imageURL)
        async let row = shared.get(imageURL)
        _ = try await (card, row)
        check(await shared.requests == 1, "one URL transfer across sizes and rows")
        let api = IconHTTP(transport: { _,_ in IconResponse(status: 200, data: Data(record.utf8), mime: "text/javascript") })
        let disabled = AppStoreIconProvider(http: api, permitted: [])
        check(try await disabled.candidates(item).isEmpty, "no license")
        check(await api.requests == 0, "no lookup without allowed artwork")
        let official = AppStoreIconProvider(http: api, permitted: [42])
        let match = try await official.candidates(item).first
        check(match?.url.lastPathComponent == "512.jpg" && match?.mayStore == false && match?.storePage != nil, "permitted official artwork and attribution")
        let empty = IconHTTP(transport: { _,_ in IconResponse(status: 200, data: Data(#"{"results":[]}"#.utf8), mime: "application/json") })
        let single = IconIdentity(scope: "f", itemID: "x", bundle: "", title: "Any Game")
        check(try await AppStoreIconProvider(http: empty, permitted: [42]).candidates(single).isEmpty, "no App Store result")
        let broken = IconHTTP(transport: { _,_ in IconResponse(status: 200, data: Data("{}".utf8), mime: "application/json") })
        do { _ = try await AppStoreIconProvider(http: broken, permitted: [42]).candidates(single); fatalError() }
        catch { check(error as? IconFailure == .badJSON, "malformed catalog") }
    }

    static func integration() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = fixture(512)
        let http = IconHTTP(transport: { _,_ in IconResponse(status: 200, data: bytes, mime: "image/png") })
        func make(_ transport: IconHTTP) -> IconResolver {
            IconResolver(cache: IconCache(directory: folder), http: transport, decode: { decode($0, $1) })
        }
        let cold = make(http)
        let first = await cold.resolve(item, key: "abc", options: IconOptions(), target: 256)
        check(first?.provider == .source, "source image")
        _ = await cold.resolve(item, key: "abc", options: IconOptions(), target: 256)
        let warm = make(http)
        let restored = await warm.resolve(item, key: "abc", options: IconOptions(offline: true), target: 256)
        check(restored?.bitmap.width == 512, "offline after restart")
        check(await http.requests == 1, "memory + disk avoid network")
        let missing = IconIdentity(scope: "m", itemID: "2", bundle: "", title: "None")
        check(await warm.resolve(missing, key: "bad", options: IconOptions(), target: 256) == nil, "missing icon")
        let disk = IconCache(directory: folder)
        check(disk.read("bad")?.state == .missing, "negative cache")
        await warm.clear(missingOnly: true)
        let checked = IconCache(directory: folder)
        check(checked.read("abc") != nil && checked.read("bad") == nil, "selective retry")
        await warm.clear(missingOnly: false)
        check(IconCache(directory: folder).size() == 0, "clear cache")
        let noCache = IconHTTP(transport: { _,_ in IconResponse(status: 200, data: bytes, mime: "image/png", cacheControl: "no-store") })
        let ephemeral = make(noCache)
        for _ in 1...2 { _ = await ephemeral.resolve(item, key: "aaa", options: IconOptions(), target: 256) }
        check(await noCache.requests == 2, "no-store in memory or on disk")
        check(IconCache(directory: folder).size() == 0, "no persistence")
        check(IconResponse(status: 200, data: bytes, mime: "image/png", cacheControl: "max-age=90", age: 30).lifetime == 60, "cache-control age")
        let local = IconResolver(cache: IconCache(directory: folder), http: http, decode: { decode($0, $1) }, local: { _ in bytes })
        let blank = IconIdentity(scope: "f", itemID: "9", bundle: "com.example.local", title: "Local", version: "1")
        check(await local.resolve(blank, key: "eee", options: IconOptions(), target: 256)?.provider == .local, "local fallback")
        let cin = IconIdentity(scope: "f", itemID: "11", bundle: "com.shabakaty.cinemanaa", title: "Cinemana")
        check(await warm.resolve(cin, key: "789", options: IconOptions(), target: 256)?.provider == .official, "managed fallback")
        check(await warm.resolve(cin, key: "666", options: IconOptions(canEnhance: false), target: 256) == nil, "Wi-Fi only")
        let psp = IconIdentity(scope: "alt", itemID: "x", bundle: "com.ikiraplus-psp.godofwarghostofsparta",
                               title: "God Of War: Ghost of Sparta", version: "1.0.0", game: true)
        check(await warm.resolve(psp, key: "102", options: IconOptions(), target: 256)?.provider == .game,
              "matched PSP edition on second feed")
        let low = fixture(64)
        let lowHTTP = IconHTTP(transport: { url,_ in
            IconResponse(status: 200, data: url == imageURL ? low : bytes, mime: "image/png")
        })
        let alternate = IconIdentity(scope: "f", itemID: "81", bundle: "com.example.reader", title: "Reader",
                                     urls: [imageURL, URL(string: "https://other.example.net/b.png")!])
        let selected = await make(lowHTTP).resolve(alternate, key: "82", options: IconOptions(), target: 256)
        check(selected?.bitmap.width == 512 && alternate.urls.first == imageURL, "upgrade small source icon, retain original")
        let custom = IconIdentity(scope: "f", itemID: "201", bundle: "com.burbn.ofuqgram", title: "ofuqgram",
                                  urls: [imageURL])
        check(await warm.resolve(custom, key: "201", options: IconOptions(), target: 256)?.provider == .custom,
              "admin artwork wins")
        let interrupted = IconHTTP(transport: { _,_ in
            try await Task.sleep(nanoseconds: 3_000_000)
            throw IconFailure.transport(NSURLErrorNetworkConnectionLost)
        }, pause: { _ in })
        let interruptedResolver = IconResolver(cache: IconCache(directory: folder), http: interrupted,
                                               decode: { decode($0, $1) }, local: { _ in bytes })
        check(await interruptedResolver.resolve(item, key: "202", options: IconOptions(), target: 256)?.provider == .local,
              "connection lost during request, local recovery")
        let short = IconRecord(item: item, ttl: 60)
        checked.put(short, key: "aaa")
        check(checked.read("aaa", now: Date().addingTimeInterval(61)) == nil, "expiry")
        let small = IconCache(directory: folder.appendingPathComponent("small"), capacity: 3300)
        for key in ["a","b"] { small.put(IconRecord(item: item, state: .valid, data: Data(count: 1000)), key: key) }
        _ = small.read("a", now: Date().addingTimeInterval(10))
        small.put(IconRecord(item: item, state: .valid, data: Data(count: 1000)), key: "c")
        check(small.read("b") == nil && small.read("a") != nil && small.read("c") != nil, "disk LRU")
    }

    static func queue() async {
        let queue = IconRequestQueue<Int>()
        let p = Probe()
        await withTaskGroup(of: Int?.self) { group in
            for _ in 0..<30 { group.addTask { await queue.load("same") { await p.run() } } }
            for await result in group { precondition(result == 7) }
        }
        check(await p.calls == 1, "30 concurrent consumers coalesced")
        let probe = Probe()
        // Recycle windows across 20,000 indices without loading the entire list.
        for start in stride(from: 0, to: 20_000, by: 500) {
            let tasks = (start..<(start + 14)).map { n in
                Task { await queue.load(String(n), nearby: n >= start + 8) { await probe.run() } }
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
            tasks.forEach { $0.cancel() }
            for t in tasks { _ = await t.value }
        }
        let peak = await probe.peak
        let calls = await probe.calls
        check(peak > 0 && peak <= 5 && calls < 560, "rapid scrolling, peak \(peak), started \(calls)/560")
        let final = await queue.load("last") { 9 }
        check(final == 9, "queue drains after cancellation")
    }

    static func main() async throws {
        identities()
        validate()
        try await network()
        await integration()
        await queue()
        print("Smart icon checks complete")
    }
}
