//
//  DownloadStore.swift
//  Ofuq
//
//  Downloads in parts are kept on disk while they run (Application Support/Ofuq/Downloads): the file and
//  what each part already has. A download that was paused, lost its network, was handed to iOS in the
//  background, or whose app was closed, continues from there instead of starting over.
//
//  The temporary folder is emptied at every launch (AppDelegate), so nothing is kept there.
//

import Foundation

/// What is kept of a download in parts.
struct SavedDownload: Codable {
	/// What the store needs to sign and install the app once it is downloaded, after a relaunch.
	struct StoreInstall: Codable {
		var bundleID: String?
		var certificateUUID: String
		var replacing: String?
	}

	var id: String
	var url: URL
	var fileName: String
	var total: Int64
	/// ETag or Last-Modified: the download only continues the same file.
	var validator: String?
	var ranges: [SegmentedTransfer.Range]
	var usesBrowserUserAgent: Bool
	var expectedSize: Int64?
	var expectedSHA256: String?
	var displayName: String?
	var store: StoreInstall?
	/// Paused by the user: stays paused after a relaunch. Otherwise it continues by itself.
	var isPausedByUser: Bool = false
	var savedAt: Date = Date()

	var received: Int64 {
		ranges.reduce(0) { $0 + max(0, min($1.received, $1.end - $1.start + 1)) }
	}

	var isComplete: Bool {
		!ranges.isEmpty && ranges.allSatisfy { $0.remaining <= 0 }
	}
}

enum DownloadStore {
	static let directory: URL = {
		let url = URL.applicationSupportDirectory
			.appendingPathComponent("Ofuq", isDirectory: true)
			.appendingPathComponent("Downloads", isDirectory: true)
		try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
		// Not worth an iCloud backup: it is downloaded again if lost.
		var values = URLResourceValues()
		values.isExcludedFromBackup = true
		var mutable = url
		try? mutable.setResourceValues(values)
		return url
	}()

	private static let _lock = NSLock()

	private static func _key(_ id: String) -> String { id.md5 }

	/// Where the file of a download in parts is written.
	static func partURL(for id: String) -> URL {
		directory.appendingPathComponent(_key(id) + ".part")
	}

	private static func _stateURL(for id: String) -> URL {
		directory.appendingPathComponent(_key(id) + ".json")
	}

	/// Safe from any queue.
	static func save(_ saved: SavedDownload) {
		var saved = saved
		saved.savedAt = Date()
		guard let data = try? JSONEncoder().encode(saved) else { return }
		_lock.lock()
		defer { _lock.unlock() }
		// The link can hold this device's session: readable only after the first unlock.
		try? data.write(
			to: _stateURL(for: saved.id),
			options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
		)
	}

	static func load(_ id: String) -> SavedDownload? {
		_lock.lock()
		defer { _lock.unlock() }
		guard let data = try? Data(contentsOf: _stateURL(for: id)) else { return nil }
		return try? JSONDecoder().decode(SavedDownload.self, from: data)
	}

	/// Every kept download whose file is still there.
	static func all() -> [SavedDownload] {
		_lock.lock()
		defer { _lock.unlock() }
		let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
		return files
			.filter { $0.pathExtension == "json" }
			.compactMap { url -> SavedDownload? in
				guard
					let data = try? Data(contentsOf: url),
					let saved = try? JSONDecoder().decode(SavedDownload.self, from: data)
				else {
					try? FileManager.default.removeItem(at: url)
					return nil
				}
				guard FileManager.default.fileExists(atPath: partURL(for: saved.id).path) else {
					try? FileManager.default.removeItem(at: url)
					return nil
				}
				return saved
			}
			.sorted { $0.savedAt < $1.savedAt }
	}

	/// Forgets a download and deletes its file. Safe from any queue.
	static func remove(_ id: String) {
		_lock.lock()
		defer { _lock.unlock() }
		try? FileManager.default.removeItem(at: _stateURL(for: id))
		try? FileManager.default.removeItem(at: partURL(for: id))
	}

	/// Forgets a download whose file was moved away (it was opened).
	static func forget(_ id: String) {
		_lock.lock()
		defer { _lock.unlock() }
		try? FileManager.default.removeItem(at: _stateURL(for: id))
	}

	/// Bytes kept by unfinished downloads (Settings > Storage).
	static func size() -> Int64 {
		let files = (try? FileManager.default.contentsOfDirectory(
			at: directory,
			includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]
		)) ?? []
		return files.reduce(0) { total, url in
			let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
			return total + Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
		}
	}
}
