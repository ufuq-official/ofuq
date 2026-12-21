//
//  OfuqDownloadActivity.swift
//  Ofuq
//
//  The Live Activity of the download queue on iOS 16.2 to 18: the app being downloaded, its progress, its
//  speed and how many wait after it, on the Lock Screen and in the Dynamic Island (drawn by the
//  OfuqLiveActivity extension). One activity for the whole queue; it ends a few seconds after the last
//  download, showing whether it worked.
//
//  iOS 26 and later show the system's own progress card for downloads (see BackgroundTaskManager), so no
//  activity is started there.
//

import Foundation
import ActivityKit

enum OfuqDownloadActivity {
	/// A download started (Ofuq is in the front: an activity can only start then). Main queue.
	static func start(_ download: Download) {
		guard #available(iOS 16.2, *), !_hasSystemCard else { return }
		_Controller.shared.refresh(force: true)
	}

	/// Progress or state changed; sent at most every 2 seconds. Main queue.
	static func update(_ download: Download) {
		guard #available(iOS 16.2, *), !_hasSystemCard else { return }
		_Controller.shared.refresh(force: false)
	}

	/// A download left the queue. Main queue.
	static func end(_ download: Download, success: Bool) {
		guard #available(iOS 16.2, *), !_hasSystemCard else { return }
		_Controller.shared.refresh(force: true, ended: download, success: success)
	}

	/// Activities left by a previous launch (Ofuq closed while downloading) are removed. Main queue.
	static func cleanUp() {
		guard #available(iOS 16.2, *), !_hasSystemCard else { return }
		_Controller.shared.endStale()
	}

	private static var _hasSystemCard: Bool {
		if #available(iOS 26.0, *) { return true }
		return false
	}
}

@available(iOS 16.2, *)
private final class _Controller {
	static let shared = _Controller()

	private var _activity: Activity<OfuqDownloadAttributes>?
	private var _lastSent = Date.distantPast
	private var _lastState: OfuqDownloadAttributes.ContentState?
	private var _isScheduled = false

	func refresh(force: Bool, ended: Download? = nil, success: Bool = true) {
		let now = Date()
		if !force, now.timeIntervalSince(_lastSent) < 2 {
			// Sent a moment ago: the newest state goes out shortly.
			if !_isScheduled {
				_isScheduled = true
				DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
					self?._isScheduled = false
					self?.refresh(force: true)
				}
			}
			return
		}
		_lastSent = now

		let queue = DownloadManager.shared.downloads.filter { !$0.onlyArchiving && $0.id != ended?.id }
		let shown = queue.first { $0.state == .active }
			?? queue.first { $0.state == .verifying }
			?? queue.first { $0.state == .background }
			?? queue.first

		guard let shown else {
			_finish(ended: ended, success: success)
			return
		}

		let state = OfuqDownloadAttributes.ContentState(
			title: shown.title,
			progress: shown.progress,
			detail: Self._detail(of: shown),
			phase: Self._phase(of: shown),
			others: queue.count - 1
		)
		guard state != _lastState else { return }
		_lastState = state
		let content = ActivityContent(state: state, staleDate: nil)

		if let activity = _activity, activity.activityState == .active {
			Task { await activity.update(content) }
			return
		}

		guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
		do {
			_activity = try Activity.request(
				attributes: OfuqDownloadAttributes(startedAt: now),
				content: content,
				pushType: nil
			)
		} catch {
			// Ofuq is in the background (an activity can only start in the front), or activities are off.
			print("Live Activity not started: \(error.localizedDescription)")
		}
	}

	/// The queue is empty: the activity shows how the last download ended, then goes away.
	private func _finish(ended: Download?, success: Bool) {
		guard let activity = _activity else { return }
		_activity = nil
		_lastState = nil
		let state = OfuqDownloadAttributes.ContentState(
			title: ended?.title ?? _lastStateTitle(activity),
			progress: success ? 1 : (ended?.progress ?? 0),
			detail: success ? String.localized("Downloaded. Ready to install.") : String.localized("Download stopped"),
			phase: success ? .done : .failed,
			others: 0
		)
		let content = ActivityContent(state: state, staleDate: nil)
		Task {
			await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(success ? 8 : 5)))
		}
	}

	private func _lastStateTitle(_ activity: Activity<OfuqDownloadAttributes>) -> String {
		activity.content.state.title
	}

	func endStale() {
		for activity in Activity<OfuqDownloadAttributes>.activities {
			Task { await activity.end(nil, dismissalPolicy: .immediate) }
		}
	}

	private static func _phase(of download: Download) -> OfuqDownloadAttributes.ContentState.Phase {
		switch download.state {
		case .active:                              return .downloading
		case .background:                          return .background
		case .verifying:                           return .verifying
		case .paused:                              return .paused
		case .queued, .waitingForNetwork, .waitingForWiFi: return .waiting
		}
	}

	private static func _detail(of download: Download) -> String {
		if download.unpackageProgress > 0 {
			return .localized("Preparing the app")
		}
		let amounts = download.totalBytes > 0
			? "\(download.bytesDownloaded.formattedByteCount) / \(download.totalBytes.formattedByteCount)"
			: download.bytesDownloaded.formattedByteCount
		switch download.state {
		case .active:
			guard download.speed > 0 else { return amounts }
			var text = "\(amounts) • \(Int64(download.speed).formattedByteCount)/s"
			if let eta = download.etaText {
				text += " • \(eta)"
			}
			return text
		default:
			return download.progressText
		}
	}
}
