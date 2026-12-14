//
//  UpdateChecker.swift
//  Ofuq
//
//  Tells the user when a new version of Ofuq is out. The latest version is written in `update/version.json`
//  of the Ofuq repository (see update/README.md):
//
//      { "version": "1.9", "url": "https://t.me/ofuq_store", "notes": "…" }
//
//  Ofuq reads it at launch and when it is opened again, at most every 6 hours. "Later" asks again about the
//  same version after 3 days. Settings > About > Check for Updates asks right away.
//

import Foundation
import UIKit

final class UpdateChecker {
	static let shared = UpdateChecker()

	private struct Info: Decodable {
		/// The latest version, as in Xcode's MARKETING_VERSION ("1.9", "2.0.1"…).
		let version: String
		/// Where to get it; the Telegram channel when missing.
		let url: String?
		/// What is new, shown in the alert.
		let notes: String?
	}

	private static let _lastCheckKey = "Ofuq.update.lastCheck"
	private static let _snoozedVersionKey = "Ofuq.update.snoozedVersion"
	private static let _snoozedDateKey = "Ofuq.update.snoozedDate"
	private static let _checkInterval: TimeInterval = 6 * 60 * 60
	private static let _snoozeInterval: TimeInterval = 3 * 24 * 60 * 60

	private var _isChecking = false
	private var _observer: NSObjectProtocol?

	private init() {}

	/// Checks a moment after launch, and each time Ofuq is opened again. Main queue.
	func start() {
		guard _observer == nil else { return }
		_observer = NotificationCenter.default.addObserver(
			forName: UIApplication.didBecomeActiveNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			self?.check()
		}
		DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
			self?.check()
		}
	}

	/// `userInitiated`: Check for Updates was tapped: asks right away, and says when Ofuq is up to date or the
	/// check failed. Main queue.
	func check(userInitiated: Bool = false) {
		guard !_isChecking else { return }
		let defaults = UserDefaults.standard
		if
			!userInitiated,
			let last = defaults.object(forKey: Self._lastCheckKey) as? Date,
			Date().timeIntervalSince(last) < Self._checkInterval
		{
			return
		}
		guard let url = URL(string: Ofuq.updateInfo) else { return }
		_isChecking = true

		let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
		URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
			let info = data.flatMap { try? JSONDecoder().decode(Info.self, from: $0) }
			let ok = (response as? HTTPURLResponse)?.statusCode == 200 && info != nil
			DispatchQueue.main.async {
				guard let self else { return }
				self._isChecking = false
				guard ok, let info else {
					if userInitiated {
						self._show(
							title: .localized("Check for Updates"),
							message: .localized("Could not check for updates. Check your connection and try again.")
						)
					}
					return
				}
				defaults.set(Date(), forKey: Self._lastCheckKey)
				self._handle(info, userInitiated: userInitiated)
			}
		}.resume()
	}

	private func _handle(_ info: Info, userInitiated: Bool) {
		guard Self.isVersion(info.version, newerThan: Bundle.main.version) else {
			if userInitiated {
				_show(
					title: .localized("Check for Updates"),
					message: .localized("You have the latest version of Ofuq.")
				)
			}
			return
		}

		let defaults = UserDefaults.standard
		if
			!userInitiated,
			defaults.string(forKey: Self._snoozedVersionKey) == info.version,
			let snoozed = defaults.object(forKey: Self._snoozedDateKey) as? Date,
			Date().timeIntervalSince(snoozed) < Self._snoozeInterval
		{
			return
		}

		let link = info.url.flatMap { URL(string: $0) } ?? URL(string: Ofuq.telegramChannel)
		let notes = info.notes?.trimmingCharacters(in: .whitespacesAndNewlines)
		_present(
			title: .localized("Ofuq %@ is available", arguments: info.version),
			message: (notes?.isEmpty == false ? notes : nil)
				?? String.localized("A new version of Ofuq is out, with the latest fixes and additions."),
			actions: [
				UIAlertAction(title: .localized("Later"), style: .cancel) { _ in
					defaults.set(info.version, forKey: Self._snoozedVersionKey)
					defaults.set(Date(), forKey: Self._snoozedDateKey)
				},
				UIAlertAction(title: .localized("Update"), style: .default) { _ in
					if let link {
						UIApplication.open(link)
					}
				}
			]
		)
	}

	/// "1.10" is newer than "1.9", "2.0" than "1.9.3"; "1.9" and "1.9.0" are the same.
	static func isVersion(_ version: String, newerThan current: String) -> Bool {
		let new = _numbers(version)
		let old = _numbers(current)
		guard !new.isEmpty else { return false }
		for index in 0..<max(new.count, old.count) {
			let a = index < new.count ? new[index] : 0
			let b = index < old.count ? old[index] : 0
			if a != b {
				return a > b
			}
		}
		return false
	}

	private static func _numbers(_ version: String) -> [Int] {
		version
			.trimmingCharacters(in: .whitespacesAndNewlines)
			.split(separator: ".")
			.map { part in Int(part.prefix { $0.isNumber }) ?? 0 }
	}

	// MARK: Alerts

	private func _show(title: String, message: String) {
		_present(title: title, message: message, actions: [UIAlertAction(title: .localized("OK"), style: .cancel)])
	}

	/// Shows the alert once Ofuq is on screen with nothing else in front (another alert, a sheet appearing).
	private func _present(title: String, message: String, actions: [UIAlertAction], attempt: Int = 0) {
		guard
			UIApplication.shared.applicationState == .active,
			let top = UIApplication.topViewController(),
			top.viewIfLoaded?.window != nil,
			!(top is UIAlertController),
			!top.isBeingPresented,
			!top.isBeingDismissed
		else {
			if attempt < 20 {
				DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
					self?._present(title: title, message: message, actions: actions, attempt: attempt + 1)
				}
			}
			return
		}
		UIAlertController.showAlert(top, title: title, message: message, actions: actions)
	}
}
