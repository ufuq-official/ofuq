import Foundation

enum IconState: String, Codable { case valid, recovered, low, missing }

struct IconRecord: Codable, Sendable {
    let scope, itemID, bundle, version: String
    let original, selected: String?
    let provider: IconProvider?
    let width, height, confidence: Int
    let checked, expires: Date
    let state: IconState
    let data: Data?

    init(item: IconIdentity, selected: URL? = nil, provider: IconProvider? = nil, width: Int = 0,
         height: Int = 0, confidence: Int = 0, state: IconState = .missing,
         data: Data? = nil, ttl: TimeInterval = 86400, now: Date = Date()) {
        scope = item.scope
        itemID = item.itemID
        bundle = item.bundle
        version = item.version
        // Do not persist credentials, signed query strings, or local paths.
        func publicURL(_ url: URL?) -> String? {
            guard let url, IconAddress.allowed(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            parts.query = nil
            parts.fragment = nil
            return parts.string
        }
        original = publicURL(item.urls.first)
        self.selected = publicURL(selected)
        self.provider = provider
        self.width = width
        self.height = height
        self.confidence = confidence
        self.state = state
        self.data = data
        checked = now
        expires = now.addingTimeInterval(min(ttl, state == .missing ? 86400 : 30 * 86400))
    }
}

/// Actor-isolated by IconResolver. Each atomic file contains the bytes and their metadata,
/// so a crash cannot associate a previous image with a newer decision.
final class IconCache {
    private let directory: URL
    private let capacity: Int
    private let fm = FileManager.default
    private struct Access { let size: Int; var date: Date }
    private var index: [String: Access] = [:]
    private(set) var bytes = 0
    private var scanned = false

    init(directory: URL, capacity: Int = 250 * 1024 * 1024) {
        self.directory = directory
        self.capacity = capacity
    }

    private func scan() {
        guard !scanned else { return }
        scanned = true
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        for file in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? [] {
            guard ["hit", "miss"].contains(file.pathExtension),
                  let attributes = try? file.resourceValues(forKeys: keys),
                  attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                  let size = attributes.fileSize else { continue }
            index[file.lastPathComponent] = Access(size: size, date: attributes.contentModificationDate ?? .distantPast)
            bytes += size
        }
        trim()
    }

    private func trim() {
        guard bytes > capacity else { return }
        for (name, _) in index.sorted(by: { $0.value.date < $1.value.date }) {
            remove(name)
            if bytes <= capacity * 95 / 100 { break }
        }
    }

    private func remove(_ name: String) {
        guard let access = index.removeValue(forKey: name) else { return }
        bytes -= access.size
        try? fm.removeItem(at: directory.appendingPathComponent(name))
    }

    func read(_ key: String, now: Date = Date()) -> IconRecord? {
        scan()
        for ext in [".hit", ".miss"] {
            let name = key + ext
            guard let access = index[name] else { continue }
            let url = directory.appendingPathComponent(name)
            guard access.size <= IconTransport.maxBytes + 65536, let data = try? Data(contentsOf: url),
                  let record = try? PropertyListDecoder().decode(IconRecord.self, from: data),
                  record.expires > now else { remove(name); continue }
            index[name]?.date = now
            try? fm.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
            return record
        }
        return nil
    }

    func put(_ record: IconRecord, key: String) {
        guard record.expires > record.checked, !key.isEmpty, key.count <= 128,
              key.allSatisfy({ $0.isHexDigit }), record.data?.count ?? 0 <= IconTransport.maxBytes else { return }
        scan()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let encoded = try? encoder.encode(record), encoded.count <= capacity else { return }
        let name = key + (record.state == .missing ? ".miss" : ".hit")
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoded.write(to: directory.appendingPathComponent(name), options: .atomic)
            bytes -= index[name]?.size ?? 0
            bytes += encoded.count
            index[name] = Access(size: encoded.count, date: Date())
            remove(key + (record.state == .missing ? ".hit" : ".miss"))
            trim()
        } catch { /* A full disk must not prevent display. */ }
    }

    func size() -> Int { scan(); return bytes }
    func clear(missingOnly: Bool) {
        scan()
        for name in Array(index.keys) where !missingOnly || name.hasSuffix(".miss") { remove(name) }
    }
}
