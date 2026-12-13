import Foundation
import Network
import CoreData
import CryptoKit
import AltSourceKit

enum IconPreference {
    static let recovery = "Ofuq.icons.recover"
    static let improve = "Ofuq.icons.improve"
    static let official = "Ofuq.icons.official"
    static let hd = "Ofuq.icons.hd"
    static let wifi = "Ofuq.icons.wifi"
    static let revision = "Ofuq.icons.revision"

    static func options() -> IconOptions {
        let defaults = UserDefaults.standard
        func flag(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
        return IconOptions(recover: flag(recovery), improve: flag(improve), official: flag(official),
                           hd: flag(hd), wifiOnly: defaults.bool(forKey: wifi))
    }
}

/// Copy only the row's metadata, never the repository or Core Data objects, into a task.
struct IconInput: Hashable, Sendable {
    let scope, identifier, bundle, title, developer, edition, platform: String
    let storeID: Int64?
    let game: Bool
    let urls: [URL]
    let logo: Bool

    init(_ app: ASRepository.App, _ source: ASRepository, game: Bool? = nil) {
        scope = source.artworkScope ?? source.id ?? source.name ?? app.uuid.uuidString
        identifier = app.artworkItemID ?? app.currentDownloadUrl?.absoluteString ?? app.artworkBundleID ?? app.uuid.uuidString
        bundle = app.artworkBundleID ?? app.id ?? ""
        title = app.currentName
        developer = app.developer ?? ""
        edition = app.currentVersion ?? ""
        platform = app.artworkPlatform ?? ""
        storeID = app.artworkStoreID
        self.game = (game ?? StoreCategory.classify(app).isGame) || app.category?.contains("ألعاب") == true
        urls = [app.iconURL].compactMap { $0 } + app.alternateIconURLs
        logo = false
    }

    init(logo url: URL?) {
        scope = "source-logo"
        identifier = url?.absoluteString ?? "none"
        bundle = ""
        title = "Source"
        developer = ""
        edition = ""
        platform = ""
        storeID = nil
        game = false
        urls = [url].compactMap { $0 }
        logo = true
    }
}

actor SmartIconService {
    static let shared = SmartIconService()
    private let resolver: IconResolver
    private let queue = IconRequestQueue<IconResult>()
    private let monitor = NWPathMonitor()
    private var path: NWPath?

    private init() {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OfuqSmartIcons", isDirectory: true)
        resolver = IconResolver(cache: IconCache(directory: folder), http: IconHTTP(),
                                decode: { IconValidator.decode($0, target: $1) },
                                local: { await Self.importedIcon($0) })
        Task { await self.startMonitor() }
    }

    private func startMonitor() {
        monitor.pathUpdateHandler = { [weak self] path in Task { await self?.changed(path) } }
        monitor.start(queue: DispatchQueue(label: "ofuq.artwork.network"))
    }

    private func changed(_ path: NWPath) {
        defer { self.path = path }
        guard path.status == .satisfied else { return }
        let wifiBecameAvailable = path.usesInterfaceType(.wifi) && self.path?.usesInterfaceType(.wifi) != true
        if (self.path != nil && self.path?.status != .satisfied) || (wifiBecameAvailable && IconPreference.options().wifiOnly) {
            UserDefaults.standard.set(UUID().uuidString, forKey: IconPreference.revision)
        }
    }

    private static func digest(_ values: [String]) -> String {
        let encoded = values.map { String($0.utf8.count) + ":" + $0 }.joined()
        return SHA256.hash(data: Data(encoded.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func image(_ input: IconInput, large: Bool = false, nearby: Bool = false,
               preview: IconResolver.Preview? = nil) async -> IconResult? {
        guard !Task.isCancelled else { return nil }
        var options = IconPreference.options()
        options.offline = path.map { $0.status != .satisfied } ?? false
        options.canEnhance = !options.wifiOnly || path?.usesInterfaceType(.wifi) == true
        if input.logo { options.official = false }
        let item = IconIdentity(scope: Self.digest([input.scope]), itemID: Self.digest([input.identifier]),
                                bundle: input.bundle, storeID: input.storeID, title: input.title,
                                developer: input.developer, version: input.edition, game: input.game,
                                platform: input.platform, urls: input.urls)
        let catalog = IconCatalog.choices(for: item).map { $0.url.absoluteString }
        let fields = ["v1", item.scope, item.itemID, item.bundle, String(item.storeID ?? 0), input.title,
                      input.developer, item.version, input.platform, String(item.game), options.policy]
        let key = Self.digest(fields + item.urls.map(\.absoluteString) + catalog)
        let target = options.hd ? (large ? 768 : 256) : 192
        let policy = options
        let request = key + "-\(target)-\(options.canEnhance)-\(options.offline)"
        return await queue.load(request, nearby: nearby) { [resolver] in
            await resolver.resolve(item, key: key, options: policy, target: target, preview: preview)
        }
    }

    func diagnostics() async -> IconDiagnostics { await resolver.snapshot() }
    func clear(missingOnly: Bool) async { await resolver.clear(missingOnly: missingOnly) }

    /// Use only icons that the existing importer extracted. Never fetch or unpack an IPA for a thumbnail.
    private static func importedIcon(_ item: IconIdentity) async -> Data? {
        guard !item.bundle.isEmpty, !item.title.isEmpty, !item.version.isEmpty else { return nil }
        return await Storage.shared.container.performBackgroundTask { context -> Data? in
            for entity in ["Imported", "Signed"] {
                let request = NSFetchRequest<NSManagedObject>(entityName: entity)
                request.predicate = NSPredicate(format: "identifier ==[c] %@ AND version == %@", item.bundle, item.version)
                request.fetchLimit = 8
                for record in (try? context.fetch(request)) ?? [] {
                    guard let app = record as? AppInfoPresentable, IconName.clean(app.name ?? "") == item.title,
                          let icon = app.icon, !icon.isEmpty, (icon as NSString).lastPathComponent == icon,
                          let root = Storage.shared.getUuidDirectory(for: app)?.resolvingSymlinksInPath(),
                          let directory = Storage.shared.getAppDirectory(for: app)?.resolvingSymlinksInPath(),
                          directory.path.hasPrefix(root.path + "/") else { continue }
                    let url = directory.appendingPathComponent(icon).resolvingSymlinksInPath()
                    guard url.path.hasPrefix(directory.path + "/"),
                          let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                          info.isRegularFile == true, let size = info.fileSize, size <= IconTransport.maxBytes,
                          let data = try? Data(contentsOf: url) else { continue }
                    return data
                }
            }
            return nil
        }
    }
}
