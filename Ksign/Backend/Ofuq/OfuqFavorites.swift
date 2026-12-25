//
//  OfuqFavorites.swift
//  Ofuq
//
//  Favorite apps of the store: the heart on an app's page. A favorite that gets a newer version than the
//  one the user last saw is marked "New" in Favorites, and Ofuq sends a notification for it (see
//  OfuqBackgroundRefresh). Saved on this iPhone only.
//

import Foundation
import Combine
import AltSourceKit

final class OfuqFavorites: ObservableObject {
	static let shared = OfuqFavorites()

	struct Entry: Codable, Hashable {
		/// The bundle ID the store lists the app under.
		var storeID: String
		/// See StoreSearch.normalizedName: sources give one bundle ID to different apps.
		var storeName: String
		var name: String
		var iconURL: URL?
		/// The newest version the user saw (on its page, or when it was added).
		var seenVersion: String?
		var seenBuild: String?
		/// The newest version a notification was sent for.
		var notifiedVersion: String?
		var addedAt: Date
	}

	@Published private(set) var entries: [String: Entry] = [:]
	/// The favorites found in the store, newest first.
	@Published private(set) var items: [StoreApp] = []
	/// Keys of the favorites with a version newer than the one the user saw.
	@Published private(set) var newKeys: Set<String> = []

	private var _cancellable: AnyCancellable?
	private let _fileURL: URL = {
		let directory = URL.applicationSupportDirectory.appendingPathComponent("Ofuq", isDirectory: true)
		try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		return directory.appendingPathComponent("favorites.json")
	}()

	private init() {
		_load()
		_cancellable = StoreCatalog.shared.$apps
			.debounce(for: .milliseconds(800), scheduler: DispatchQueue.main)
			.sink { [weak self] apps in self?._recompute(with: apps) }
	}

	// MARK: Public

	static func key(for app: ASRepository.App) -> String? {
		guard let id = app.id, !id.isEmpty else { return nil }
		return id + "\u{1}" + StoreSearch.normalizedName(app.currentName)
	}

	func isFavorite(_ app: ASRepository.App) -> Bool {
		Self.key(for: app).map { entries[$0] != nil } ?? false
	}

	func isNew(_ app: ASRepository.App) -> Bool {
		Self.key(for: app).map { newKeys.contains($0) } ?? false
	}

	/// Main queue only.
	func toggle(_ app: ASRepository.App) {
		guard let key = Self.key(for: app), let id = app.id else { return }
		if entries[key] != nil {
			entries[key] = nil
		} else {
			entries[key] = Entry(
				storeID: id,
				storeName: StoreSearch.normalizedName(app.currentName),
				name: app.currentName,
				iconURL: app.iconURL,
				seenVersion: app.currentVersion,
				seenBuild: app.currentBuild,
				notifiedVersion: app.currentVersion,
				addedAt: Date()
			)
		}
		_save()
		_recompute(with: StoreCatalog.shared.apps)
	}

	/// The user opened the app's page: its newest version is seen. Main queue only.
	func markSeen(_ app: ASRepository.App) {
		guard let key = Self.key(for: app), var entry = entries[key] else { return }
		guard entry.seenVersion != app.currentVersion || entry.seenBuild != app.currentBuild else { return }
		entry.seenVersion = app.currentVersion
		entry.seenBuild = app.currentBuild
		entry.notifiedVersion = app.currentVersion
		entries[key] = entry
		_save()
		_recompute(with: StoreCatalog.shared.apps)
	}

	/// Favorites with a new version no notification was sent for yet; marks them notified. Main queue only.
	func takeUnnotified() -> [StoreApp] {
		var result: [StoreApp] = []
		for item in items {
			guard
				let key = Self.key(for: item.app),
				newKeys.contains(key),
				var entry = entries[key],
				let version = item.app.currentVersion,
				entry.notifiedVersion != version
			else {
				continue
			}
			entry.notifiedVersion = version
			entries[key] = entry
			result.append(item)
		}
		if !result.isEmpty {
			_save()
		}
		return result
	}

	// MARK: Matching

	private func _recompute(with apps: [StoreApp]) {
		guard !entries.isEmpty else {
			if !items.isEmpty { items = [] }
			if !newKeys.isEmpty { newKeys = [] }
			return
		}

		// The newest copy of each favorite.
		var best: [String: StoreApp] = [:]
		for item in apps {
			guard let key = Self.key(for: item.app), entries[key] != nil else { continue }
			if let current = best[key] {
				let order = OfuqVersion.compare(
					item.app.currentVersion ?? "", build: item.app.currentBuild,
					to: current.app.currentVersion ?? "", toBuild: current.app.currentBuild
				)
				if order == .orderedDescending {
					best[key] = item
				}
			} else {
				best[key] = item
			}
		}

		var fresh = Set<String>()
		for (key, item) in best {
			guard let entry = entries[key], let version = item.app.currentVersion, !version.isEmpty else { continue }
			if let seen = entry.seenVersion, !seen.isEmpty {
				if OfuqVersion.isNewer(version, build: item.app.currentBuild, than: seen, installedBuild: entry.seenBuild) {
					fresh.insert(key)
				}
			}
		}

		let sorted = best.values.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
		if sorted.map(\.id) != items.map(\.id) {
			items = sorted
		}
		if fresh != newKeys {
			newKeys = fresh
		}
	}

	// MARK: File

	private func _load() {
		guard
			let data = try? Data(contentsOf: _fileURL),
			let decoded = try? JSONDecoder().decode([String: Entry].self, from: data)
		else {
			return
		}
		entries = decoded
	}

	private func _save() {
		let snapshot = entries
		let url = _fileURL
		DispatchQueue.global(qos: .utility).async {
			guard let data = try? JSONEncoder().encode(snapshot) else { return }
			try? data.write(to: url, options: [.atomic])
		}
	}
}
