//
//  DownloadStore.swift
//  Ofuq
//
//  Unfinished downloads kept on disk, so a download continues from where it stopped after Ofuq was closed
//  (by iOS in the background, or by the user) instead of starting again from zero. For each download:
//  `<key>.part` holds the bytes received so far, each at its place in the file (written by SegmentedTransfer),
//  and `<key>.json` what it is: the link, the size, what each part received, and what the store does with
//  the app once it is downloaded.
//
//  It lives in Application Support: the temporary folder is emptied at every launch (see AppDelegate).
//

import Foundation

enum DownloadStore {
	/// The store signs the app with this certificate and installs it once downloaded (see StoreInstaller).
	struct InstallContext: Codable, Equatable {
		let bundleID: String?
		let certificateUUID: String
	}

	struct Record: Codable {
		let id: String
		let url: URL
		let usesBrowserUserAgent: Bool
		let plan: SegmentedTransfer.Plan
		var parts: [SegmentedTransfer.PartState]
		var install: InstallContext?
		/// Paused by the user: stays paused when Ofuq is opened again (nil for older records).
		var isPaused: Bool? = nil
		var saved: Date
	}

	private static let _lock = NSLock()
	/// The download that may save each id. A late save from a download that was cancelled (or from an
	/// older download of the same app) is ignored, so it never comes back at the next launch.
	private static var _owners: [String: UUID] = [:]
	private static var _installs: [String: InstallContext] = [:]
	private static var _paused = Set<String>()

	static let directory: URL = {
		var url = URL.applicationSupportDirectory.appendingPathComponent("OfuqDownloads", isDirectory: true)
		try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
		// Half-downloaded apps have nothing to do in iCloud or computer backups.
		var values = URLResourceValues()
		values.isExcludedFromBackup = true
		try? url.setResourceValues(values)
		return url
	}()

	/// Where the bytes of download `id` are written.
	static func partFile(for id: String) -> URL {
		directory.appendingPathComponent("\(id.md5).part")
	}

	private static func _recordFile(for id: String) -> URL {
		directory.appendingPathComponent("\(id.md5).json")
	}

	/// From now on, only `owner` saves download `id`.
	static func begin(_ id: String, owner: UUID) {
		_lock.lock()
		defer { _lock.unlock() }
		_owners[id] = owner
	}

	/// What the store does with download `id` once it is downloaded; saved with it.
	static func setInstall(_ context: InstallContext?, for id: String) {
		_lock.lock()
		defer { _lock.unlock() }
		_installs[id] = context
		// Already saved once: save it with the install now, in case Ofuq is closed before the next save.
		if var record = _read(_recordFile(for: id)), record.id == id {
			record.install = context
			_write(record)
		}
	}

	/// Whether the user paused download `id`; saved with it.
	static func setPaused(_ paused: Bool, for id: String) {
		_lock.lock()
		defer { _lock.unlock() }
		if paused {
			_paused.insert(id)
		} else {
			_paused.remove(id)
		}
		if var record = _read(_recordFile(for: id)), record.id == id {
			record.isPaused = paused ? true : nil
			_write(record)
		}
	}

	/// Saves what download `record.id` received, unless another download owns this id now.
	static func save(_ record: Record, owner: UUID) {
		_lock.lock()
		defer { _lock.unlock() }
		guard _owners[record.id] == owner else { return }
		var record = record
		record.install = _installs[record.id] ?? record.install
		record.isPaused = _paused.contains(record.id) ? true : nil
		_write(record)
	}

	static func load(_ id: String) -> Record? {
		_lock.lock()
		defer { _lock.unlock() }
		guard let record = _read(_recordFile(for: id)), record.id == id else { return nil }
		return record
	}

	/// The downloads that were not finished, oldest first. Files left without their description (Ofuq was
	/// closed before the first save) are deleted.
	static func loadAll() -> [Record] {
		_lock.lock()
		defer { _lock.unlock() }

		let fileManager = FileManager.default
		guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
			return []
		}

		var records: [Record] = []
		var kept = Set<String>()
		for file in files where file.pathExtension == "json" {
			if let record = _read(file) {
				records.append(record)
				kept.insert(file.deletingPathExtension().lastPathComponent)
			} else {
				try? fileManager.removeItem(at: file)
			}
		}
		for file in files where file.pathExtension == "part" {
			if !kept.contains(file.deletingPathExtension().lastPathComponent) {
				try? fileManager.removeItem(at: file)
			}
		}
		return records.sorted { $0.saved < $1.saved }
	}

	/// Forgets download `id`: deletes its files, and ignores its later saves.
	static func remove(_ id: String) {
		_lock.lock()
		defer { _lock.unlock() }
		_owners[id] = nil
		_installs[id] = nil
		_paused.remove(id)
		try? FileManager.default.removeItem(at: _recordFile(for: id))
		try? FileManager.default.removeItem(at: partFile(for: id))
	}

	// MARK: Files

	private static let _encoder: JSONEncoder = {
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .secondsSince1970
		return encoder
	}()

	private static let _decoder: JSONDecoder = {
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .secondsSince1970
		return decoder
	}()

	private static func _read(_ file: URL) -> Record? {
		guard let data = try? Data(contentsOf: file) else { return nil }
		return try? _decoder.decode(Record.self, from: data)
	}

	private static func _write(_ record: Record) {
		guard let data = try? _encoder.encode(record) else { return }
		try? data.write(to: _recordFile(for: record.id), options: .atomic)
	}
}
