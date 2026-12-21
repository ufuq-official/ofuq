//
//  OfuqStorageView.swift
//  Ofuq
//
//  Storage: how much space Ofuq uses, and what can be freed. Downloaded IPA files, unfinished downloads,
//  the apps of the Library, the image cache and temporary files.
//

import SwiftUI
import Nuke

struct OfuqStorageView: View {
	@StateObject private var _options = OptionsManager.shared
	@ObservedObject private var _downloads = DownloadManager.shared

	@State private var _sizes: [Item: Int64] = [:]
	@State private var _isMeasuring = false
	@State private var _confirm: Item?

	enum Item: String, CaseIterable, Identifiable {
		case ipaFiles
		case unfinished
		case library
		case imageCache
		case temporary

		var id: String { rawValue }

		var title: String {
			switch self {
			case .ipaFiles:   return .localized("Downloaded IPA Files")
			case .unfinished: return .localized("Unfinished Downloads")
			case .library:    return .localized("Library Apps")
			case .imageCache: return .localized("Image Cache")
			case .temporary:  return .localized("Temporary Files")
			}
		}

		var icon: String {
			switch self {
			case .ipaFiles:   return "doc.zipper"
			case .unfinished: return "arrow.down.circle.dotted"
			case .library:    return "square.grid.2x2"
			case .imageCache: return "photo.on.rectangle"
			case .temporary:  return "clock.arrow.circlepath"
			}
		}

		/// The Library is managed in the Library (deleting there also removes it from the database).
		var canClear: Bool { self != .library }
	}

	var body: some View {
		List {
			Section {
				HStack {
					Text(String.localized("Total"))
						.font(.headline)
					Spacer()
					if _isMeasuring {
						ProgressView()
					} else {
						Text(_sizes.values.reduce(0, +).formattedByteCount)
							.font(.headline.monospacedDigit())
					}
				}
			}

			Section {
				ForEach(Item.allCases) { item in
					HStack {
						Label(item.title, systemImage: item.icon)
						Spacer()
						Text((_sizes[item] ?? 0).formattedByteCount)
							.foregroundStyle(.secondary)
							.monospacedDigit()
						if item.canClear, (_sizes[item] ?? 0) > 0 {
							Button(String.localized("Clear")) {
								_confirm = item
							}
							.buttonStyle(.borderless)
							.foregroundStyle(.red)
							.padding(.leading, 6)
						}
					}
				}
			} footer: {
				Text(String.localized("Apps in the Library are deleted from the Library itself."))
			}

			Section {
				Toggle(isOn: $_options.options.saveAppStoreDownloadsToDownloadsFolder) {
					Label(String.localized("Keep Downloaded IPA Files"), systemImage: "tray.and.arrow.down")
				}
				Toggle(isOn: $_options.options.removeApp) {
					Label(String.localized("Delete the Unsigned Copy After Signing"), systemImage: "trash")
				}
			} footer: {
				Text(String.localized("Without these files an app is downloaded again the next time you install it."))
			}
		}
		.navigationTitle(String.localized("Storage"))
		.navigationBarTitleDisplayMode(.inline)
		.task { await _measure() }
		.refreshable { await _measure() }
		.onChange(of: _options.options) { _ in
			_options.saveOptions()
		}
		.alert(
			_confirm.map { String.localized("Clear %@?", arguments: $0.title) } ?? "",
			isPresented: Binding(get: { _confirm != nil }, set: { if !$0 { _confirm = nil } }),
			presenting: _confirm
		) { item in
			Button(String.localized("Clear"), role: .destructive) {
				_clear(item)
			}
			Button(String.localized("Cancel"), role: .cancel) {}
		}
	}

	// MARK: Sizes

	// Read off the main thread while measuring: not tied to the view's main actor.
	nonisolated private static var _ipaFolder: URL { URL.documentsDirectory.appendingPathComponent("Downloads") }
	nonisolated private static var _libraryFolders: [URL] {
		["Signed", "Unsigned"].map { URL.documentsDirectory.appendingPathComponent("App").appendingPathComponent($0) }
	}
	nonisolated private static var _imageCacheFolder: URL {
		URL.cachesDirectory.appendingPathComponent("thewonderofyou.Feather.datacache")
	}

	@MainActor
	private func _measure() async {
		_isMeasuring = true
		let sizes = await Task.detached(priority: .utility) { () -> [Item: Int64] in
			[
				.ipaFiles: Self._size(of: Self._ipaFolder),
				.unfinished: DownloadStore.size(),
				.library: Self._libraryFolders.reduce(0) { $0 + Self._size(of: $1) },
				.imageCache: Self._size(of: Self._imageCacheFolder),
				.temporary: Self._size(of: FileManager.default.temporaryDirectory),
			]
		}.value
		// The recovered icons have their own cache (Settings > Smart Icons).
		let icons = Int64(await SmartIconService.shared.diagnostics().disk)
		var all = sizes
		all[.imageCache, default: 0] += icons
		_sizes = all
		_isMeasuring = false
	}

	nonisolated private static func _size(of folder: URL) -> Int64 {
		let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
		guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else {
			return 0
		}
		var total: Int64 = 0
		for case let url as URL in enumerator {
			guard
				let values = try? url.resourceValues(forKeys: Set(keys)),
				values.isRegularFile == true
			else {
				continue
			}
			total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
		}
		return total
	}

	// MARK: Clearing

	private func _clear(_ item: Item) {
		let fileManager = FileManager.default
		switch item {
		case .ipaFiles:
			let files = (try? fileManager.contentsOfDirectory(at: Self._ipaFolder, includingPropertiesForKeys: nil)) ?? []
			for file in files where ["ipa", "tipa"].contains(file.pathExtension.lowercased()) {
				try? fileManager.removeItem(at: file)
			}
		case .unfinished:
			// Downloads that are not running; the running ones keep their files.
			for download in _downloads.downloads where download.state == .paused {
				_downloads.cancelDownload(download)
			}
			let running = Set(_downloads.downloads.map(\.id))
			for saved in DownloadStore.all() where !running.contains(saved.id) {
				DownloadStore.remove(saved.id)
			}
		case .imageCache:
			(ImagePipeline.shared.configuration.dataCache as? DataCache)?.removeAll()
			(ImagePipeline.shared.configuration.imageCache as? Nuke.ImageCache)?.removeAll()
			Task {
				await SmartIconService.shared.clear(missingOnly: false)
				// Icons on screen load again.
				UserDefaults.standard.set(UUID().uuidString, forKey: IconPreference.revision)
				await _measure()
			}
		case .temporary:
			// Only when nothing is being imported or signed: they work in the temporary folder.
			guard _downloads.downloads.isEmpty, StoreInstaller.shared.phases.isEmpty else {
				UIAlertController.showAlertWithOk(
					title: .localized("Storage"),
					message: .localized("Wait until the downloads and installs end, then try again.")
				)
				return
			}
			let files = (try? fileManager.contentsOfDirectory(at: fileManager.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
			for file in files {
				try? fileManager.removeItem(at: file)
			}
		case .library:
			return
		}
		UINotificationFeedbackGenerator().notificationOccurred(.success)
		Task { await _measure() }
	}
}
