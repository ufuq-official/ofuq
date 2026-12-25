import Foundation

enum IconProvider: String, Codable, CaseIterable {
    case custom, official, apple, source, local, game
}

enum GamePlatform: String, Codable, CaseIterable {
    case psp, playStation, ps2, ds, ds3, gameBoy, gba, n64, snes, nes, sega

    static func detect(_ value: String) -> Self? {
        let text = " " + IconName.clean(value) + " "
        let names: [(Self, [String])] = [
            (.psp, ["psp", "playstation portable"]), (.ps2, ["ps2", "playstation 2"]),
            (.playStation, ["ps1", "psx", "playstation"]), (.ds3, ["nintendo 3ds", "3ds"]),
            (.ds, ["nintendo ds", "nds"]), (.gba, ["gba", "game boy advance", "gameboy advance"]),
            (.gameBoy, ["game boy", "gameboy", "gb"]), (.n64, ["nintendo 64", "n64"]),
            (.snes, ["snes", "super nintendo"]), (.nes, ["nes", "nintendo entertainment system"]),
            (.sega, ["sega", "genesis", "mega drive"])
        ]
        return names.first { entry in entry.1.contains { text.contains(" " + $0 + " ") } }?.0
    }
}

enum IconName {
    private static let replacements: [(String, String)] = [
        (#"(?i)(?:https?://|t\.me/|@)\S+"#, " "),
        (#"(?i)\.ipa\b|\bv\d+(?:\.\d+)*\b|\b\d+(?:\.\d+){1,4}\b"#, " "),
        (#"\b(?:download|ipa|latest|تحميل|مجاني|مجانا|رایگان)\b"#, " "),
        ("+", " plus ")
    ]
    // Only editorial aliases can grant identity. Names supplied by remote feeds are not trusted aliases.
    private static let aliases = [
        "خداي جنگ زنجير هاي اليمپوس": "god of war chains of olympus",
        "خداي جنگ زنجيرهاي المپوس": "god of war chains of olympus",
        "خداي جنگ روح اسپارتا": "god of war ghost of sparta",
        "سينمانه": "cinemana", "سينمانا": "cinemana", "سينمانا اكس": "cinemana x",
        "سينمانه اكس": "cinemana x", "clnemana x": "cinemana x",
        "انستغرام": "instagram", "انستقرام": "instagram", "انستكرام": "instagram",
        "تيك توك": "tiktok", "واتساب": "whatsapp", "واتس اب": "whatsapp", "افق": "ofuq"
    ]
    static func clean(_ input: String) -> String {
        let text = input.prefix(300).lowercased().folding(options: [.widthInsensitive, .diacriticInsensitive], locale: nil)
        var normalized = ""
        for letter in text {
            switch letter {
            case "ك", "ک": normalized.append("ك")
            case "ى", "ی": normalized.append("ي")
            case "أ", "إ", "آ", "ٱ": normalized.append("ا")
            case "ة": normalized.append("ه")
            case "ـ", "\u{200C}", "\u{200D}": continue
            default:
                if letter.isNumber, let digit = letter.wholeNumberValue { normalized += String(digit) }
                else { normalized.append(letter) }
            }
        }
        for (pattern, replacement) in replacements {
            normalized = normalized.replacingOccurrences(of: pattern, with: replacement,
                                                         options: pattern == "+" ? [] : .regularExpression)
        }
        let words = normalized.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let key = words.joined(separator: " ")
        return aliases[key] ?? key
    }

    static func variants(_ title: String) -> [String] {
        let markers: Set<String> = ["plus", "pro", "gold", "premium", "lite", "x", "vip", "mod", "modified",
                                     "tweaked", "dl", "dark", "rocket", "ipa", "بلس", "ذهبي", "برو", "معدل", "مهكر"]
        return title.split(separator: " ").map(String.init).filter { markers.contains($0) }
    }
}

struct IconIdentity: Sendable, Hashable {
    let scope: String
    let itemID: String
    let bundle: String
    let storeID: Int64?
    let title: String
    let developer: String
    let version: String
    let game: Bool
    let platform: GamePlatform?
    let urls: [URL]

    init(scope: String, itemID: String, bundle: String, storeID: Int64? = nil, title: String,
         developer: String = "", version: String = "", game: Bool = false, platform: String = "", urls: [URL] = []) {
        self.scope = scope
        self.itemID = itemID
        self.bundle = bundle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.storeID = storeID
        self.title = IconName.clean(title)
        self.developer = developer.isEmpty ? "" : IconName.clean(developer)
        self.version = version
        let knownPSP = ["com.msssh.gowchains", "com.msssh.gowsparta"].contains(self.bundle)
        self.platform = platform.isEmpty && knownPSP ? .psp : GamePlatform.detect(platform.isEmpty ? bundle : platform)
        self.game = game || self.platform != nil
        self.urls = urls
    }
}

struct ArtworkCandidate: Sendable {
    let provider: IconProvider
    let url: URL
    var title: String
    var bundle: String
    var storeID: Int64? = nil
    var developers: [String] = []
    var platform: GamePlatform? = nil
    var game: Bool? = nil
    var edition: String? = nil
    var storePage: URL? = nil
    var mayStore = true
}

enum IconMatching {
    static let automatic = 90
    static let review = 75

    static func score(_ item: IconIdentity, _ candidate: ArtworkCandidate) -> Int {
        let name = IconName.clean(candidate.title)
        guard !name.isEmpty, !item.title.isEmpty, IconName.variants(item.title) == IconName.variants(name) else { return 0 }
        let sameName = name == item.title
        let sameBundle = !item.bundle.isEmpty && item.bundle == candidate.bundle.lowercased()
        let sameStore = item.storeID != nil && item.storeID == candidate.storeID
        if let id = item.storeID, let other = candidate.storeID, id != other { return 0 }
        if let game = candidate.game, game != item.game { return 0 }
        if let edition = candidate.edition, edition != item.version { return 0 }
        if item.platform != nil || candidate.platform != nil || candidate.provider == .game {
            guard sameName, let device = item.platform, device == candidate.platform else { return 0 }
        }
        // Some feeds reuse an official bundle for several different mods.
        guard sameName else { return sameBundle || sameStore ? 78 : 0 }
        if !item.bundle.isEmpty && !candidate.bundle.isEmpty && !sameBundle { return 0 }
        if sameBundle || sameStore { return 100 }
        let knownDeveloper = !["", "unknown", "n a", "none", "غير معروف"].contains(item.developer)
        if knownDeveloper && candidate.developers.map(IconName.clean).contains(item.developer) { return 95 }
        if candidate.provider == .game && candidate.platform != nil && candidate.edition != nil { return 90 }
        return 45
    }
}

/// Editorial decisions are keyed by complete identities, never by a substring from an untrusted feed.
enum IconCatalog {
    private static let base = "https://raw.githubusercontent.com/ufuq-official/ipa/main/icons/"
    private static func entry(_ provider: IconProvider, _ name: String, _ bundle: String, _ file: String,
                              platform: GamePlatform? = nil, edition: String? = nil) -> ArtworkCandidate {
        ArtworkCandidate(provider: provider, url: URL(string: base + file + ".png")!,
                         title: name, bundle: bundle, platform: platform, edition: edition)
    }
    static let approved: [ArtworkCandidate] = [
        entry(.custom, "ofuqgram", "com.burbn.ofuqgram", "ofuqgram"),
        entry(.official, "Cinemana", "com.shabakaty.cinemanaa", "cinemana"),
        entry(.official, "Cinemana X", "com.foox.cinemanaa.x", "com-foox-cinemanaa-x-87a16b9c"),
        entry(.official, "HiTV", "com.hitv.com", "hitv"),
        entry(.official, "HiTV PRO", "com.cinee.trend1", "hitv-pro"),
        entry(.game, "God of War: Chains of Olympus", "com.msssh.gowchains", "com-msssh-gowchains-3457f835", platform: .psp, edition: "1"),
        entry(.game, "God of War: Ghost of Sparta", "com.msssh.gowsparta", "com-msssh-gowsparta-187f0542", platform: .psp, edition: "1"),
        // Reviewed PSP editions from the second feed. Never infer this relationship by title alone.
        entry(.game, "God of War: Chains of Olympus", "com.ikiraplus-psp.godofwarchainsofolympus",
              "com-msssh-gowchains-3457f835", platform: .psp, edition: "1.0.0"),
        entry(.game, "God of War: Ghost of Sparta", "com.ikiraplus-psp.godofwarghostofsparta",
              "com-msssh-gowsparta-187f0542", platform: .psp, edition: "1.0.0")
    ]
    static func choices(for item: IconIdentity) -> [ArtworkCandidate] {
        approved.filter { !$0.bundle.isEmpty && $0.bundle.lowercased() == item.bundle }
    }

    // No Apple promotional art is licensed by default. Only add independently cleared
    // track IDs here. A source-supplied ID cannot turn on this provider.
    static let appleEnabled = false
    static let licensedTracks: Set<Int64> = []
}
