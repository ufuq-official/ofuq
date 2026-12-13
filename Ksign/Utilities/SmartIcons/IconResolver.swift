import Foundation

struct IconOptions: Sendable {
    var recover = true
    var improve = true
    var official = true
    var hd = true
    var wifiOnly = false
    var canEnhance = true
    var offline = false

    var policy: String { [recover, improve, official, hd, wifiOnly].map { $0 ? "1" : "0" }.joined() }
}

struct IconResult: Sendable {
    let bitmap: IconBitmap
    let provider: IconProvider
    let storePage: URL?
}

struct IconDiagnostics: Sendable {
    var states: [IconState: Int] = [:]
    var providers: [IconProvider: Int] = [:]
    var review = [String]()
    var errors: [String: Int] = [:]
    var requests = 0, hits = 0, disk = 0
    var checked: Int { states.values.reduce(0, +) }
    var percent: Int { checked > 0 ? (checked - states[.missing, default: 0]) * 100 / checked : 0 }
}

actor IconResolver {
    typealias Decoder = @Sendable (Data, Int) -> IconBitmap?
    typealias Local = @Sendable (IconIdentity) async -> Data?
    typealias Preview = @Sendable (IconResult) -> Void
    private final class Box {
        let result: IconResult
        let expires: Date
        init(_ result: IconResult, _ expires: Date) { self.result = result; self.expires = expires }
    }
    private struct Choice {
        let result: IconResult
        let record: IconRecord
    }
    private let memory = NSCache<NSString, Box>()
    private let cache: IconCache
    private let http: IconHTTP
    private let apple: AppStoreIconProvider
    private let local: Local
    private let decode: Decoder
    private var repeated = IconRepetition()
    private var epoch = 0
    private var stats = IconDiagnostics()
    private var outcomes: [String: (IconState, IconProvider?)] = [:]
    private var reviews: [String: String] = [:]

    init(cache: IconCache, http: IconHTTP, decode: @escaping Decoder, local: @escaping Local = { _ in nil }) {
        self.cache = cache
        self.http = http
        self.apple = AppStoreIconProvider(http: http, permitted: IconCatalog.appleEnabled ? IconCatalog.licensedTracks : [])
        self.decode = decode
        self.local = local
        memory.totalCostLimit = 36 * 1024 * 1024
        memory.countLimit = 160
    }

    func snapshot() async -> IconDiagnostics {
        var report = stats
        report.disk = cache.size()
        report.review = reviews.values.sorted()
        report.requests = await http.requests
        for (key, count) in await http.failures { report.errors[key, default: 0] += count }
        return report
    }

    func clear(missingOnly: Bool) {
        epoch += 1
        cache.clear(missingOnly: missingOnly)
        if !missingOnly {
            memory.removeAllObjects()
            repeated = IconRepetition()
            reviews.removeAll()
        }
    }

    private func count(_ key: String, _ state: IconState, _ provider: IconProvider?) {
        if let previous = outcomes[key] {
            stats.states[previous.0, default: 0] -= 1
            if let p = previous.1 { stats.providers[p, default: 0] -= 1 }
        }
        outcomes[key] = (state, provider)
        stats.states[state, default: 0] += 1
        if let provider { stats.providers[provider, default: 0] += 1 }
    }

    private func keep(_ result: IconResult, key: String, expires: Date) {
        guard expires > Date() else { return }
        memory.setObject(Box(result, expires), forKey: key as NSString, cost: result.bitmap.cost)
    }

    func resolve(_ item: IconIdentity, key: String, options: IconOptions, target: Int,
                 preview: Preview? = nil) async -> IconResult? {
        guard !Task.isCancelled else { return nil }
        let generation = epoch
        let memKey = key + "-\(target)"
        if let box = memory.object(forKey: memKey as NSString), box.expires > Date(),
           box.result.provider != .source || !repeated.repeated(box.result.bitmap.fingerprint) {
            stats.hits += 1
            return box.result
        }
        if let record = cache.read(key) {
            if record.state == .missing {
                count(key, .missing, nil)
                stats.hits += 1
                return nil
            }
            if let data = record.data, let provider = record.provider, let bitmap = decode(data, target),
               provider != .source || !repeated.register(bitmap.fingerprint, title: item.title) {
                let result = IconResult(bitmap: bitmap, provider: provider, storePage: nil)
                keep(result, key: memKey, expires: record.expires)
                count(key, record.state, provider)
                stats.hits += 1
                return result
            }
        }

        var best: Choice?
        var seen = Set<URL>()
        var transient = options.offline
        var noStore = false
        let catalog = IconCatalog.choices(for: item)
        let allowExtras = options.canEnhance && (options.improve || (options.recover && item.urls.isEmpty))

        func consider(_ data: Data, _ candidate: ArtworkCandidate, _ score: Int, _ ttl: TimeInterval) {
            guard let bitmap = decode(data, target) else { stats.errors["Invalid image", default: 0] += 1; return }
            if candidate.provider == .source, repeated.register(bitmap.fingerprint, title: item.title) {
                stats.errors["Repeated artwork", default: 0] += 1
                return
            }
            if let current = best, current.result.bitmap.quality >= bitmap.quality { return }
            let original = candidate.provider == .source && candidate.url == item.urls.first
            let state: IconState = bitmap.quality == .poor ? .low : (original ? .valid : .recovered)
            let record = IconRecord(item: item, selected: candidate.url, provider: candidate.provider,
                                    width: bitmap.width, height: bitmap.height, confidence: score,
                                    state: state, data: data, ttl: candidate.mayStore ? ttl : 0)
            let result = IconResult(bitmap: bitmap, provider: candidate.provider, storePage: candidate.storePage)
            best = Choice(result: result, record: record)
            if bitmap.quality < .good && options.improve { preview?(result) }
        }

        func remote(_ candidate: ArtworkCandidate) async {
            guard !Task.isCancelled, !options.offline, epoch == generation else { return }
            let score = candidate.provider == .source ? 100 : IconMatching.score(item, candidate)
            guard score >= IconMatching.automatic else {
                if score >= IconMatching.review {
                    reviews[key + candidate.provider.rawValue] = "\(item.title) → \(candidate.title) · \(candidate.provider.rawValue) · \(score)%"
                }
                return
            }
            guard seen.insert(candidate.url).inserted else { return }
            do {
                let response = try await http.get(candidate.url)
                guard !Task.isCancelled, epoch == generation else { return }
                noStore = noStore || response.lifetime == 0
                consider(response.data, candidate, score, response.lifetime)
            } catch let error as IconFailure {
                transient = transient || error.temporary || error == .transport(NSURLErrorNotConnectedToInternet)
                if error == .invalidURL { stats.errors["Invalid URL", default: 0] += 1 }
            } catch { transient = true }
        }

        func preferred() async {
            for candidate in catalog where candidate.provider == .custom {
                await remote(candidate)
                if best != nil { return }
            }
            guard options.official else { return }
            for candidate in catalog where candidate.provider == .official {
                await remote(candidate)
                if let chosen = best, chosen.result.bitmap.quality >= .good { return }
            }
            if IconCatalog.appleEnabled && !Task.isCancelled {
                do {
                    let candidates = try await apple.candidates(item)
                    for entry in candidates {
                        await remote(entry)
                        if let chosen = best, chosen.result.bitmap.quality >= .good { break }
                    }
                } catch {
                    stats.errors["Store metadata", default: 0] += 1
                    transient = transient || (error as? IconFailure)?.temporary == true
                }
            }
        }

        func needsBetter() -> Bool {
            if let best {
                return options.improve && best.result.provider != .custom && best.result.bitmap.quality < .good
            }
            return options.recover
        }

        if allowExtras { await preferred() }
        if best == nil || needsBetter() {
            for (index, url) in item.urls.enumerated() {
                if index > 0 && (!needsBetter() || !options.canEnhance) { break }
                await remote(ArtworkCandidate(provider: .source, url: url, title: item.title, bundle: item.bundle))
            }
        }
        if best == nil && options.recover && options.canEnhance && !allowExtras { await preferred() }
        if needsBetter(), !item.bundle.isEmpty, !Task.isCancelled, let data = await local(item) {
            let candidate = ArtworkCandidate(provider: .local, url: URL(fileURLWithPath: "/"),
                                              title: item.title, bundle: item.bundle)
            consider(data, candidate, 100, 30 * 86400)
        }
        if needsBetter() && options.canEnhance && options.official {
            for candidate in catalog where candidate.provider == .game { await remote(candidate) }
        }
        guard !Task.isCancelled, generation == epoch else { return nil }
        guard let best else {
            count(key, .missing, nil)
            if !options.offline && options.canEnhance && !noStore {
                cache.put(IconRecord(item: item, ttl: transient ? 60 : 86400), key: key)
            }
            return nil
        }
        let record = best.record
        count(key, record.state, record.provider)
        // A restricted or interrupted lookup must not suppress a later full-quality check.
        if options.canEnhance && !transient {
            cache.put(record, key: key)
            keep(best.result, key: memKey, expires: record.expires)
        } else if record.expires > Date() {
            keep(best.result, key: memKey, expires: min(record.expires, Date().addingTimeInterval(45)))
        }
        return best.result
    }
}
