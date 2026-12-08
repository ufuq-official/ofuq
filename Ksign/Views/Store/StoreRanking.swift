//
//  StoreRanking.swift
//  Ofuq
//
//  The order of the Browse lists (Search tab): well-known apps first, one entry per app.
//
//  - One entry per app: sources list the same app many times (Instagram, Instagram Rocket, Instagram 350.1,
//    "انستا بلس"…). The top lists show only the newest of them. Search and "Newest" still show every one.
//    It is the same app when the bundle ID is the app's own (com.burbn.instagram) or when the name without
//    version numbers and words like "plus", "++", "mod" is one of the app's names (English or Arabic).
//  - Well-known apps first: the App Store does not publish download counts, so each list has a fixed order
//    of the apps most people download (popular free apps and games worldwide and in Iraq). Apps that are not
//    in the order follow, newest first.
//  - A well-known app always lands in its category (CapCut in Design, Yacine TV in Entertainment, PUBG in
//    Games), even when its source gives no category and its name says nothing.
//
//  To change an order, move the names in the lists at the bottom of this file.
//

import Foundation
import AltSourceKit

enum StoreRanking {
	// MARK: Families

	/// One well-known app: its names (English and the Arabic spellings people use) and its bundle IDs.
	struct Family {
		let key: String
		let categories: [StoreCategory]
		let names: [String]
		let bundleIDs: [String]

		var isGame: Bool { categories.first?.isGame ?? false }
	}

	/// Folded family names (see `baseName`) and bundle IDs, built once.
	private static let _familiesByKey: [String: Family] = Dictionary(
		_families.map { ($0.key, $0) },
		uniquingKeysWith: { first, _ in first }
	)

	private static let _familyByBundleID: [String: String] = {
		var result: [String: String] = [:]
		for family in _families {
			for id in family.bundleIDs where result[id.lowercased()] == nil {
				result[id.lowercased()] = family.key
			}
		}
		return result
	}()

	private struct _Name {
		let key: String
		let text: String
		/// `text` followed by a space, for "starts with this name".
		let prefix: String
		let compact: String
	}

	private static let _names: [_Name] = {
		var result: [_Name] = []
		for family in _families {
			for name in family.names {
				let text = baseName(name)
				guard !text.isEmpty else { continue }
				result.append(_Name(
					key: family.key,
					text: text,
					prefix: text + " ",
					compact: text.replacingOccurrences(of: " ", with: "")
				))
			}
		}
		return result
	}()

	private static let _familyByName: [String: String] = {
		var result: [String: String] = [:]
		for name in _names {
			if result[name.text] == nil { result[name.text] = name.key }
			if result[name.compact] == nil { result[name.compact] = name.key }
		}
		return result
	}()

	static func family(_ key: String) -> Family? {
		_familiesByKey[key]
	}

	/// The well-known app `app` is a copy of, if any.
	static func family(for app: ASRepository.App) -> Family? {
		familyKey(bundleID: app.id, base: baseName(app.currentName)).flatMap { _familiesByKey[$0] }
	}

	/// The key of the well-known app with this bundle ID or base name (see `baseName`). Exact:
	/// "Instagram Rocket" and com.burbn.instagram are Instagram, "Downloader for Instagram" is not.
	static func familyKey(bundleID: String?, base: String) -> String? {
		if let bundleID = bundleID?.lowercased(), !bundleID.isEmpty {
			if let key = _familyByBundleID[bundleID] {
				return key
			}
			// com.burbn.instagram.rocket is still Instagram (never shorter than three parts).
			var parts = bundleID.split(separator: ".")
			while parts.count > 3 {
				parts.removeLast()
				if let key = _familyByBundleID[parts.joined(separator: ".")] {
					return key
				}
			}
		}
		guard !base.isEmpty else { return nil }
		return _familyByName[base] ?? _familyByName[base.replacingOccurrences(of: " ", with: "")]
	}

	/// Looser than `familyKey(bundleID:base:)`, only used to order a list: names that start with a
	/// well-known name ("Instagram Downloader") come right after that app.
	private static func _looseFamily(of base: String, among names: [_Name]) -> String? {
		guard !base.isEmpty else { return nil }
		let compact = base.replacingOccurrences(of: " ", with: "")
		for name in names {
			if name.compact.count >= 4, base.hasPrefix(name.prefix) {
				return name.key
			}
			if name.compact.count >= 6, compact.hasPrefix(name.compact) {
				return name.key
			}
		}
		return nil
	}

	// MARK: Names

	/// Words that only tell versions or copies apart: "Instagram v350 Plus" and "انستا بلس" are Instagram.
	private static let _noiseWords: Set<String> = [
		"ipa", "ios", "iphone", "plus", "tweak", "tweaked", "mod", "modded", "hack", "hacked", "premium",
		"vip", "unlocked", "lrd", "rocket", "beta", "latest", "update", "updated", "official", "app",
		"for", "version",
		"بلس", "مهكر", "معدل", "مطور", "الذهبي", "ذهبي", "جديد", "الجديد", "الجديده", "نسخه", "النسخه",
		"اصدار", "الاصدار", "اخر", "مدفوع", "مجاني", "تطبيق",
	]

	/// The name without version numbers and copy words, folded like the search: "TikTok 41.2 (LRD)" →
	/// "tiktok", "واتساب الذهبي" → "واتساب".
	static func baseName(_ name: String) -> String {
		StoreSearch.words(StoreSearch.fold(name))
			.filter { word in
				if _noiseWords.contains(word) { return false }
				if word.allSatisfy(\.isNumber) { return false }
				// v350, v12
				if word.count > 1, word.first == "v", word.dropFirst().allSatisfy(\.isNumber) { return false }
				return true
			}
			.joined(separator: " ")
	}

	// MARK: Lists

	/// One entry per app, the first one of each (lists are newest first, so the newest).
	static func newestOnly(_ items: [StoreApp]) -> [StoreApp] {
		var seen = Set<String>()
		return items.filter { seen.insert(_identity(of: $0)).inserted }
	}

	/// Well-known apps first, then the remaining entries in their original order.
	static func arrange(_ items: [StoreApp], by order: [String]) -> [StoreApp] {
		guard !order.isEmpty else { return items }

		var position: [String: Int] = [:]
		for (index, key) in order.enumerated() where position[key] == nil {
			position[key] = index
		}
		let names = _names.filter { position[$0.key] != nil }

		let ranked = items.enumerated().map { offset, item -> (rank: Int, offset: Int, item: StoreApp) in
			if let key = item.family, let index = position[key] {
				return (index * 2, offset, item)
			}
			if item.family == nil, let key = _looseFamily(of: item.baseName, among: names), let index = position[key] {
				return (index * 2 + 1, offset, item)
			}
			return (Int.max, offset, item)
		}
		return ranked
			.sorted { lhs, rhs in
				if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
				return lhs.offset < rhs.offset
			}
			.map { $0.item }
	}

	/// What makes two entries the same app in a Browse list.
	private static func _identity(of item: StoreApp) -> String {
		if let family = item.family {
			return "family:" + family
		}
		if !item.baseName.isEmpty {
			return "name:" + item.baseName
		}
		return "id:" + item.id
	}

	// MARK: Orders

	/// Featured / Most Downloaded Apps.
	static let topApps: [String] = [
		"tiktok", "instagram", "whatsapp", "youtube", "capcut", "snapchat", "telegram", "facebook",
		"messenger", "chatgpt", "yacine", "netflix", "shahid", "spotify", "twitter", "threads", "discord",
		"alightmotion", "picsart", "gemini", "cinemana", "vn", "inshot", "deepseek",
	]

	/// Featured / Most Downloaded Games, and the order inside every game category. Popular free games.
	static let topGames: [String] = [
		"pubg", "freefire", "freefiremax", "codm", "roblox", "subwaysurfers", "clashofclans", "clashroyale",
		"brawlstars", "efootball", "fcmobile", "8ballpool", "candycrush", "amongus", "stumbleguys",
		"fortnite", "mobilelegends", "genshin", "hayday", "carparking", "dls", "asphalt", "hillclimb",
		"ludo", "carrom", "pokemongo", "royalmatch", "blockblast", "templerun", "squadbusters",
	]

	/// The order inside each app category. Categories not listed here are newest first.
	static func order(for category: StoreCategory) -> [String] {
		if category.isGame {
			return topGames
		}
		switch category {
		case .social:
			return [
				"instagram", "tiktok", "telegram", "discord", "twitter", "threads", "whatsapp", "snapchat",
				"facebook", "messenger", "whatsappbusiness", "reddit", "pinterest", "signal", "imo", "viber",
				"linkedin", "bluesky", "wechat", "line",
			]
		case .design:
			return [
				"capcut", "alightmotion", "picsart", "vn", "inshot", "lightroom", "canva", "snapseed",
				"facetune", "remini", "videoleap", "photoshop", "kinemaster", "meitu", "prequel", "ulike",
				"b612", "photoroom",
			]
		case .entertainment:
			return [
				"yacine", "bein", "shahid", "netflix", "youtube", "cinemana", "tod", "starzplay", "osn",
				"disney", "primevideo", "watchit", "anghami", "spotify", "youtubemusic", "soundcloud",
				"twitch", "kick", "iptvsmarters", "vlc", "infuse",
			]
		case .ai:
			return [
				"chatgpt", "gemini", "deepseek", "copilot", "grok", "perplexity", "claude", "metaai",
				"characterai", "poe",
			]
		case .productivity:
			return [
				"gmail", "googledrive", "word", "excel", "powerpoint", "office", "googledocs", "googlesheets",
				"notion", "acrobat", "camscanner", "documents", "goodnotes", "notability", "todoist", "evernote",
				"googletranslate",
			]
		case .business:
			return [
				"whatsappbusiness", "teams", "zoom", "outlook", "googlemeet", "slack", "linkedin", "zaincash",
				"fastpay", "qicard", "trello", "asana", "zoho", "webex",
			]
		case .islamic:
			return [
				"quran", "muslimpro", "athan", "quranmajeed", "ayah", "hisnmuslim", "mushaf",
			]
		default:
			return []
		}
	}

	// MARK: Well-known apps

	private static func f(_ key: String, _ categories: [StoreCategory], _ names: [String], _ ids: [String] = []) -> Family {
		Family(key: key, categories: categories, names: names, bundleIDs: ids)
	}

	private static let _families: [Family] = [
		// Social
		f("instagram", [.social], ["instagram", "insta", "انستغرام", "انستقرام", "انستجرام", "انستا"], ["com.burbn.instagram"]),
		f("tiktok", [.social, .entertainment], ["tiktok", "tik tok", "تيك توك", "تيكتوك"], ["com.zhiliaoapp.musically"]),
		f("telegram", [.social], ["telegram", "تيليجرام", "تليجرام", "تلجرام", "تيليغرام", "تلغرام", "تيلجرام"], ["ph.telegra.Telegraph"]),
		f("discord", [.social], ["discord", "ديسكورد", "دسكورد"], ["com.hammerandchisel.discord"]),
		f("twitter", [.social], ["x", "twitter", "تويتر", "اكس"], ["com.atebits.Tweetie2"]),
		f("threads", [.social], ["threads", "ثريدز", "ثريد"], ["com.burbn.barcelona"]),
		f("whatsapp", [.social], ["whatsapp", "whats app", "واتساب", "واتس اب", "وتساب", "واتس"], ["net.whatsapp.WhatsApp"]),
		f("whatsappbusiness", [.business, .social], ["whatsapp business", "واتساب للاعمال", "واتساب بزنس", "واتساب اعمال"], ["net.whatsapp.WhatsAppSMB"]),
		f("snapchat", [.social], ["snapchat", "snap chat", "سناب شات", "سنابشات", "سناب"], ["com.toyopagroup.picaboo"]),
		f("facebook", [.social], ["facebook", "فيسبوك", "فيس بوك"], ["com.facebook.Facebook"]),
		f("messenger", [.social], ["messenger", "ماسنجر", "مسنجر"], ["com.facebook.Messenger"]),
		f("reddit", [.social], ["reddit", "ريديت"], ["com.reddit.Reddit"]),
		f("pinterest", [.social, .design], ["pinterest", "بنترست"], ["pinterest"]),
		f("signal", [.social], ["signal", "signal private messenger"], ["org.whispersystems.signal"]),
		f("imo", [.social], ["imo", "ايمو"]),
		f("viber", [.social], ["viber", "فايبر"], ["com.viber"]),
		f("linkedin", [.social, .business], ["linkedin", "لينكد ان"], ["com.linkedin.LinkedIn"]),
		f("bluesky", [.social], ["bluesky"], ["xyz.blueskyweb.app"]),
		f("wechat", [.social], ["wechat"], ["com.tencent.xin"]),
		f("line", [.social], ["line"], ["jp.naver.line"]),

		// Entertainment
		f("yacine", [.entertainment], ["yacine tv", "yacine", "ياسين تي في", "ياسين تيفي", "ياسين"]),
		f("bein", [.entertainment], ["bein sports", "bein", "bein connect", "بي ان سبورت", "بي ان سبورتس"]),
		f("shahid", [.entertainment], ["shahid", "شاهد"]),
		f("netflix", [.entertainment], ["netflix", "نتفلكس", "نتفليكس"], ["com.netflix.Netflix"]),
		f("youtube", [.entertainment], ["youtube", "يوتيوب"], ["com.google.ios.youtube"]),
		f("youtubemusic", [.entertainment], ["youtube music", "يوتيوب ميوزك"], ["com.google.ios.youtubemusic"]),
		f("cinemana", [.entertainment], ["cinemana", "سينمانا", "سينمانه"], ["com.shabakaty.cinemanaa"]),
		f("cinemanax", [.entertainment], ["cinemana x", "clnemana x", "سينمانا اكس", "سينمانه اكس", "سينمانا x", "سينمانه x"], ["com.foox.cinemanaa.x"]),
		f("tod", [.entertainment], ["tod"]),
		f("starzplay", [.entertainment], ["starzplay", "starz play"]),
		f("osn", [.entertainment], ["osn"]),
		f("disney", [.entertainment], ["disney"]),
		f("primevideo", [.entertainment], ["prime video", "amazon prime video"]),
		f("watchit", [.entertainment], ["watch it", "watchit"]),
		f("anghami", [.entertainment], ["anghami", "انغامي"]),
		f("spotify", [.entertainment], ["spotify", "سبوتيفاي"], ["com.spotify.client"]),
		f("soundcloud", [.entertainment], ["soundcloud"]),
		f("twitch", [.entertainment], ["twitch"], ["tv.twitch"]),
		f("kick", [.entertainment], ["kick"]),
		f("iptvsmarters", [.entertainment], ["iptv smarters", "iptv smarters pro", "smarters"]),
		f("vlc", [.entertainment], ["vlc", "vlc mobile"], ["org.videolan.vlc-ios"]),
		f("infuse", [.entertainment], ["infuse"]),

		// Design
		f("capcut", [.design], ["capcut", "cap cut", "كاب كات", "كابكات", "كاب كت"], ["com.lemon.lvoverseas"]),
		f("alightmotion", [.design], ["alight motion", "alight", "لايت موشن", "اليت موشن", "الايت موشن"], ["com.alightcreative.motion"]),
		f("picsart", [.design], ["picsart", "pics art", "بيكس ارت", "بيكسارت"], ["com.picsart.studio"]),
		f("vn", [.design], ["vn", "vn video editor", "vn editor", "vlog now"], ["com.frontrow.vlog"]),
		f("inshot", [.design], ["inshot", "ان شوت", "انشوت"], ["com.camerasideas.InstaShot"]),
		f("lightroom", [.design], ["lightroom", "adobe lightroom", "لايت روم"], ["com.adobe.lrmobile"]),
		f("canva", [.design], ["canva", "كانفا"], ["com.canva.canvaeditor"]),
		f("snapseed", [.design], ["snapseed", "سناب سيد"], ["com.google.Snapseed"]),
		f("facetune", [.design], ["facetune", "facetune2"]),
		f("remini", [.design], ["remini"]),
		f("videoleap", [.design], ["videoleap"]),
		f("photoshop", [.design], ["photoshop", "photoshop express", "adobe photoshop"]),
		f("kinemaster", [.design], ["kinemaster"]),
		f("meitu", [.design], ["meitu"]),
		f("prequel", [.design], ["prequel"]),
		f("ulike", [.design], ["ulike"]),
		f("b612", [.design], ["b612"]),
		f("photoroom", [.design], ["photoroom"]),

		// AI
		f("chatgpt", [.ai], ["chatgpt", "chat gpt", "شات جي بي تي"], ["com.openai.chat"]),
		f("gemini", [.ai], ["gemini", "google gemini"], ["com.google.gemini"]),
		f("deepseek", [.ai], ["deepseek", "ديب سيك"], ["com.deepseek.chat"]),
		f("copilot", [.ai], ["copilot", "microsoft copilot"], ["com.microsoft.copilot"]),
		f("grok", [.ai], ["grok"], ["ai.x.GrokApp"]),
		f("perplexity", [.ai], ["perplexity"], ["ai.perplexity.app"]),
		f("claude", [.ai], ["claude"], ["com.anthropic.claude"]),
		f("metaai", [.ai], ["meta ai"]),
		f("characterai", [.ai], ["character ai"]),
		f("poe", [.ai], ["poe"]),

		// Productivity
		f("gmail", [.productivity], ["gmail"], ["com.google.Gmail"]),
		f("googledrive", [.productivity], ["google drive"], ["com.google.Drive"]),
		f("word", [.productivity], ["microsoft word", "word"], ["com.microsoft.Office.Word"]),
		f("excel", [.productivity], ["microsoft excel", "excel"], ["com.microsoft.Office.Excel"]),
		f("powerpoint", [.productivity], ["microsoft powerpoint", "powerpoint"], ["com.microsoft.Office.Powerpoint"]),
		f("office", [.productivity], ["microsoft office", "office"]),
		f("googledocs", [.productivity], ["google docs"]),
		f("googlesheets", [.productivity], ["google sheets"]),
		f("notion", [.productivity], ["notion"], ["notion.id"]),
		f("acrobat", [.productivity], ["adobe acrobat", "adobe acrobat reader", "acrobat reader"]),
		f("camscanner", [.productivity], ["camscanner"]),
		f("documents", [.productivity], ["documents", "documents by readdle"]),
		f("goodnotes", [.productivity], ["goodnotes"]),
		f("notability", [.productivity], ["notability"]),
		f("todoist", [.productivity], ["todoist"]),
		f("evernote", [.productivity], ["evernote"]),
		f("googletranslate", [.productivity], ["google translate"]),

		// Enterprise
		f("teams", [.business], ["microsoft teams", "teams"], ["com.microsoft.skype.teams"]),
		f("zoom", [.business], ["zoom", "zoom workplace"], ["us.zoom.videomeetings"]),
		f("outlook", [.business], ["microsoft outlook", "outlook"], ["com.microsoft.Office.Outlook"]),
		f("googlemeet", [.business], ["google meet"]),
		f("slack", [.business], ["slack"], ["com.tinyspeck.chatlyio"]),
		f("zaincash", [.business], ["zain cash", "zaincash", "زين كاش"]),
		f("fastpay", [.business], ["fastpay", "fast pay", "فاست باي"]),
		f("qicard", [.business], ["superqi", "super qi", "qi card", "qi services", "كي كارد"]),
		f("trello", [.business], ["trello"]),
		f("asana", [.business], ["asana"]),
		f("zoho", [.business], ["zoho"]),
		f("webex", [.business], ["webex"]),

		// Islamic
		f("quran", [.islamic], ["quran", "holy quran", "the holy quran", "القران", "القران الكريم"]),
		f("muslimpro", [.islamic], ["muslim pro"]),
		f("athan", [.islamic], ["athan", "athan pro", "الاذان"]),
		f("quranmajeed", [.islamic], ["quran majeed"]),
		f("ayah", [.islamic], ["ayah", "ayah quran"]),
		f("hisnmuslim", [.islamic], ["hisn al muslim", "hisnul muslim", "حصن المسلم"]),
		f("mushaf", [.islamic], ["mushaf", "المصحف"]),

		// Games
		f("pubg", [.action], ["pubg mobile", "pubg", "ببجي", "ببجي موبايل"], ["com.tencent.ig"]),
		f("freefire", [.action], ["free fire", "garena free fire", "فري فاير"], ["com.dts.freefireth"]),
		f("freefiremax", [.action], ["free fire max", "garena free fire max", "فري فاير ماكس"], ["com.dts.freefiremax"]),
		f("codm", [.action], ["call of duty mobile", "call of duty", "cod mobile", "كول اوف ديوتي"], ["com.activision.callofduty.shooter"]),
		f("roblox", [.adventure], ["roblox", "روبلوكس"], ["com.roblox.robloxmobile"]),
		f("subwaysurfers", [.action], ["subway surfers", "صب واي"], ["com.kiloo.subwaysurfers"]),
		f("clashofclans", [.strategy], ["clash of clans", "كلاش اوف كلانس", "كلاش"], ["com.supercell.magic"]),
		f("clashroyale", [.strategy], ["clash royale", "كلاش رويال"], ["com.supercell.scroll"]),
		f("brawlstars", [.action], ["brawl stars", "براول ستارز"], ["com.supercell.laser"]),
		f("efootball", [.sports], ["efootball", "pes", "بيس"], ["jp.konami.pesam"]),
		f("fcmobile", [.sports], ["ea sports fc mobile", "fc mobile", "fifa mobile", "فيفا"]),
		f("8ballpool", [.billiards], ["8 ball pool", "8ball pool"], ["com.miniclip.8ballpoolmult"]),
		f("candycrush", [.puzzle], ["candy crush saga", "candy crush"]),
		f("amongus", [.adventure], ["among us"], ["com.innersloth.amongus"]),
		f("stumbleguys", [.action], ["stumble guys"]),
		f("fortnite", [.action], ["fortnite"]),
		f("mobilelegends", [.strategy], ["mobile legends", "mobile legends bang bang"]),
		f("genshin", [.adventure], ["genshin impact"]),
		f("hayday", [.adventure], ["hay day"], ["com.supercell.soil"]),
		f("carparking", [.racing], ["car parking multiplayer", "car parking"]),
		f("dls", [.sports], ["dream league soccer"]),
		f("asphalt", [.racing], ["asphalt", "asphalt legends", "asphalt legends unite"]),
		f("hillclimb", [.racing], ["hill climb racing"]),
		f("ludo", [.puzzle], ["ludo king", "ludo star", "لودو"]),
		f("carrom", [.billiards], ["carrom pool"]),
		f("pokemongo", [.adventure], ["pokemon go"]),
		f("royalmatch", [.puzzle], ["royal match"]),
		f("blockblast", [.puzzle], ["block blast"]),
		f("templerun", [.action], ["temple run"]),
		f("squadbusters", [.action], ["squad busters"]),
	]
}
