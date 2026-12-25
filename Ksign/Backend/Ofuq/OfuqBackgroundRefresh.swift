//
//  OfuqBackgroundRefresh.swift
//  Ofuq
//
//  While Ofuq is closed, iOS wakes it from time to time (Background App Refresh, every few hours at most,
//  when iOS decides). It checks the subscription (which brings the owner's messages), reads the sources
//  again and sends a notification for new messages and for new versions of installed apps and of favorites.
//  Each one is announced once.
//

import Foundation
import BackgroundTasks

enum OfuqBackgroundRefresh {
	static let identifier = "\(Bundle.main.bundleIdentifier ?? "nya.asami.ofuq").refresh"

	/// Must run before the app finishes launching (AppDelegate).
	static func register() {
		BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
			guard let task = task as? BGAppRefreshTask else {
				task.setTaskCompleted(success: false)
				return
			}
			_handle(task)
		}
	}

	/// Asks iOS for the next wake, in 4 hours at the earliest. Called when Ofuq goes to the background.
	static func schedule() {
		let request = BGAppRefreshTaskRequest(identifier: identifier)
		request.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 3600)
		do {
			try BGTaskScheduler.shared.submit(request)
		} catch {
			// Background App Refresh turned off in Settings, or not available (simulator).
			print("Background refresh not scheduled: \(error.localizedDescription)")
		}
	}

	/// Ends the task once, whichever comes first: the work or iOS taking the time back.
	private final class _Completion: @unchecked Sendable {
		private let _lock = NSLock()
		private var _done = false
		private let _task: BGTask

		init(_ task: BGTask) {
			_task = task
		}

		func complete(_ success: Bool) {
			_lock.lock()
			defer { _lock.unlock() }
			guard !_done else { return }
			_done = true
			_task.setTaskCompleted(success: success)
		}
	}

	private static func _handle(_ task: BGAppRefreshTask) {
		schedule()

		let completion = _Completion(task)
		let work = Task { @MainActor in
			// The signed check also brings the messages from the owner (see OfuqMessages).
			await OfuqLicense.shared.checkNow()
			guard !Task.isCancelled else { return }
			OfuqMessages.shared.notifyNew()
			guard OfuqLicense.shared.state == .allowed else {
				completion.complete(true)
				return
			}
			let sources = Storage.shared.getSources()
			await SourcesViewModel.shared.fetch(sources, refresh: true)
			// The catalog, the updates and the favorites are rebuilt shortly after the sources change.
			try? await Task.sleep(nanoseconds: 4_000_000_000)
			guard !Task.isCancelled else { return }

			OfuqUpdates.shared.notifyNewUpdates()

			let favorites = OfuqFavorites.shared.takeUnnotified()
			if let first = favorites.first {
				OfuqNotifications.post(
					id: "ofuq.favorites.\(first.app.currentUniqueId.md5)",
					title: favorites.count == 1
						? .localized("New Version of a Favorite")
						: .localized("%@ Favorites Have New Versions", arguments: String(favorites.count)),
					body: favorites.count == 1
						? .localized("%@ %@ is in the store.", arguments: first.name, first.app.currentVersion ?? "")
						: favorites.prefix(4).map(\.name).joined(separator: "، ")
				)
			}
			completion.complete(true)
		}

		task.expirationHandler = {
			work.cancel()
			completion.complete(false)
		}
	}
}
