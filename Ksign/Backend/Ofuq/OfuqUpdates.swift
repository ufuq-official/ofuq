//
//  OfuqUpdates.swift
//  Ofuq
//
//  Updates for the apps Ofuq installed. Every app sent for installation is remembered (which store app it
//  is, the version, the bundle ID it got on the iPhone and the team of the certificate). When the store has
//  a newer version, the app is listed in the updates window, which opens once when Ofuq starts, and in the
//  Updates list of the account menu.
//
//  An update is signed with the same bundle ID the app has on the iPhone (com.app.1), so it replaces the
//  app and keeps its data, instead of installing a second copy. iOS only lets an app replace another one
//  signed by the same team: with a certificate of another team, the update is installed as a new copy.
//
//  Apps installed before this version have no record: they are taken from the bundle IDs Ofuq sent for
//  installation and the signed apps of the Library, once.
//

import Foundation
import Combine
import CoreData
import AltSourceKit
import UIKit

/// What Ofuq remembers about an app it sent for installation.
struct OfuqInstallRecord: Codable, Hashable, Identifiable {
	/// The bundle ID the app has on the iPhone (com.app.1).
	var installedID: String
	/// The bundle ID the store lists the app under (com.app).
	var storeID: String?
	/// The store name of the app (see StoreSearch.normalizedName): sources give one bundle ID to different apps.
	var storeName: String?
	var name: String
	/// The version as the store wrote it when the app was installed (compared with the store's next versions).
	var version: String
	var build: String?
	var iconURL: URL?
	var installedAt: Date
	/// The team of the certificate the app was signed with.
	var teamID: String?
	/// The user said the app is no longer on the iPhone.
	var isRemoved: Bool = false

	var id: String { installedID }
}

/// A newer version in the store of an app Ofuq installed.
struct OfuqUpdate: Identifiable, Hashable {
	let record: OfuqInstallRecord
	let item: StoreApp

	var id: String { record.installedID }
	var newVersion: String { item.app.currentVersion ?? "" }
}

final class OfuqUpdates: ObservableObject {
	static let shared = OfuqUpdates()

	/// Settings > "Show updates when Ofuq opens". On by default.
	static let showOnLaunchKey = "ofuq.updates.showOnLaunch"

	@Published private(set) var records: [String: OfuqInstallRecord] = [:]
	/// Newest first by name.
	@Published private(set) var available: [OfuqUpdate] = []
	/// The updates window, opened once per launch when there is something to update.
	@Published var isPresentingWindow = false

	/// What the store knew about an app being signed for an install, until it is sent to iOS.
	private struct _Draft {
		let storeID: String?
		let storeName: String?
		let version: String?
		let build: String?
		let iconURL: URL?
		let teamID: String?
	}

	private var _drafts: [String: _Draft] = [:]
	/// Updates waiting their turn after "Update All": one install sheet at a time.
	@Published private var _queue: [OfuqUpdate] = []
	private var _didPresentThisLaunch = false
	private var _cancellables = Set<AnyCancellable>()
	private let _fileURL: URL = {
		let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
			.appendingPathComponent("Ofuq", isDirectory: true)
		try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
		return base.appendingPathComponent("installs.json")
	}()

	private static let _seededKey = "ofuq.updates.seeded.v1"

	private init() {
		_load()

		StoreCatalog.shared.$apps
			.debounce(for: .seconds(1), scheduler: DispatchQueue.main)
			.sink { [weak self] apps in
				self?._recompute(with: apps)
			}
			.store(in: &_cancellables)

		// After "Update All", the next app is started once the install sheet of the previous one closed.
		let installer = StoreInstaller.shared
		installer.$installTarget.map { _ in () }
			.merge(with: installer.$windowInstallTarget.map { _ in () })
			.merge(with: installer.$libraryInstallTarget.map { _ in () })
			.merge(with: installer.$phases.map { _ in () })
			.debounce(for: .milliseconds(1200), scheduler: DispatchQueue.main)
			.sink { [weak self] in
				self?._startNextInQueue()
			}
			.store(in: &_cancellables)

		// Apps installed before this version.
		if !UserDefaults.standard.bool(forKey: Self._seededKey) {
			DispatchQueue.main.async { [weak self] in
				self?._seedFromHistory()
			}
		}
	}

	static var showsOnLaunch: Bool {
		UserDefaults.standard.object(forKey: showOnLaunchKey) as? Bool ?? true
	}

	// MARK: Installs

	/// The store is signing `app` for an install under `installedID`. Main queue only.
	func noteStoreInstall(installedID: String, app: ASRepository.App, certificate: CertificatePair?) {
		_drafts[installedID] = _Draft(
			storeID: app.id,
			storeName: StoreSearch.normalizedName(app.currentName),
			version: app.currentVersion,
			build: app.currentBuild,
			iconURL: app.iconURL,
			teamID: certificate.flatMap(Self.teamID(of:))
		)
	}

	/// `app` was sent to iOS for installation. Main queue only.
	func didSendForInstall(_ app: AppInfoPresentable) {
		guard
			let identifier = app.identifier?.trimmingCharacters(in: .whitespacesAndNewlines),
			!identifier.isEmpty,
			identifier != Bundle.main.bundleIdentifier
		else {
			return
		}

		let draft = _drafts.removeValue(forKey: identifier)
		let existing = records[identifier]
		let signed = app as? Signed
		let name = app.name ?? existing?.name ?? identifier

		var record = OfuqInstallRecord(
			installedID: identifier,
			storeID: draft?.storeID ?? existing?.storeID ?? Self.storeIdentifier(for: identifier),
			storeName: draft?.storeName ?? existing?.storeName ?? StoreSearch.normalizedName(name),
			name: name,
			version: draft?.version ?? app.version ?? existing?.version ?? "",
			build: draft?.build,
			iconURL: draft?.iconURL ?? existing?.iconURL,
			installedAt: Date(),
			teamID: draft?.teamID ?? signed?.certificate.flatMap(Self.teamID(of:)) ?? existing?.teamID
		)
		// Not from the store this time: the store's version text is unknown, the app's own is kept.
		if draft == nil, let version = app.version, !version.isEmpty {
			record.version = version
		}
		records[identifier] = record
		_save()
		_recompute(with: StoreCatalog.shared.apps)
	}

	/// The user deleted the app from the iPhone: it is no longer offered. Main queue only.
	func markRemoved(_ update: OfuqUpdate) {
		guard var record = records[update.record.installedID] else { return }
		record.isRemoved = true
		records[record.installedID] = record
		_save()
		_recompute(with: StoreCatalog.shared.apps)
	}

	// MARK: Updating

	/// Downloads, signs and installs the newer version over the app on the iPhone. Main queue only.
	func update(_ update: OfuqUpdate) {
		guard let certificate = StoreInstaller.selectedCertificate() else {
			StoreInstaller.shared.install(update.item.app)
			return
		}
		let currentTeam = Self.teamID(of: certificate)
		if
			let installedTeam = update.record.teamID,
			let currentTeam,
			installedTeam != currentTeam
		{
			// iOS refuses an app of another team over the installed one.
			UIAlertController.showAlert(
				title: .localized("Different Certificate"),
				message: .localized("%@ was installed with a certificate of another team. iOS will not let this certificate replace it, so the update is installed as a second copy. To keep one copy, delete the old app first.", arguments: update.record.name),
				actions: [
					UIAlertAction(title: .localized("Cancel"), style: .cancel),
					UIAlertAction(title: .localized("Install a Copy"), style: .default) { _ in
						StoreInstaller.shared.install(update.item.app)
					}
				]
			)
			return
		}
		StoreInstaller.shared.install(update.item.app, replacing: update.record.installedID)
	}

	/// Updates every app, one install sheet after the other. Main queue only.
	func updateAll() {
		let busy = Set(_queue.map(\.id))
		_queue += available.filter { !busy.contains($0.id) }
		_startNextInQueue()
	}

	/// Whether `update` is downloading or signing.
	func isBusy(_ update: OfuqUpdate) -> Bool {
		StoreInstaller.shared.phases[update.item.app.currentUniqueId] != nil
			|| DownloadManager.shared.getDownload(by: update.item.app.currentUniqueId) != nil
	}

	func isQueued(_ update: OfuqUpdate) -> Bool {
		_queue.contains { $0.id == update.id }
	}

	private func _startNextInQueue() {
		guard !_queue.isEmpty, !StoreInstaller.shared.isInstalling else { return }
		while !_queue.isEmpty {
			let next = _queue.removeFirst()
			// Still offered (not installed meanwhile, not removed)?
			guard let current = available.first(where: { $0.id == next.id }) else { continue }
			update(current)
			return
		}
	}

	// MARK: Notifications

	private static let _notifiedKey = "ofuq.updates.notified"

	/// Sends one notification for the updates that were not announced yet (each version once).
	/// Used while Ofuq is in the background (see OfuqBackgroundRefresh). Main queue only.
	func notifyNewUpdates() {
		var notified = UserDefaults.standard.dictionary(forKey: Self._notifiedKey) as? [String: String] ?? [:]
		let fresh = available.filter { notified[$0.id] != $0.newVersion }
		guard let first = fresh.first else { return }

		for update in fresh {
			notified[update.id] = update.newVersion
		}
		// Forget apps that are no longer offered, so the list stays small.
		let offered = Set(available.map(\.id))
		notified = notified.filter { offered.contains($0.key) }
		UserDefaults.standard.set(notified, forKey: Self._notifiedKey)

		OfuqNotifications.post(
			id: "ofuq.updates.available",
			title: fresh.count == 1
				? .localized("Update Available")
				: .localized("%@ Updates Available", arguments: String(fresh.count)),
			body: fresh.count == 1
				? .localized("%@ %@ is ready. Open Ofuq to update it.", arguments: first.record.name, first.newVersion)
				: fresh.prefix(4).map(\.record.name).joined(separator: "، "),
			action: .updates
		)
	}

	// MARK: Matching

	private func _recompute(with apps: [StoreApp]) {
		guard !apps.isEmpty else {
			if !available.isEmpty { available = [] }
			return
		}

		var byKey: [String: [StoreApp]] = [:]
		var byID: [String: [StoreApp]] = [:]
		for item in apps {
			guard let id = item.app.id else { continue }
			byKey[id + "\u{1}" + StoreSearch.normalizedName(item.app.currentName), default: []].append(item)
			byID[id, default: []].append(item)
		}

		var result: [OfuqUpdate] = []
		var removed: [String] = []
		for record in records.values where !record.isRemoved {
			// iOS says the app is gone (only on iPhones where iOS answers for other apps).
			if InstalledApps.isInstalled(record.installedID) == false {
				removed.append(record.installedID)
				continue
			}
			guard let item = Self._match(record, byKey: byKey, byID: byID) else { continue }
			guard let version = item.app.currentVersion, !version.isEmpty else { continue }
			if OfuqVersion.isNewer(version, build: item.app.currentBuild, than: record.version, installedBuild: record.build) {
				result.append(OfuqUpdate(record: record, item: item))
			}
		}

		for identifier in removed {
			records[identifier]?.isRemoved = true
		}
		if !removed.isEmpty {
			_save()
		}

		result.sort { $0.record.name.localizedCaseInsensitiveCompare($1.record.name) == .orderedAscending }
		if result != available {
			available = result
		}
		_presentIfNeeded()
	}

	private static func _match(
		_ record: OfuqInstallRecord,
		byKey: [String: [StoreApp]],
		byID: [String: [StoreApp]]
	) -> StoreApp? {
		guard let storeID = record.storeID else { return nil }
		var candidates: [StoreApp] = []
		if let name = record.storeName, let list = byKey[storeID + "\u{1}" + name] {
			candidates = list
		} else if let list = byID[storeID] {
			// The same bundle ID for different apps (some sources give one to hundreds of apps): no guess.
			let names = Set(list.map { StoreSearch.normalizedName($0.app.currentName) })
			if names.count == 1 {
				candidates = list
			}
		}
		return candidates.max { lhs, rhs in
			let left = lhs.app.currentVersion ?? ""
			let right = rhs.app.currentVersion ?? ""
			if let order = OfuqVersion.compare(left, build: lhs.app.currentBuild, to: right, toBuild: rhs.app.currentBuild), order != .orderedSame {
				return order == .orderedAscending
			}
			return (lhs.date ?? .distantPast) < (rhs.date ?? .distantPast)
		}
	}

	private func _presentIfNeeded() {
		guard
			!_didPresentThisLaunch,
			!available.isEmpty,
			Self.showsOnLaunch,
			OfuqLicense.shared.state == .allowed
		else {
			return
		}
		_didPresentThisLaunch = true
		// Give the store a moment to settle after it opens.
		DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
			guard let self, !self.available.isEmpty else { return }
			self.isPresentingWindow = true
		}
	}

	// MARK: Helpers

	/// The team of a certificate (from its provisioning profile).
	static func teamID(of certificate: CertificatePair) -> String? {
		Storage.shared.getProvisionFileDecoded(for: certificate)?.TeamIdentifier.first
	}

	/// The store bundle ID of an installed one: com.app.1 → com.app (the number Ofuq added, see InstalledApps).
	static func storeIdentifier(for installed: String) -> String {
		guard
			let dot = installed.lastIndex(of: "."),
			case let suffix = installed[installed.index(after: dot)...],
			!suffix.isEmpty,
			suffix.allSatisfy({ $0.isASCII && $0.isNumber })
		else {
			return installed
		}
		return String(installed[..<dot])
	}

	// MARK: Apps installed before this version

	private func _seedFromHistory() {
		defer { UserDefaults.standard.set(true, forKey: Self._seededKey) }
		let history = UserDefaults.standard.stringArray(forKey: "ofuq.installedBundleIdentifiers") ?? []
		guard !history.isEmpty else { return }

		let request = NSFetchRequest<Signed>(entityName: "Signed")
		request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
		request.predicate = NSPredicate(format: "identifier IN %@", history)
		let signed = (try? Storage.shared.context.fetch(request)) ?? []

		var changed = false
		for identifier in history where records[identifier] == nil {
			// The newest signed copy with this bundle ID is the one that was installed last.
			guard let app = signed.first(where: { $0.identifier == identifier }) else { continue }
			let name = app.name ?? identifier
			records[identifier] = OfuqInstallRecord(
				installedID: identifier,
				storeID: Self.storeIdentifier(for: identifier),
				storeName: StoreSearch.normalizedName(name),
				name: name,
				version: app.version ?? "",
				build: nil,
				iconURL: nil,
				installedAt: app.date ?? Date(),
				teamID: app.certificate.flatMap(Self.teamID(of:))
			)
			changed = true
		}
		if changed {
			_save()
			_recompute(with: StoreCatalog.shared.apps)
		}
	}

	// MARK: File

	private func _load() {
		guard
			let data = try? Data(contentsOf: _fileURL),
			let list = try? JSONDecoder().decode([OfuqInstallRecord].self, from: data)
		else {
			return
		}
		records = Dictionary(list.map { ($0.installedID, $0) }, uniquingKeysWith: { _, last in last })
	}

	private func _save() {
		let list = Array(records.values)
		let url = _fileURL
		DispatchQueue.global(qos: .utility).async {
			guard let data = try? JSONEncoder().encode(list) else { return }
			try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
		}
	}
}
