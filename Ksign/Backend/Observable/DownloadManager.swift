//
//  enum.swift
//  Feather
//
//  Created by samara on 3.05.2025.
//
//  Ofuq: downloads are retried on slow or dropped connections (resuming where they stopped when the
//  server allows it), "http://" links are upgraded to "https://", and server errors (404, 500, ...)
//  are reported clearly instead of being opened as a broken package.
//
//  Ofuq 1.9, background and resume:
//  - Downloads from servers that send parts of a file (almost all: GitHub, CDNs) go through
//    SegmentedTransfer, which writes into a file that is kept (DownloadStore). Without network the download
//    shows "Waiting for connection…", keeps what it received, and continues from there as soon as the network
//    is back. Closed by iOS (or by the user), it continues from there at the next launch, and the store still
//    signs and installs it.
//  - In the background Ofuq stays awake while something downloads: silent audio (Settings > App Features >
//    Keep app running in background) on every iOS version, and the system's progress task on iOS 26. If iOS
//    ends the background time anyway, the download is paused (nothing is lost) and continues when Ofuq opens.
//  - A tap on the circle of a download pauses it or continues it (DownloadControls); Cancel Download is in its
//    menu. At most two downloads run at the same time, the next ones wait for their turn ("In queue"). The
//    speed and the time left are shown, and the free space is compared with the size of the file first.
//

import Foundation
import Combine
import UIKit
import SwiftUI // For ByteCountFormatter
import UserNotifications

// Import the error handlers module
@_exported import class UIKit.UIImpactFeedbackGenerator

class Download: Identifiable, @unchecked Sendable, ObservableObject {
	@Published var progress: Double = 0.0
	@Published var bytesDownloaded: Int64 = 0
	@Published var totalBytes: Int64 = 0
	@Published var unpackageProgress: Double = 0.0
	/// Ofuq: no connection (or the server does not answer for now). What was received is kept, and the
	/// download continues by itself when the connection is back.
	@Published var isWaitingForNetwork = false
	/// Ofuq: paused by the user (tap on its circle), or by iOS when it ended Ofuq's time in the background
	/// (`pausedBySystem`: it continues by itself when Ofuq is opened again). Nothing received is lost.
	@Published var isPaused = false
	/// Ofuq: waiting for its turn: at most `DownloadManager.maxActiveDownloads` downloads at the same time.
	@Published var isQueued = false
	/// Ofuq: bytes per second, averaged over the last seconds (0 while it waits, or before it is known).
	@Published var speed: Double = 0

	var overallProgress: Double {
		onlyArchiving
		? unpackageProgress
		: (0.3 * unpackageProgress) + (0.7 * progress)
	}

	var formattedFileSize: String {
		return totalBytes.formattedByteCount
	}

	var progressText: String {
		if unpackageProgress > 0 {
			return "\(Int(unpackageProgress * 100))%"
		}
		let downloadedStr = bytesDownloaded.formattedByteCount
		let totalStr = totalBytes.formattedByteCount
		return "\(downloadedStr) / \(totalStr) (\(Int(progress * 100))%)"
	}
    var task: URLSessionDownloadTask?
    var resumeData: Data?
	/// How many times this download was retried after a server error.
	var retries: Int = 0
	/// Set once the download was started again from its original link after the server refused it (403, ...).
	var restartedFresh = false
	/// Sends a Safari user agent: some hosts refuse (403) downloads that do not look like a browser.
	var usesBrowserUserAgent = false
	/// Ofuq: the download over several connections, while it runs (see SegmentedTransfer).
	var transfer: SegmentedTransfer?
	/// Set while asking the server whether the file can be downloaded in parts.
	var isProbing = false
	/// Ofuq: the size of the file, once the server agreed to send it in parts: a paused download continues
	/// in parts from what it received.
	var plan: SegmentedTransfer.Plan?
	/// Ofuq: paused by iOS (not by the user): continues by itself when Ofuq is on screen again.
	var pausedBySystem = false
	/// Ofuq: connection errors in a row over one connection, or before the download started (they make the
	/// wait longer).
	var networkRetries = 0
	/// Ofuq: times the server did not answer whether it sends parts while iOS said there was a network.
	var onlineProbeFailures = 0
	/// Ofuq: the next try while the download waits for the network (see DownloadManager._retryLater).
	var retryAction: (() -> Void)?
	/// Counts the waits: a wait that was overtaken (the network came back first) does nothing.
	var retryGeneration = 0
	/// Ofuq: the whole file is here; it is being imported (it no longer counts as a running download).
	var isDownloaded = false
	/// Ofuq: the free space was compared with the size of the file.
	var spaceChecked = false
	/// Ofuq: bytes received and when, for `speed`.
	private var _speedSample: (bytes: Int64, time: Date)?

	/// Ofuq: whether a tap on its circle can pause it without losing anything: a download in parts keeps what
	/// it received, and one that has not started receiving (waiting for its turn, asking the server) has
	/// nothing to lose. One over a single connection (`task`: a server that does not send parts) could start
	/// again from zero, so it is only cancelled, after a question.
	var canPause: Bool {
		!onlyArchiving && !isPaused && !isDownloaded && unpackageProgress == 0 && task == nil
	}

	/// Ofuq: no connection right now (or back). Main queue.
	func setWaiting(_ waiting: Bool) {
		if isWaitingForNetwork != waiting {
			isWaitingForNetwork = waiting
		}
		if waiting {
			resetSpeed()
		}
	}

	/// Ofuq: updates `speed` with the bytes received so far. Main queue.
	func noteProgress(_ bytes: Int64) {
		let now = Date()
		guard let sample = _speedSample, bytes >= sample.bytes else {
			_speedSample = (bytes, now)
			return
		}
		let elapsed = now.timeIntervalSince(sample.time)
		guard elapsed >= 1 else { return }
		let current = Double(bytes - sample.bytes) / elapsed
		speed = speed == 0 ? current : speed * 0.6 + current * 0.4
		_speedSample = (bytes, now)
	}

	/// Ofuq: the speed is measured again from the next bytes (after a pause, a wait, a new connection).
	func resetSpeed() {
		_speedSample = nil
		if speed != 0 {
			speed = 0
		}
	}

	/// Ofuq: seconds left at the current speed, when known.
	var timeRemaining: TimeInterval? {
		guard speed >= 1024, totalBytes > 0, bytesDownloaded < totalBytes else { return nil }
		return Double(totalBytes - bytesDownloaded) / speed
	}

	/// Ofuq: "2.4 MB/s • 3 min left", or nil before the speed is known.
	var speedText: String? {
		guard speed >= 1024 else { return nil }
		let rate = String.localized("%@/s", arguments: Int64(speed).formattedByteCount)
		guard let remaining = timeRemaining else { return rate }
		let formatter = remaining >= 60 ? Self._minutesFormatter : Self._secondsFormatter
		guard let left = formatter.string(from: max(remaining, 1)) else { return rate }
		return rate + " • " + String.localized("%@ left", arguments: left)
	}

	/// Ofuq: one line on what the download is doing, for the store lists.
	var statusText: String {
		if unpackageProgress > 0 {
			return String.localized("Importing %lld%%", arguments: Int(unpackageProgress * 100))
		}
		let percent = "\(Int(progress * 100))%"
		if isQueued {
			return String.localized("In queue")
		}
		if isPaused {
			return String.localized("Paused") + " • " + percent
		}
		if isWaitingForNetwork {
			return String.localized("Waiting for connection…") + " • " + percent
		}
		if let speedText {
			return percent + " • " + speedText
		}
		return percent
	}

	private static let _minutesFormatter: DateComponentsFormatter = {
		let formatter = DateComponentsFormatter()
		formatter.unitsStyle = .short
		formatter.allowedUnits = [.hour, .minute]
		formatter.maximumUnitCount = 2
		return formatter
	}()

	private static let _secondsFormatter: DateComponentsFormatter = {
		let formatter = DateComponentsFormatter()
		formatter.unitsStyle = .short
		formatter.allowedUnits = [.second]
		return formatter
	}()

	let id: String
	let url: URL
	let fileName: String
	let onlyArchiving: Bool

    init(
		id: String,
		url: URL,
		onlyArchiving: Bool = false
	) {
		self.id = id
        self.url = url
		self.onlyArchiving = onlyArchiving
        self.fileName = url.lastPathComponent
    }
}

/// Errors the download itself reports (network errors keep their own `URLError` description).
enum DownloadError: LocalizedError {
	case httpStatus(Int)
	/// Ofuq: the file can't fit on the iPhone (`needed`: the file, `available`: the free space).
	case notEnoughSpace(needed: Int64, available: Int64)

	var errorDescription: String? {
		switch self {
		case .httpStatus(let code):
			return .localized(
				"The server answered with error %@. The download link may be broken or temporarily unavailable.",
				arguments: String(code)
			)
		case .notEnoughSpace(let needed, let available):
			return .localized(
				"Not enough space on this device: the download needs %@ and %@ is free. Free up some space and try again.",
				arguments: needed.formattedByteCount, available.formattedByteCount
			)
		}
	}
}

class DownloadManager: NSObject, ObservableObject {
	static let shared = DownloadManager()

	/// Retries after a server error, waiting 2, 4 then 8 seconds.
	static let maxRetries = 3
	/// Ofuq: tries to reach the server while iOS says there is a network, before a download that is not
	/// going in parts stops (a host that is gone). Without network it waits as long as needed.
	static let maxOnlineNetworkRetries = 8
	/// Ofuq: tries to ask a server whether it sends parts, while iOS says there is a network, before the
	/// download goes over one connection instead (a server too slow to answer the question).
	static let maxOnlineProbeRetries = 3
	/// Ofuq: downloads receiving data at the same time; the next ones wait for their turn ("In queue"), so
	/// the connection is not shared between ten downloads.
	static let maxActiveDownloads = 2

    @Published var downloads: [Download] = []

	var manualDownloads: [Download] {
		downloads.filter { isManualDownload($0.id) }
	}

    private var _session: URLSession!
	private var _observers: [NSObjectProtocol] = []
	private var _cancellables = Set<AnyCancellable>()

	/// Ofuq: Ofuq stays awake in the background while this is held (see BackgroundAudioManager).
	private static let _keepAwakeReason = "downloads"

    override init() {
        super.init()
        let configuration = URLSessionConfiguration.default
		// When there is no network at all, wait for it instead of failing straight away.
		configuration.waitsForConnectivity = true
		// No data for a minute counts as a stalled connection; it fails and is then retried.
		configuration.timeoutIntervalForRequest = 60
		// Large games on slow connections can take a long time; this is the limit for the whole download.
		configuration.timeoutIntervalForResource = 60 * 60 * 3
        _session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)

		// Every way a download leaves the list (finished, failed, cancelled, imported elsewhere) updates
		// whether Ofuq must stay awake.
		$downloads
			.sink { [weak self] downloads in
				self?._updateKeepAwake(downloads)
			}
			.store(in: &_cancellables)

		NetworkMonitor.shared.onChange = { [weak self] online in
			self?._networkChanged(online: online)
		}

		let center = NotificationCenter.default
		_observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
			self?._appBecameActive()
		})
		_observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
			self?._saveProgress()
		})
		_observers.append(center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
			self?._saveProgress()
		})
    }

	// MARK: HTTPS

	/// App Transport Security blocks plain HTTP downloads, so "http://" links from sources are
	/// upgraded to "https://". Local and IP addresses are left as they are (they are not covered by ATS).
	static func secureURL(_ url: URL) -> URL {
		guard
			url.scheme?.lowercased() == "http",
			let host = url.host?.lowercased(),
			!_isLocalHost(host),
			var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
		else {
			return url
		}

		components.scheme = "https"
		if components.port == 80 {
			components.port = nil
		}
		return components.url ?? url
	}

	private static func _isLocalHost(_ host: String) -> Bool {
		if host == "localhost" || host.hasSuffix(".local") || !host.contains(".") {
			return true
		}
		// IPv6, or an IPv4 address such as 192.168.1.10
		if host.contains(":") {
			return true
		}
		return host.allSatisfy { $0.isNumber || $0 == "." }
	}

	// MARK: Start / stop

    func startDownload(
		from url: URL,
		id: String = UUID().uuidString
	) -> Download {
		let url = Self.secureURL(url)

        if let existingDownload = downloads.first(where: { $0.url == url }) {
            resumeDownload(existingDownload)
            return existingDownload
        }
		let download = Download(id: id, url: url)
		// An earlier download of the same app that was cancelled may have left something: start clean.
		DownloadStore.remove(id)

		let mustWait = _activeCount >= Self.maxActiveDownloads
        downloads.append(download)
		if mustWait {
			download.isQueued = true
		} else {
			_begin(download)
			if #available(iOS 26.0, *) {
				BackgroundTaskManager.shared.startTask(for: id, filename: url.lastPathComponent)
			}
		}
        return download
    }

	func startArchive(
		from url: URL,
		id: String = UUID().uuidString
	) -> Download {
		let download = Download(id: id, url: url, onlyArchiving: true)
		downloads.append(download)
		return download
	}

	/// Continues a paused download, or one that is not running (for example a second tap on the same app).
    func resumeDownload(_ download: Download) {
		if download.isPaused {
			download.isPaused = false
			download.pausedBySystem = false
			DownloadStore.setPaused(false, for: download.id)
			if _activeCount >= Self.maxActiveDownloads {
				download.isQueued = true
			} else {
				_continue(download)
				if #available(iOS 26.0, *), UIApplication.shared.applicationState == .active {
					BackgroundTaskManager.shared.startTask(for: download.id, filename: download.fileName)
				}
			}
			_updateKeepAwake(downloads)
			return
		}
		// Waits for its turn.
		if download.isQueued {
			return
		}

		// Already downloading (for example a second tap on the same app): a new task would download it twice.
		if download.isProbing || download.transfer != nil || download.task?.state == .running {
			return
		}
		_continue(download)
    }

	/// Ofuq: stops `download` and keeps what it received; `resumeDownload` continues it from there.
	/// `bySystem`: iOS ended the background time; it continues by itself when Ofuq is on screen again.
	func pauseDownload(_ download: Download, bySystem: Bool = false) {
		guard
			!download.isPaused,
			!download.onlyArchiving,
			!download.isDownloaded,
			download.unpackageProgress == 0,
			getDownload(by: download.id) === download
		else {
			return
		}

		download.isPaused = true
		download.pausedBySystem = bySystem
		download.isQueued = false
		download.setWaiting(false)
		download.resetSpeed()
		download.retryAction = nil
		download.retryGeneration += 1
		// Paused by the user: still paused after Ofuq is closed and opened again.
		if !bySystem {
			DownloadStore.setPaused(true, for: download.id)
		}

		if let transfer = download.transfer {
			download.transfer = nil
			// Saves what each part received one last time (DownloadStore), then stops.
			transfer.pause()
		}
		if let task = download.task {
			download.task = nil
			// Over one connection, the server may allow continuing too (resume data).
			task.cancel(byProducingResumeData: { data in
				DispatchQueue.main.async {
					download.resumeData = data
				}
			})
		}

		_updateKeepAwake(downloads)
		if #available(iOS 26.0, *) {
			BackgroundTaskManager.shared.stopTask(for: download.id, success: false)
		}
		// Paused by iOS: Ofuq is about to sleep, the next ones wait until it is opened again.
		if !bySystem {
			_startQueued()
		}
	}

	/// Ofuq: a tap on the circle of a download: pauses it, or continues it when paused.
	func togglePause(_ download: Download) {
		if download.isPaused {
			resumeDownload(download)
		} else if download.canPause {
			pauseDownload(download)
		}
	}

	/// Downloads receiving data now (not paused, not waiting for their turn, not finished downloading).
	private var _activeCount: Int {
		downloads.filter { !$0.onlyArchiving && !$0.isPaused && !$0.isQueued && !$0.isDownloaded }.count
	}

	/// Starts the downloads waiting for their turn, oldest first, while there is room. Main queue.
	private func _startQueued() {
		var room = Self.maxActiveDownloads - _activeCount
		for download in downloads where download.isQueued && room > 0 {
			download.isQueued = false
			room -= 1
			_continue(download)
			if #available(iOS 26.0, *) {
				BackgroundTaskManager.shared.startTask(for: download.id, filename: download.fileName)
			}
		}
		_updateKeepAwake(downloads)
	}

	/// Continues `download` the way it was going: in parts from what was received, or over one connection.
	private func _continue(_ download: Download) {
		download.retryAction = nil
		download.retryGeneration += 1

		if let plan = download.plan {
			_startParts(download, plan: plan, parts: DownloadStore.load(download.id)?.parts)
		} else if download.task != nil || download.resumeData != nil {
			_restart(download)
		} else {
			_begin(download)
		}
	}

	static let browserUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

	/// Starts the download again over one connection, from where it stopped when the server sent resume data.
	private func _restart(_ download: Download) {
		let task: URLSessionDownloadTask
		if let resumeData = download.resumeData {
			task = _session.downloadTask(withResumeData: resumeData)
		} else {
			var request = URLRequest(url: download.url)
			if download.usesBrowserUserAgent {
				request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
			}
			task = _session.downloadTask(with: request)
		}
		download.resumeData = nil
		download.task = task
		download.resetSpeed()
		task.resume()
	}

	// MARK: Several connections

	/// Files from servers that send parts are downloaded here, over several connections when they are big
	/// (see SegmentedTransfer), and what was received is kept; the rest over one connection, as before.
	private func _begin(_ download: Download) {
		guard ["http", "https"].contains(download.url.scheme?.lowercased() ?? "") else {
			_restart(download)
			return
		}

		download.isProbing = true
		let url = download.url
		let wantsBrowser = download.usesBrowserUserAgent
		Task.detached(priority: .userInitiated) { [weak self] in
			var userAgent = wantsBrowser ? DownloadManager.browserUserAgent : nil
			var result = await SegmentedTransfer.probe(url, userAgent: userAgent)
			// Some hosts refuse (401/403) what does not look like a browser.
			if case .noParts(let status) = result, status == 401 || status == 403, userAgent == nil {
				let asBrowser = await SegmentedTransfer.probe(url, userAgent: DownloadManager.browserUserAgent)
				if case .parts = asBrowser {
					result = asBrowser
					userAgent = DownloadManager.browserUserAgent
				}
			}

			let probe = result
			let usesBrowser = userAgent != nil
			await MainActor.run {
				download.isProbing = false
				// Cancelled or paused meanwhile?
				guard let self, self.getDownload(by: download.id) === download, !download.isPaused else { return }

				switch probe {
				case .parts(let plan):
					download.usesBrowserUserAgent = usesBrowser
					download.networkRetries = 0
					download.onlineProbeFailures = 0
					download.totalBytes = plan.total
					guard self._checkSpace(download, total: plan.total) else { return }
					download.plan = plan
					self._startParts(download, plan: plan, parts: nil)
				case .noParts:
					// The usual download, over one connection, with its own retries and messages.
					self._restart(download)
				case .unreachable(let error):
					if NetworkMonitor.shared.isOnline {
						download.onlineProbeFailures += 1
						if download.onlineProbeFailures >= Self.maxOnlineProbeRetries {
							// There is a network but the question gets no answer: download it the usual way.
							self._restart(download)
							return
						}
					}
					self._retryLater(download, error: error, giveUpWhenOnline: false) { [weak self] in
						self?._begin(download)
					}
				}
			}
		}
	}

	/// Downloads `download` in parts. `parts`: what it received before (saved on disk), to continue from there.
	private func _startParts(_ download: Download, plan: SegmentedTransfer.Plan, parts: [SegmentedTransfer.PartState]?) {
		let transfer = SegmentedTransfer(
			url: download.url,
			plan: plan,
			file: DownloadStore.partFile(for: download.id),
			restoring: parts,
			userAgent: download.usesBrowserUserAgent ? Self.browserUserAgent : nil
		)
		download.transfer = transfer
		download.plan = plan
		download.totalBytes = plan.total
		download.resetSpeed()
		if let parts {
			// Shows what was kept straight away, before the first new byte.
			let received = parts.reduce(0) { $0 + $1.received }
			download.bytesDownloaded = received
			download.progress = Double(received) / Double(max(plan.total, 1))
		}

		let id = download.id
		let url = download.url
		let usesBrowser = download.usesBrowserUserAgent
		// Only this transfer saves the download from now on: a late save from the one before it (paused just
		// before) can't overwrite what this one received.
		let owner = UUID()
		DownloadStore.begin(id, owner: owner)
		transfer.onCheckpoint = { parts in
			DownloadStore.save(
				DownloadStore.Record(
					id: id,
					url: url,
					usesBrowserUserAgent: usesBrowser,
					plan: plan,
					parts: parts,
					install: nil,
					saved: Date()
				),
				owner: owner
			)
		}

		transfer.onWaitingChange = { [weak download] waiting in
			DispatchQueue.main.async {
				guard let download, download.transfer === transfer else { return }
				download.setWaiting(waiting)
			}
		}

		transfer.onProgress = { [weak download] received, total in
			DispatchQueue.main.async {
				guard let download else { return }
				// New data: the connection is back (also when the wait was only seen by NetworkMonitor).
				if received > download.bytesDownloaded, download.isWaitingForNetwork {
					download.setWaiting(false)
				}
				download.progress = Double(received) / Double(max(total, 1))
				download.bytesDownloaded = received
				download.totalBytes = total
				download.noteProgress(received)
				if #available(iOS 26.0, *) {
					BackgroundTaskManager.shared.updateProgress(for: download.id, progress: download.overallProgress)
				}
			}
		}

		transfer.onFinish = { [weak self] result in
			DispatchQueue.main.async {
				guard let self, self.getDownload(by: download.id) === download, download.transfer === transfer else {
					// Cancelled meanwhile (cancelling deletes the file). Paused meanwhile: the file stays,
					// the download continues from it.
					return
				}
				download.transfer = nil
				download.setWaiting(false)

				switch result {
				case .success(let file):
					let fileName = plan.suggestedFileName ?? download.fileName
					// Downloaded: the next download in the queue can start while this one is imported.
					download.isDownloaded = true
					download.resetSpeed()
					self._startQueued()
					DispatchQueue.global(qos: .userInitiated).async {
						self._open(download, downloadedFile: file, fileName: fileName)
					}
				case .failure(let error):
					DownloadStore.remove(download.id)
					if Self._isFileError(error) {
						// No space left, ...: another download would fail the same way.
						self._fail(download, error: error)
						return
					}
					// The usual download, over one connection, with its own retries and messages.
					print("Download \(download.id) in parts stopped (\(error)), downloading it over one connection")
					download.plan = nil
					download.progress = 0
					download.bytesDownloaded = 0
					self._restart(download)
				}
			}
		}

		transfer.start()
	}

	/// Errors writing the file (no space left...), as opposed to the server or the network.
	private static func _isFileError(_ error: Error) -> Bool {
		if let failure = error as? SegmentedTransfer.Failure {
			if case .cannotCreateFile = failure { return true }
			return false
		}
		let domain = (error as NSError).domain
		return domain == NSCocoaErrorDomain || domain == NSPOSIXErrorDomain
	}

    func cancelDownload(_ download: Download) {
		// Leave the list first, so the "cancelled" error that follows is not taken for a network error.
        if let index = downloads.firstIndex(where: { $0.id == download.id }) {
            downloads.remove(at: index)
            if #available(iOS 26.0, *) {
                BackgroundTaskManager.shared.stopTask(for: download.id, success: false)
            }
        }
		download.retryAction = nil
		download.retryGeneration += 1
        download.task?.cancel()
		download.transfer?.cancel()
		download.transfer = nil
		DownloadStore.remove(download.id)
		_startQueued()
    }

	/// Downloads and imports the user started (Import from Files / URL, an .ipa shared to Ofuq), shown at the top.
	func isManualDownload(_ string: String) -> Bool {
		return string.contains("FeatherManualDownload") || string.hasPrefix("OfuqShared_")
	}

	func getDownload(by id: String) -> Download? {
		return downloads.first(where: { $0.id == id })
	}

	func getDownloadIndex(by id: String) -> Int? {
		return downloads.firstIndex(where: { $0.id == id })
	}

	func getDownloadTask(by task: URLSessionDownloadTask) -> Download? {
		return downloads.first(where: { $0.task == task })
	}

	// MARK: Kept across launches

	/// Ofuq: downloads that were not finished when Ofuq was closed continue from where they stopped, and the
	/// ones started with Install in the store are still signed and installed. Called once at launch.
	func restoreSavedDownloads() {
		for record in DownloadStore.loadAll() {
			guard
				getDownload(by: record.id) == nil,
				!downloads.contains(where: { $0.url == record.url })
			else {
				continue
			}

			let download = Download(id: record.id, url: record.url)
			download.usesBrowserUserAgent = record.usesBrowserUserAgent
			if let install = record.install {
				DownloadStore.setInstall(install, for: record.id)
			}
			downloads.append(download)

			if let install = record.install {
				StoreInstaller.shared.restoreInstall(
					id: record.id,
					bundleID: install.bundleID,
					certificateUUID: install.certificateUUID
				)
			}
			// Shows what was kept straight away.
			let received = record.parts.reduce(0) { $0 + $1.received }
			download.plan = record.plan
			download.totalBytes = record.plan.total
			download.bytesDownloaded = received
			download.progress = Double(received) / Double(max(record.plan.total, 1))

			if record.isPaused == true {
				// Paused by the user: stays paused until a tap on its circle.
				download.isPaused = true
				DownloadStore.setPaused(true, for: record.id)
			} else if _activeCount > Self.maxActiveDownloads {
				download.isQueued = true
			} else {
				print("Download \(record.id) continues from what was saved")
				_startParts(download, plan: record.plan, parts: record.parts)
				if #available(iOS 26.0, *) {
					BackgroundTaskManager.shared.startTask(for: record.id, filename: download.fileName)
				}
			}
		}
		_updateKeepAwake(downloads)
	}

	/// Saves what every download received (Ofuq goes to the background, or is closed).
	private func _saveProgress() {
		for download in downloads {
			download.transfer?.checkpointNow()
		}
	}

	// MARK: Network / background

	/// Waits, then runs `action` (another try), or at once when the network comes back. The download shows
	/// "Waiting for connection…" meanwhile. `giveUpWhenOnline`: when iOS says there is a network and the server
	/// still can't be reached after several tries, the download stops with `error` (a host that is gone).
	/// Without network it waits as long as needed. Main queue.
	private func _retryLater(_ download: Download, error: Error, giveUpWhenOnline: Bool, _ action: @escaping () -> Void) {
		download.networkRetries += 1
		if giveUpWhenOnline, NetworkMonitor.shared.isOnline, download.networkRetries > Self.maxOnlineNetworkRetries {
			_fail(download, error: error)
			return
		}

		download.setWaiting(true)
		download.retryAction = action
		download.retryGeneration += 1
		let generation = download.retryGeneration
		let delay = min(pow(2.0, Double(download.networkRetries)), 30) // 2, 4, 8, 16, 30, 30... seconds
		print("Download \(download.id) waits for the connection (\(error.localizedDescription)), next try in \(Int(delay)) s")

		DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak download] in
			guard let self, let download, download.retryGeneration == generation else { return }
			self._runRetry(download)
		}
	}

	/// Runs the try `download` waits for, if any. Main queue.
	private func _runRetry(_ download: Download) {
		guard
			let action = download.retryAction,
			getDownload(by: download.id) === download,
			!download.isPaused
		else {
			return
		}
		download.retryAction = nil
		download.retryGeneration += 1
		action()
	}

	/// The network is back (or Ofuq is on screen again): every waiting download tries at once.
	private func _retryWaitingNow() {
		for download in downloads where !download.isPaused {
			_runRetry(download)
			download.transfer?.retryNow()
		}
	}

	private func _networkChanged(online: Bool) {
		if online {
			_retryWaitingNow()
			return
		}
		for download in downloads where !download.isPaused && !download.isQueued && !download.onlyArchiving && !download.isDownloaded {
			download.setWaiting(true)
		}
	}

	private func _appBecameActive() {
		// Paused by iOS in the background: continue now.
		for download in downloads where download.isPaused && download.pausedBySystem {
			resumeDownload(download)
		}
		_retryWaitingNow()
	}

	/// Ofuq (iOS 26): iOS ended the background time of this download (no progress for a while, or Stop in
	/// its banner). When silent audio keeps Ofuq awake, or Ofuq is on screen, the download goes on. Otherwise
	/// it is paused now, with what it received saved, and continues when Ofuq is opened again.
	func backgroundTimeEnded(for id: String) {
		guard let download = getDownload(by: id), !download.isQueued, !download.isDownloaded else { return }
		if BackgroundAudioManager.shared.isKeepingAwake || UIApplication.shared.applicationState == .active {
			download.transfer?.checkpointNow()
			return
		}
		pauseDownload(download, bySystem: true)
	}

	/// Keeps Ofuq awake in the background while something downloads or imports.
	private func _updateKeepAwake(_ downloads: [Download]) {
		if downloads.contains(where: { !$0.isPaused && !$0.isQueued }) {
			BackgroundAudioManager.shared.hold(Self._keepAwakeReason)
		} else {
			BackgroundAudioManager.shared.release(Self._keepAwakeReason)
		}
	}

	// MARK: Space

	/// Ofuq: compares the free space with the size of the file once it is known. A file that can't fit is
	/// stopped straight away, instead of failing at the end; when the app may not fit once unpacked, signed
	/// and installed (about 2.5 times the file), the user is told and can cancel. False when stopped.
	/// Main queue.
	private func _checkSpace(_ download: Download, total: Int64) -> Bool {
		guard !download.spaceChecked, total > 0 else { return true }
		download.spaceChecked = true
		guard let available = Self._availableSpace() else { return true }

		let left = max(total - download.bytesDownloaded, 0)
		if available < left + Self._spaceMargin {
			download.task?.cancel()
			download.task = nil
			download.transfer?.cancel()
			download.transfer = nil
			_fail(download, error: DownloadError.notEnoughSpace(needed: total, available: available))
			return false
		}

		let comfortable = Int64(Double(total) * 2.5)
		if available < comfortable, UIApplication.topViewController() != nil {
			UIAlertController.showAlert(
				title: .localized("Space may not be enough"),
				message: .localized(
					"This app is %@. Unpacking, signing and installing it can take about %@, and %@ is free.",
					arguments: total.formattedByteCount, comfortable.formattedByteCount, available.formattedByteCount
				),
				actions: [
					UIAlertAction(title: .localized("Cancel Download"), style: .destructive) { [weak self] _ in
						self?.cancelDownload(download)
					},
					UIAlertAction(title: .localized("Continue"), style: .cancel)
				]
			)
		}
		return true
	}

	/// Kept free after a download, for iOS.
	private static let _spaceMargin: Int64 = 200 * 1024 * 1024

	/// Free space for something the user asked for (iOS may also clear caches for it).
	private static func _availableSpace() -> Int64? {
		let values = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
		return values?.volumeAvailableCapacityForImportantUsage
	}

	// MARK: Retry / failure

	/// Errors worth another try, other than the network ones (see SegmentedTransfer.isConnectivityError).
	private static func _isRetryable(_ error: NSError) -> Bool {
		guard error.domain == NSURLErrorDomain else { return false }
		switch error.code {
		case NSURLErrorSecureConnectionFailed,
			 NSURLErrorResourceUnavailable:
			return true
		default:
			return false
		}
	}

	private static func _isRetryable(statusCode: Int) -> Bool {
		statusCode == 408 || statusCode == 429 || statusCode >= 500
	}

	/// Answers that usually mean the temporary link expired, not that the app is gone: GitHub and most CDNs
	/// redirect to a signed link valid for about an hour, and a resumed or retried download goes back to that
	/// expired link and gets 403. Asking the original link again gives a fresh one.
	private static func _needsFreshLink(statusCode: Int) -> Bool {
		statusCode == 401 || statusCode == 403 || statusCode == 410 || statusCode == 416
	}

	/// Retries `download` (over one connection) after a short wait, or reports `error` once the retries are
	/// used up. A lost connection waits for the network instead. Must be called on the main queue.
	private func _retryOrFail(_ download: Download, error: Error, retryable: Bool) {
		if SegmentedTransfer.isConnectivityError(error) {
			_retryLater(download, error: error, giveUpWhenOnline: true) { [weak self] in
				self?._restart(download)
			}
			return
		}

		guard retryable, download.retries < Self.maxRetries else {
			_fail(download, error: error)
			return
		}

		download.retries += 1
		let delay = pow(2.0, Double(download.retries)) // 2, 4, 8 seconds
		print("Download \(download.id) failed (\(error.localizedDescription)), retry \(download.retries) of \(Self.maxRetries) in \(Int(delay)) s")

		DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
			// Cancelled or paused by the user meanwhile?
			guard let self, self.getDownload(by: download.id) === download, !download.isPaused else { return }
			self._restart(download)
		}
	}

	/// Removes a download that could not finish and tells the user why. Must be called on the main queue.
	private func _fail(_ download: Download, error: Error) {
		// The store shows its own message for the apps it installs.
		let handledByStore = StoreInstaller.shared.handles(download.id)
		DownloadStore.remove(download.id)
		download.retryAction = nil

		NotificationCenter.default.post(
			name: .ofuqPackageImportFailed,
			object: download.id,
			userInfo: ["error": error]
		)

		if let index = getDownloadIndex(by: download.id) {
			downloads.remove(at: index)
		}
		if #available(iOS 26.0, *) {
			BackgroundTaskManager.shared.stopTask(for: download.id, success: false)
		}
		_startQueued()

		UINotificationFeedbackGenerator().notificationOccurred(.error)
		if !handledByStore {
			UIAlertController.showAlertWithOk(
				title: .localized("Download Failed"),
				message: "\(download.fileName)\n\n\(error.localizedDescription)"
			)
		}
	}
}

extension DownloadManager: URLSessionDownloadDelegate {

	func handlePachageFile(
		url: URL,
		dl: Download?,
		completion: @escaping (Error?) -> Void
	) {
		FR.handlePackageFile(url, download: dl) { err in
			if let error = err {
				let generator = UINotificationFeedbackGenerator()
				generator.notificationOccurred(.error)
				print("Package handling error: \(error.localizedDescription)")
				if let nsError = error as? NSError {
					if nsError.domain == NSPOSIXErrorDomain && nsError.code == 28 {
						print("No space left on device")
					} else if nsError.domain == NSCocoaErrorDomain {
						print("Cocoa error: \(nsError.localizedDescription)")
					}
				}
				let errorString = String(describing: error)
				if errorString.contains("notEnoughDiskSpace") {
					print("Not enough disk space for extraction")
				} else if errorString.contains("payloadNotFound") {
					print("Payload folder not found in archive")
				}
			}
			DispatchQueue.main.async {
				// Ofuq: lets the store sign and install the app as soon as it is imported.
				// Posted before the download leaves the list, see StoreInstaller.
				if let dl = dl {
					var info: [AnyHashable: Any]? = nil
					if let err {
						info = ["error": err]
					}
					NotificationCenter.default.post(
						name: err == nil ? .ofuqPackageImported : .ofuqPackageImportFailed,
						object: dl.id,
						userInfo: info
					)
				}
				if let dl = dl, let index = DownloadManager.shared.getDownloadIndex(by: dl.id) {
					DownloadManager.shared.downloads.remove(at: index)
					if #available(iOS 26.0, *) {
						BackgroundTaskManager.shared.stopTask(for: dl.id, success: err == nil)
					}
				}
				// Ofuq: an app the store installs gets "ready to install" once signed instead (see StoreInstaller).
				if err == nil, !(dl.map { StoreInstaller.shared.handles($0.id) } ?? false) {
					self._notifyDownloadCompleted(fileName: url.lastPathComponent)
				}
				completion(err)
			}
		}
	}

	func handlePachageFile(url: URL, dl: Download?) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			self.handlePachageFile(url: url, dl: dl) { err in
				if let error = err {
					continuation.resume(throwing: error)
				} else {
					continuation.resume()
				}
			}
		}
	}

	func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
		guard let download = getDownloadTask(by: downloadTask) else { return }

		// A 404 or 500 page is "downloaded" like any file; do not open it as a package.
		if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
			let status = http.statusCode
			DispatchQueue.main.async {
				guard self.getDownload(by: download.id) === download else { return }
				download.resumeData = nil

				// Once: start over from the original link (a fresh signed redirect), looking like Safari.
				if Self._needsFreshLink(statusCode: status), !download.restartedFresh {
					download.restartedFresh = true
					download.usesBrowserUserAgent = true
					print("Download \(download.id) refused with \(status), starting again from the original link")
					self._restart(download)
					return
				}

				self._retryOrFail(
					download,
					error: DownloadError.httpStatus(status),
					retryable: Self._isRetryable(statusCode: status)
				)
			}
			return
		}

		DispatchQueue.main.async {
			// Downloaded: the next download in the queue can start while this one is imported.
			download.isDownloaded = true
			download.resetSpeed()
			self._startQueued()
		}
		_open(
			download,
			downloadedFile: location,
			fileName: downloadTask.response?.suggestedFilename ?? download.fileName
		)
	}

	/// Moves a downloaded file to the downloads folder and imports it. Not on the main queue: the file is
	/// moved straight away (the system deletes `location` of a download task when the delegate call returns).
	private func _open(_ download: Download, downloadedFile location: URL, fileName: String) {
		var downloadDir: URL
		if !OptionsManager.shared.options.saveAppStoreDownloadsToDownloadsFolder {
			let tempDirectory = FileManager.default.temporaryDirectory
			downloadDir = tempDirectory.appendingPathComponent("FeatherDownloads", isDirectory: true)
		} else {
			downloadDir = URL.documentsDirectory.appendingPathComponent("Downloads")
		}

		do {
			try FileManager.default.createDirectoryIfNeeded(at: downloadDir)
			let destinationURL = downloadDir.appendingPathComponent(fileName)
			try FileManager.default.removeFileIfNeeded(at: destinationURL)
			try FileManager.default.moveItem(at: location, to: destinationURL)
			// Ofuq: downloaded; nothing to continue at the next launch any more.
			DownloadStore.remove(download.id)
			self.handlePachageFile(url: destinationURL, dl: download) { err in
				if let error = err {
					print("Error handling downloaded file: \(error.localizedDescription)")
				}
			}
		} catch {
			print("Error handling downloaded file: \(error.localizedDescription)")
			DispatchQueue.main.async {
				guard self.getDownload(by: download.id) === download else { return }
				self._fail(download, error: error)
			}
		}
	}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let download = getDownloadTask(by: downloadTask) else { return }

        DispatchQueue.main.async {
            download.progress = totalBytesExpectedToWrite > 0
			? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
			: 0
            download.bytesDownloaded = totalBytesWritten
            download.totalBytes = totalBytesExpectedToWrite
			download.networkRetries = 0
			download.setWaiting(false)
			download.noteProgress(totalBytesWritten)
			if !download.spaceChecked, totalBytesExpectedToWrite > 0, self.getDownload(by: download.id) === download {
				guard self._checkSpace(download, total: totalBytesExpectedToWrite) else { return }
			}
            if #available(iOS 26.0, *) {
                BackgroundTaskManager.shared.updateProgress(for: download.id, progress: download.overallProgress)
            }
        }
    }

	func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
		guard let downloadTask = task as? URLSessionDownloadTask else { return }
		DispatchQueue.main.async {
			self.getDownloadTask(by: downloadTask)?.setWaiting(true)
		}
	}

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard
			let error,
			let downloadTask = task as? URLSessionDownloadTask
		else {
			return
		}

		DispatchQueue.main.async {
			// A download cancelled or paused by the user has no task here any more; a retried one has a new task.
			guard let download = self.getDownloadTask(by: downloadTask) else { return }

			let nsError = error as NSError
			// Lets the next try continue from where this one stopped, when the server supports it.
			download.resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
			self._retryOrFail(download, error: error, retryable: Self._isRetryable(nsError))
		}
    }


    private func _notifyDownloadCompleted(fileName: String) {
        guard OptionsManager.shared.options.notifications else { return }
        let content = UNMutableNotificationContent()
        content.title = String.localized("Download Completed")
        content.body = fileName
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false)
        let request = UNNotificationRequest(
            identifier: "download.\(fileName)",
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error { print("Failed to schedule notification: \(error.localizedDescription)") }
        }
    }
}
