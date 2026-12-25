//
//  StoreTopWeek.swift
//  Ofuq
//
//  "Most Downloaded This Week" on the Today tab: what Ofuq's subscribers downloaded most in the last 7 days.
//  ofuq-store.com counts the downloads of its catalog (GET /api/app/feed/top, counts only, nobody's name) and
//  this finds those apps in the store's catalog: by bundle id, the Ofuq catalog's copy first, else by name.
//

import Foundation
import Combine

final class StoreTopWeek: ObservableObject {
	static let shared = StoreTopWeek()

	/// Most downloaded first; only apps the store can show.
	@Published private(set) var items: [StoreApp] = []

	private struct _Entry: Decodable {
		let name: String
		let bundleIdentifier: String
		let downloads: Int
	}

	private struct _Answer: Decodable {
		let apps: [_Entry]
	}

	/// Main queue only.
	private var _entries: [_Entry] = []
	private var _loadedAt: Date?
	private var _cancellable: AnyCancellable?

	private init() {
		_cancellable = StoreCatalog.shared.$apps
			.receive(on: DispatchQueue.main)
			.sink { [weak self] apps in
				self?._match(apps)
			}
	}

	/// Read again at most every 30 minutes (the site counts them again every 10).
	func refresh(force: Bool = false) async {
		let due = await MainActor.run { () -> Bool in
			guard !force, let loaded = _loadedAt else { return true }
			return Date().timeIntervalSince(loaded) > 30 * 60
		}
		let link = OfuqLicense.feedURL("top")
		guard due, !link.isEmpty, let url = URL(string: link) else { return }
		let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
		guard
			let result = try? await URLSession.shared.data(for: request),
			(result.1 as? HTTPURLResponse)?.statusCode == 200,
			let answer = try? JSONDecoder().decode(_Answer.self, from: result.0)
		else {
			return
		}
		await MainActor.run {
			_entries = answer.apps
			_loadedAt = Date()
			_match(StoreCatalog.shared.apps)
		}
	}

	private func _match(_ apps: [StoreApp]) {
		guard !_entries.isEmpty, !apps.isEmpty else {
			if !items.isEmpty { items = [] }
			return
		}
		let isOfuq: (StoreApp) -> Bool = { $0.app.currentDownloadUrl?.host?.lowercased() == "ofuq-store.com" }
		var byBundle: [String: StoreApp] = [:]
		var byName: [String: StoreApp] = [:]
		for item in apps {
			if let bundle = item.app.id?.lowercased(), !bundle.isEmpty {
				if let known = byBundle[bundle], isOfuq(known) || !isOfuq(item) {} else { byBundle[bundle] = item }
			}
			let name = item.name.lowercased()
			if let known = byName[name], isOfuq(known) || !isOfuq(item) {} else { byName[name] = item }
		}
		var seen = Set<String>()
		var result: [StoreApp] = []
		for entry in _entries {
			let bundle = entry.bundleIdentifier.lowercased()
			guard
				let item = (bundle.isEmpty ? nil : byBundle[bundle]) ?? byName[entry.name.lowercased()],
				seen.insert(item.id).inserted
			else {
				continue
			}
			result.append(item)
		}
		if result.map(\.id) != items.map(\.id) {
			items = result
		}
	}
}
