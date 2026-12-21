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
//  Ofuq: the download queue.
//  - Two downloads run at a time, the others wait their turn ("Waiting"), so the first app is ready sooner.
//  - A download can be paused and continued; big files continue from the bytes they already have, even after
//    Ofuq was closed (see DownloadStore and SegmentedTransfer).
//  - Without network, or on mobile data with "Download on Wi-Fi Only", downloads wait and continue by
//    themselves when the network allows it (see NetworkWatcher), instead of failing.
//  - When iOS is about to suspend Ofuq in the background, the missing parts are handed to iOS, which goes on
//    downloading them while Ofuq is suspended (see BackgroundTransfer).
//  - Every file is checked before it is opened: a complete IPA, and the store's SHA-256 when it gives one
//    (see DownloadIntegrity).
//

import Foundation
import Combine
import UIKit.UIImpactFeedbackGenerator
import SwiftUI // For ByteCountFormatter
import UserNotifications

// Import the error handlers module
@_exported import class UIKit.UIImpactFeedbackGenerator

class Download: Identifiable, @unchecked Sendable, ObservableObject {
	/// Ofuq: where the download is in the queue.
	enum State: Equatable {
		/// Waiting for a free place in the queue.
		case queued
		case active
		/// Paused by the user.
		case paused
		/// No network: continues by itself when it comes back.
		case waitingForNetwork
		/// "Download on Wi-Fi Only" and the iPhone is on mobile data.
		case waitingForWiFi
		/// iOS downloads the rest while Ofuq is in the background (see BackgroundTransfer).
		case background
		/// The file is checked (see DownloadIntegrity).
		case verifying
	}

	@Published var progress: Double = 0.0
	@Published var bytesDownloaded: Int64 = 0
	@Published var totalBytes: Int64 = 0
	@Published var unpackageProgress: Double = 0.0
	@Published var state: State = .queued
	/// Bytes per second, smoothed; 0 when nothing is received.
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
		let amounts = totalBytes > 0 ? "\(downloadedStr) / \(totalStr)" : downloadedStr

		switch state {
		case .queued:
			return .localized("Waiting")
		case .paused:
			return totalBytes > 0 ? "\(String.localized("Paused")) • \(amounts)" : .localized("Paused")
		case .waitingForNetwork:
			return .localized("Waiting for the network")
		case .waitingForWiFi:
			return .localized("Waiting for Wi-Fi")
		case .verifying:
			return .localized("Checking the file")
		case .background:
			return "\(String.localized("Downloading in the background")) • \(amounts)"
		case .active:
			var text = "\(amounts) (\(Int(progress * 100))%)"
			if speed > 0 {
				text += " • \(Int64(speed).formattedByteCount)/s"
				if let eta = etaText {
					text += " • \(eta)"
				}
			}
			return text
		}
	}

	/// "2 min left", while the speed is known.
	var etaText: String? {
		guard speed > 1, totalBytes > bytesDownloaded else { return nil }
		let seconds = Double(totalBytes - bytesDownloaded) / speed
		guard seconds.isFinite, seconds < 24 * 3600 else { return nil }
		let formatter = DateComponentsFormatter()
		formatter.unitsStyle = .short
		formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : (seconds >= 60 ? [.minute] : [.second])
		formatter.maximumUnitCount = 2
		guard let text = formatter.string(from: max(seconds, 1)) else { return nil }
		return .localized("%@ left", arguments: text)
	}

	/// The app's name when the store gave it, otherwise the file name.
	var title: String { displayName ?? fileName }

    var task: URLSessionDownloadTask?
    var resumeData: Data?
	/// How many times this download was retried after a network or server error.
	var retries: Int = 0
	/// Set once the download was started again from its original link after the server refused it (403, ...).
	var restartedFresh = false
	/// Sends a Safari user agent: some hosts refuse (403) downloads that do not look like a browser.
	var usesBrowserUserAgent = false
	/// Ofuq: the download over several connections, while it runs (see SegmentedTransfer).
	var transfer: SegmentedTransfer?
	/// Set while asking the server whether the file can be downloaded in parts.
	var isProbing = false
	/// Ofuq: the size the free space was last compared with (once per size: the store's, then the server's).
	var spaceCheckedFor: Int64?

	/// Ofuq: what the store knows about the file, checked once it is downloaded (see DownloadIntegrity).
	var expectedSize: Int64?
	var expectedSHA256: String?
	/// Ofuq: the app's name, shown instead of the file name.
	var displayName: String?
	/// Ofuq: what the store needs to sign and install the app after a relaunch.
	var storeInstall: SavedDownload.StoreInstall?
	/// Ofuq: what is kept on disk of a download in parts (see DownloadStore).
	var saved: SavedDownload?
	var isPausedByUser = false
	/// Waits for "Download on Wi-Fi Only" or the network after this many tries while the network looked fine.
	var networkRetries = 0
	/// Restored at launch, until Ofuq knows whether iOS is still downloading it in the background.
	var isRestoring = false
	/// Restored while Ofuq was launched in the background: continues once Ofuq is opened.
	var resumesWhenActive = false
	/// The bytes the file had when the rest was handed to iOS (see BackgroundTransfer).
	var backgroundBase: Int64 = 0
	/// For `speed`.
	var speedSample: (date: Date, bytes: Int64)?
	/// The system's progress card of iOS 26 was asked for.
	var keepsAlive = false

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
		self.state = onlyArchiving ? .active : .queued
    }

	/// Updates `speed` from the bytes received so far. Main queue.
	func sampleSpeed() {
		let now = Date()
		guard let sample = speedSample else {
			speedSample = (now, bytesDownloaded)
			return
		}
		let elapsed = now.timeIntervalSince(sample.date)
		guard elapsed >= 1 else { return }
		let instant = Double(max(0, bytesDownloaded - sample.bytes)) / elapsed
		speed = speed == 0 ? instant : speed * 0.7 + instant * 0.3
		speedSample = (now, bytesDownloaded)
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

	/// Retries after a network or server error, waiting 2, 4 then 8 seconds.
	static let maxRetries = 3
	/// Ofuq: downloads at the same time; the others wait their turn.
	static let maxActive = 2

    @Published var downloads: [Download] = []

	var manualDownloads: [Download] {
		downloads.filter { isManualDownload($0.id) }
	}

    private var _session: URLSession!
	private var _cancellables = Set<AnyCancellable>()
	/// Time asked to iOS when Ofuq goes to the background with downloads in parts running.
	private var _backgroundTask: UIBackgroundTaskIdentifier = .invalid
	private var _lastWifiOnly = NetworkWatcher.wifiOnly

    private func _updateBackgroundAudioState() {
        if #unavailable(iOS 26.0) {
			let running = downloads.contains { download in
				switch download.state {
				case .active, .queued, .verifying, .waitingForNetwork, .waitingForWiFi:
					return true
				case .paused, .background:
					return download.onlyArchiving
				}
			}
            if running {
                BackgroundAudioManager.shared.start()
            } else  {
                BackgroundAudioManager.shared.stop()
            }
        }
    }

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

		NetworkWatcher.shared.onChange = { [weak self] in
			self?._networkChanged()
		}
		NetworkWatcher.shared.start()

		let background = BackgroundTransfer.shared
		background.onProgress = { [weak self] id, written in
			self?._backgroundProgress(id, written: written)
		}
		background.onFinished = { [weak self] id in
			self?._backgroundFinished(id)
		}
		background.onFailed = { [weak self] id, error in
			self?._backgroundFailed(id, error: error)
		}

		let center = NotificationCenter.default
		center.publisher(for: UIApplication.didEnterBackgroundNotification)
			.sink { [weak self] _ in self?._appDidEnterBackground() }
			.store(in: &_cancellables)
		center.publisher(for: UIApplication.willEnterForegroundNotification)
			.sink { [weak self] _ in self?._endBackgroundTask() }
			.store(in: &_cancellables)
		center.publisher(for: UIApplication.didBecomeActiveNotification)
			.sink { [weak self] _ in self?._appDidBecomeActive() }
			.store(in: &_cancellables)
		// "Download on Wi-Fi Only" turned on or off.
		center.publisher(for: UserDefaults.didChangeNotification)
			.receive(on: DispatchQueue.main)
			.sink { [weak self] _ in
				guard let self, NetworkWatcher.wifiOnly != self._lastWifiOnly else { return }
				self._lastWifiOnly = NetworkWatcher.wifiOnly
				self._networkChanged()
			}
			.store(in: &_cancellables)

		// A download that left the list frees its place for the next one.
		$downloads
			.map(\.count)
			.removeDuplicates()
			.receive(on: DispatchQueue.main)
			.sink { [weak self] _ in
				self?._pump()
				self?._updateBackgroundAudioState()
			}
			.store(in: &_cancellables)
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

	/// Starts downloading `url` (or continues it when it is already in the list).
	/// - Parameters:
	///   - displayName: the app's name, shown instead of the file name.
	///   - expectedSize/expectedSHA256: what the store gives about the file, checked once it is downloaded.
	///   - storeInstall: what the store needs to sign and install it after a relaunch.
    func startDownload(
		from url: URL,
		id: String = UUID().uuidString,
		displayName: String? = nil,
		expectedSize: Int64? = nil,
		expectedSHA256: String? = nil,
		storeInstall: SavedDownload.StoreInstall? = nil
	) -> Download {
		let url = Self.secureURL(url)

        if let existingDownload = downloads.first(where: { $0.url == url }) {
            resumeDownload(existingDownload)
            return existingDownload
        }
		let download = Download(id: id, url: url)
		download.displayName = displayName
		download.expectedSize = expectedSize
		download.expectedSHA256 = expectedSHA256
		download.storeInstall = storeInstall

        downloads.append(download)
		_keepAlive(download)
		_pump()
		_updateBackgroundAudioState()
        return download
    }

	func startArchive(
		from url: URL,
		id: String = UUID().uuidString
	) -> Download {
		let download = Download(id: id, url: url, onlyArchiving: true)
		downloads.append(download)
		_updateBackgroundAudioState()
		return download
	}

	/// Continues a paused or waiting download. Nothing happens for a download that is running.
    func resumeDownload(_ download: Download) {
		switch download.state {
		case .active, .verifying, .background:
			return
		case .queued, .paused, .waitingForNetwork, .waitingForWiFi:
			break
		}
		// Already downloading (for example a second tap on the same app): a new task would download it twice.
		if download.isProbing || download.transfer != nil || download.task?.state == .running {
			return
		}
		download.isPausedByUser = false
		download.resumesWhenActive = false
		download.networkRetries = 0
		if var saved = download.saved, saved.isPausedByUser {
			saved.isPausedByUser = false
			download.saved = saved
			DownloadStore.save(saved)
		}
		_keepAlive(download)
		download.state = .queued
		_pump()
		_updateBackgroundAudioState()
    }

	/// Pauses a download; it keeps what it has (see DownloadStore) and continues from there.
	func pauseDownload(_ download: Download) {
		guard !download.onlyArchiving else { return }
		switch download.state {
		case .paused, .verifying:
			return
		case .background:
			BackgroundTransfer.shared.cancel(download.id)
		case .active, .queued, .waitingForNetwork, .waitingForWiFi:
			break
		}
		download.isPausedByUser = true
		if var saved = download.saved {
			saved.isPausedByUser = true
			download.saved = saved
			DownloadStore.save(saved)
		}
		_suspend(download, to: .paused) { [weak self] in
			self?._pump()
		}
		_endKeepAlive(download, success: false)
		OfuqDownloadActivity.update(download)
		_updateBackgroundAudioState()
	}

	static let browserUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

	/// Starts the download again, from where it stopped when the server sent resume data.
	private func _restart(_ download: Download) {
		let task: URLSessionDownloadTask
		if let resumeData = download.resumeData {
			task = _session.downloadTask(withResumeData: resumeData)
		} else {
			var request = URLRequest(url: download.url)
			request.allowsExpensiveNetworkAccess = !NetworkWatcher.wifiOnly
			if download.usesBrowserUserAgent {
				request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
			}
			task = _session.downloadTask(with: request)
		}
		download.resumeData = nil
		download.task = task
		task.resume()
	}

	// MARK: Queue

	/// Starts waiting downloads while there is a free place and the network allows it. Main queue.
	private func _pump() {
		guard NetworkWatcher.shared.allowsDownloads else {
			let waiting = _waitingState()
			for download in downloads where download.state == .queued {
				download.state = waiting
				OfuqDownloadActivity.update(download)
			}
			return
		}

		var free = Self.maxActive - downloads.filter { $0.state == .active && !$0.onlyArchiving }.count
		for download in downloads where free > 0 && !download.onlyArchiving {
			switch download.state {
			case .queued, .waitingForNetwork, .waitingForWiFi:
				download.state = .active
				free -= 1
				_begin(download)
			default:
				continue
			}
		}
	}

	private func _waitingState() -> Download.State {
		NetworkWatcher.shared.isConnected ? .waitingForWiFi : .waitingForNetwork
	}

	/// The network changed, or "Download on Wi-Fi Only" was turned on or off. Main queue.
	private func _networkChanged() {
		if NetworkWatcher.shared.allowsDownloads {
			for download in downloads where download.state == .waitingForNetwork || download.state == .waitingForWiFi {
				download.state = .queued
			}
			_pump()
		} else {
			let waiting = _waitingState()
			for download in downloads where !download.onlyArchiving {
				switch download.state {
				case .active:
					_suspend(download, to: waiting)
				case .queued:
					download.state = waiting
				default:
					break
				}
				OfuqDownloadActivity.update(download)
			}
		}
		_updateBackgroundAudioState()
	}

	/// Stops the connections of `download`, keeping what it has, and puts it in `state`. Main queue.
	private func _suspend(_ download: Download, to state: Download.State, then done: (() -> Void)? = nil) {
		download.state = state
		download.speed = 0
		download.speedSample = nil

		if let transfer = download.transfer {
			download.transfer = nil
			transfer.pause { ranges in
				DispatchQueue.main.async {
					if var saved = download.saved {
						saved.ranges = ranges
						saved.isPausedByUser = download.isPausedByUser
						download.saved = saved
						DownloadStore.save(saved)
					}
					done?()
				}
			}
		} else if let task = download.task {
			download.task = nil
			task.cancel(byProducingResumeData: { data in
				DispatchQueue.main.async {
					download.resumeData = data
					done?()
				}
			})
		} else {
			done?()
		}
	}

	/// The network is missing (or a server stopped answering): wait, keeping what was downloaded. Main queue.
	private func _wait(_ download: Download) {
		download.state = _waitingState()
		download.speed = 0
		download.speedSample = nil
		OfuqDownloadActivity.update(download)

		if NetworkWatcher.shared.allowsDownloads {
			// The network looks fine: the server is not answering. Try again a few times, then give up.
			download.networkRetries += 1
			guard download.networkRetries <= 3 else {
				_fail(download, error: URLError(.timedOut))
				return
			}
			DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
				guard
					let self,
					self.getDownload(by: download.id) === download,
					download.state == .waitingForNetwork || download.state == .waitingForWiFi
				else {
					return
				}
				download.state = .queued
				self._pump()
			}
		}
		_pump()
	}

	// MARK: Several connections

	/// Big files from servers that allow it are downloaded over several connections at once
	/// (see SegmentedTransfer), the rest over one, as before.
	private func _begin(_ download: Download) {
		guard ["http", "https"].contains(download.url.scheme?.lowercased() ?? "") else {
			_restart(download)
			return
		}
		// A download over one connection that stopped: continue it the same way.
		if download.resumeData != nil {
			_restart(download)
			return
		}

		// The size the store gives: a file that can't fit stops before anything is downloaded.
		if let expected = download.expectedSize, !_checkSpace(download, total: expected) {
			return
		}

		download.isProbing = true
		let url = download.url
		let userAgent = download.usesBrowserUserAgent ? Self.browserUserAgent : nil
		let allowsExpensive = !NetworkWatcher.wifiOnly
		let saved = download.saved ?? DownloadStore.load(download.id)
		// The probe runs off the main queue (a nonisolated async call); the rest is back on the main queue.
		Task { @MainActor [weak self] in
			let plan = await SegmentedTransfer.probe(url, userAgent: userAgent, allowsExpensive: allowsExpensive)
			download.isProbing = false
			// Cancelled or paused by the user meanwhile?
			guard
				let self,
				self.getDownload(by: download.id) === download,
				download.state == .active
			else {
				return
			}
			if let plan {
				guard self._checkSpace(download, total: plan.total) else { return }
				// The same file as the saved part: continue it. Otherwise start over.
				var resuming: [SegmentedTransfer.Range]?
				if
					let saved,
					saved.total == plan.total,
					saved.validator == nil || plan.validator == nil || saved.validator == plan.validator,
					!saved.ranges.isEmpty
				{
					resuming = saved.ranges
				} else if saved != nil {
					DownloadStore.remove(download.id)
				}
				self._startParts(download, plan: plan, userAgent: userAgent, resuming: resuming)
			} else {
				if saved != nil {
					DownloadStore.remove(download.id)
					download.saved = nil
				}
				if !NetworkWatcher.shared.isConnected {
					self._wait(download)
					return
				}
				self._restart(download)
			}
		}
	}

	// MARK: Space

	/// Ofuq (from 1.9): compares the free space with the size of the file once it is known. A file that
	/// can't fit is stopped straight away instead of failing at the end; when the app may not fit once
	/// unpacked, signed and installed (about 2.5 times the file), the user is told and can cancel.
	/// False when stopped. Main queue.
	private func _checkSpace(_ download: Download, total: Int64) -> Bool {
		guard total > 0, download.spaceCheckedFor != total else { return true }
		let isFirstCheck = download.spaceCheckedFor == nil
		download.spaceCheckedFor = total
		guard let available = Self._availableSpace() else { return true }

		// A download in parts that continues already has its received parts on disk.
		let received = download.saved?.ranges.reduce(Int64(0)) { $0 + $1.received } ?? 0
		let left = max(total - received, 0)
		if available < left + Self._spaceMargin {
			_fail(download, error: DownloadError.notEnoughSpace(needed: total, available: available))
			return false
		}

		let comfortable = Int64(Double(total) * 2.5)
		if isFirstCheck, available < comfortable, UIApplication.topViewController() != nil {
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

	private func _startParts(
		_ download: Download,
		plan: SegmentedTransfer.Plan,
		userAgent: String?,
		resuming: [SegmentedTransfer.Range]?
	) {
		let transfer = SegmentedTransfer(
			url: download.url,
			plan: plan,
			userAgent: userAgent,
			file: DownloadStore.partURL(for: download.id),
			resuming: resuming,
			allowsExpensive: !NetworkWatcher.wifiOnly
		)
		download.transfer = transfer
		download.totalBytes = plan.total

		let template = SavedDownload(
			id: download.id,
			url: download.url,
			fileName: plan.suggestedFileName ?? download.fileName,
			total: plan.total,
			validator: plan.validator,
			ranges: resuming ?? [],
			usesBrowserUserAgent: download.usesBrowserUserAgent,
			expectedSize: download.expectedSize,
			expectedSHA256: download.expectedSHA256,
			displayName: download.displayName,
			store: download.storeInstall,
			isPausedByUser: false
		)
		download.saved = template
		DownloadStore.save(template)

		transfer.onCheckpoint = { [weak download] ranges in
			var saved = template
			saved.ranges = ranges
			DownloadStore.save(saved)
			DispatchQueue.main.async {
				download?.saved?.ranges = ranges
			}
		}

		transfer.onProgress = { [weak download] received, total in
			DispatchQueue.main.async {
				guard let download else { return }
				download.progress = Double(received) / Double(max(total, 1))
				download.bytesDownloaded = received
				download.totalBytes = total
				download.sampleSpeed()
				if #available(iOS 26.0, *) {
					BackgroundTaskManager.shared.updateProgress(
						for: download.id,
						progress: download.overallProgress,
						title: download.title
					)
				}
				OfuqDownloadActivity.update(download)
			}
		}

		transfer.onFinish = { [weak self] result in
			DispatchQueue.main.async {
				guard let self, self.getDownload(by: download.id) === download, download.transfer === transfer else {
					return
				}
				download.transfer = nil

				switch result {
				case .success(let file):
					self._open(download, downloadedFile: file, fileName: template.fileName)
				case .failure(let error):
					if case SegmentedTransfer.Failure.offline = error {
						// The file keeps its parts; they continue when the network is back.
						self._wait(download)
						return
					}
					// The usual download, over one connection, with its own retries and messages.
					print("Download \(download.id) in parts stopped (\(error)), downloading it over one connection")
					DownloadStore.remove(download.id)
					download.saved = nil
					download.progress = 0
					download.bytesDownloaded = 0
					self._restart(download)
				}
			}
		}

		transfer.start()
		OfuqDownloadActivity.update(download)
	}

    func cancelDownload(_ download: Download) {
		// Leave the list first, so the "cancelled" error that follows is not taken for a network error.
        if let index = downloads.firstIndex(where: { $0.id == download.id }) {
            downloads.remove(at: index)
            _updateBackgroundAudioState()
			_endKeepAlive(download, success: false)
        }
        download.task?.cancel()
		download.transfer?.cancel()
		download.transfer = nil
		if download.state == .background {
			BackgroundTransfer.shared.cancel(download.id)
		}
		DownloadStore.remove(download.id)
		OfuqDownloadActivity.end(download, success: false)
		_pump()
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

	// MARK: Keep running in the background

	/// iOS 26: the system's progress card (Lock Screen, Dynamic Island) keeps Ofuq running while it downloads.
	/// Older iOS: silent audio when "Keep app running in background" is on, and the Live Activity.
	private func _keepAlive(_ download: Download) {
		guard !download.keepsAlive else { return }
		download.keepsAlive = true
		if #available(iOS 26.0, *) {
			BackgroundTaskManager.shared.startTask(for: download.id, filename: download.title)
		} else {
			OfuqDownloadActivity.start(download)
		}
	}

	private func _endKeepAlive(_ download: Download, success: Bool) {
		guard download.keepsAlive else { return }
		download.keepsAlive = false
		if #available(iOS 26.0, *) {
			BackgroundTaskManager.shared.stopTask(for: download.id, success: success)
		}
	}

	private func _appDidEnterBackground() {
		guard downloads.contains(where: { $0.transfer != nil }), _backgroundTask == .invalid else { return }
		_backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Ofuq downloads") { [weak self] in
			// Ofuq is about to be suspended: iOS downloads the rest.
			self?.handOffToBackground()
		}
	}

	private func _endBackgroundTask() {
		guard _backgroundTask != .invalid else { return }
		UIApplication.shared.endBackgroundTask(_backgroundTask)
		_backgroundTask = .invalid
	}

	private func _appDidBecomeActive() {
		_endBackgroundTask()
		for download in downloads where download.resumesWhenActive {
			download.resumesWhenActive = false
			resumeDownload(download)
		}
	}

	/// Hands the missing parts of the running downloads in parts (or of `id` only) to iOS, which downloads them
	/// while Ofuq is suspended (see BackgroundTransfer). Main queue.
	func handOffToBackground(_ id: String? = nil) {
		let targets = downloads.filter { $0.transfer != nil && (id == nil || $0.id == id) }
		let group = DispatchGroup()
		for download in targets {
			guard let transfer = download.transfer else { continue }
			download.transfer = nil
			download.state = .background
			download.speed = 0
			group.enter()
			transfer.pause { ranges in
				DispatchQueue.main.async {
					if var saved = download.saved {
						saved.ranges = ranges
						download.saved = saved
						download.backgroundBase = saved.received
						DownloadStore.save(saved)
						BackgroundTransfer.shared.handOff(saved)
					}
					OfuqDownloadActivity.update(download)
					group.leave()
				}
			}
		}
		group.notify(queue: .main) { [weak self] in
			guard id == nil else { return }
			self?._endBackgroundTask()
		}
	}

	private func _backgroundProgress(_ id: String, written: Int64) {
		guard let download = getDownload(by: id), download.state == .background else { return }
		download.bytesDownloaded = min(download.backgroundBase + written, max(download.totalBytes, 1))
		download.progress = Double(download.bytesDownloaded) / Double(max(download.totalBytes, 1))
		OfuqDownloadActivity.update(download)
	}

	private func _backgroundFinished(_ id: String) {
		guard let saved = DownloadStore.load(id), saved.isComplete else { return }
		let download = getDownload(by: id) ?? _restore(saved)
		download.isRestoring = false
		download.transfer = nil
		download.progress = 1
		download.bytesDownloaded = saved.total
		download.totalBytes = saved.total
		DispatchQueue.global(qos: .userInitiated).async {
			self._open(download, downloadedFile: DownloadStore.partURL(for: id), fileName: saved.fileName)
		}
	}

	private func _backgroundFailed(_ id: String, error: Error) {
		guard let download = getDownload(by: id), download.state == .background else { return }
		print("Background download \(id) stopped (\(error.localizedDescription)), it continues in Ofuq")
		BackgroundTransfer.shared.cancel(id)
		download.saved = DownloadStore.load(id) ?? download.saved
		if UIApplication.shared.applicationState == .active {
			download.state = .queued
			_pump()
		} else {
			download.state = .paused
			download.resumesWhenActive = true
		}
	}

	// MARK: Restore

	/// Downloads in parts that were running when Ofuq was closed come back: iOS may still be downloading them
	/// (see BackgroundTransfer), otherwise they continue (or stay paused when the user paused them).
	/// Called once at launch, on the main queue.
	func restorePausedDownloads() {
		let saved = DownloadStore.all()
		guard !saved.isEmpty else { return }
		var restored: [Download] = []
		for item in saved where getDownload(by: item.id) == nil {
			let download = _restore(item)
			download.isRestoring = true
			restored.append(download)
		}

		BackgroundTransfer.shared.activeDownloads { [weak self] running in
			guard let self else { return }
			for download in restored where download.isRestoring {
				download.isRestoring = false
				guard self.getDownload(by: download.id) === download else { continue }
				if running.contains(download.id) {
					download.state = .background
					download.backgroundBase = download.saved?.received ?? 0
				} else if let saved = download.saved, saved.isComplete {
					self._backgroundFinished(download.id)
				} else if !download.isPausedByUser {
					if UIApplication.shared.applicationState == .active {
						self.resumeDownload(download)
					} else {
						download.resumesWhenActive = true
					}
				}
			}
		}
	}

	/// A download back from disk, paused. Main queue.
	private func _restore(_ saved: SavedDownload) -> Download {
		let download = Download(id: saved.id, url: saved.url)
		download.saved = saved
		download.displayName = saved.displayName
		download.expectedSize = saved.expectedSize
		download.expectedSHA256 = saved.expectedSHA256
		download.storeInstall = saved.store
		download.usesBrowserUserAgent = saved.usesBrowserUserAgent
		download.isPausedByUser = saved.isPausedByUser
		download.totalBytes = saved.total
		download.bytesDownloaded = saved.received
		download.progress = Double(saved.received) / Double(max(saved.total, 1))
		download.state = .paused
		downloads.append(download)
		if let store = saved.store {
			StoreInstaller.shared.restorePending(id: saved.id, store: store)
		}
		return download
	}

	// MARK: Retry / failure

	/// Errors worth another try: a slow, dropped or not yet available connection.
	private static func _isRetryable(_ error: NSError) -> Bool {
		guard error.domain == NSURLErrorDomain else { return false }
		switch error.code {
		case NSURLErrorTimedOut,
			 NSURLErrorNetworkConnectionLost,
			 NSURLErrorNotConnectedToInternet,
			 NSURLErrorCannotConnectToHost,
			 NSURLErrorCannotFindHost,
			 NSURLErrorDNSLookupFailed,
			 NSURLErrorSecureConnectionFailed,
			 NSURLErrorCallIsActive,
			 NSURLErrorResourceUnavailable,
			 NSURLErrorDataNotAllowed,
			 NSURLErrorInternationalRoamingOff:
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

	/// Retries `download` after a short wait, or reports `error` once the retries are used up.
	/// Must be called on the main queue.
	private func _retryOrFail(_ download: Download, error: Error, retryable: Bool) {
		guard retryable, download.retries < Self.maxRetries else {
			// No network: wait for it with what was downloaded, instead of failing.
			if retryable, !NetworkWatcher.shared.allowsDownloads {
				download.retries = 0
				_wait(download)
				return
			}
			_fail(download, error: error)
			return
		}

		download.retries += 1
		let delay = pow(2.0, Double(download.retries)) // 2, 4, 8 seconds
		print("Download \(download.id) failed (\(error.localizedDescription)), retry \(download.retries) of \(Self.maxRetries) in \(Int(delay)) s")

		DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
			// Cancelled or paused by the user meanwhile?
			guard let self, self.getDownload(by: download.id) === download, download.state == .active else { return }
			self._restart(download)
		}
	}

	/// Removes a download that could not finish and tells the user why. Must be called on the main queue.
	private func _fail(_ download: Download, error: Error) {
		// The store shows its own message for the apps it installs.
		let handledByStore = StoreInstaller.shared.handles(download.id)

		NotificationCenter.default.post(
			name: .ofuqPackageImportFailed,
			object: download.id,
			userInfo: ["error": error]
		)

		if let index = getDownloadIndex(by: download.id) {
			downloads.remove(at: index)
		}
		DownloadStore.remove(download.id)
		_updateBackgroundAudioState()
		_endKeepAlive(download, success: false)
		OfuqDownloadActivity.end(download, success: false)

		UINotificationFeedbackGenerator().notificationOccurred(.error)
		if !handledByStore {
			UIAlertController.showAlertWithOk(
				title: .localized("Download Failed"),
				message: "\(download.title)\n\n\(error.localizedDescription)"
			)
		}
		_pump()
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
				}
				if let dl {
					DownloadManager.shared._endKeepAlive(dl, success: err == nil)
					OfuqDownloadActivity.end(dl, success: err == nil)
				}
				if err == nil {
					self._notifyDownloadCompleted(fileName: dl?.title ?? url.lastPathComponent)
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

		_open(
			download,
			downloadedFile: location,
			fileName: downloadTask.response?.suggestedFilename ?? download.fileName
		)
	}

	/// Moves a downloaded file to the downloads folder, checks it, and imports it. Not on the main queue: the
	/// file is moved straight away (the system deletes `location` of a download task when the delegate call
	/// returns).
	private func _open(_ download: Download, downloadedFile location: URL, fileName: String) {
		var downloadDir: URL
		if !OptionsManager.shared.options.saveAppStoreDownloadsToDownloadsFolder {
			let tempDirectory = FileManager.default.temporaryDirectory
			downloadDir = tempDirectory.appendingPathComponent("FeatherDownloads", isDirectory: true)
		} else {
			downloadDir = URL.documentsDirectory.appendingPathComponent("Downloads")
		}

		let destinationURL = downloadDir.appendingPathComponent(fileName)
		do {
			try FileManager.default.createDirectoryIfNeeded(at: downloadDir)
			try FileManager.default.removeFileIfNeeded(at: destinationURL)
			try FileManager.default.moveItem(at: location, to: destinationURL)
		} catch {
			print("Error handling downloaded file: \(error.localizedDescription)")
			DispatchQueue.main.async {
				guard self.getDownload(by: download.id) === download else { return }
				self._fail(download, error: error)
			}
			return
		}

		DispatchQueue.main.async {
			download.state = .verifying
			download.speed = 0
			OfuqDownloadActivity.update(download)
			// Its place in the queue is free while the file is checked and opened.
			self._pump()
		}

		let expectedSHA256 = download.expectedSHA256
		DispatchQueue.global(qos: .userInitiated).async {
			do {
				try DownloadIntegrity.verify(destinationURL, expectedSHA256: expectedSHA256)
			} catch {
				print("Downloaded file refused: \(error.localizedDescription)")
				try? FileManager.default.removeItem(at: destinationURL)
				DispatchQueue.main.async {
					guard self.getDownload(by: download.id) === download else { return }
					self._fail(download, error: error)
				}
				return
			}
			DownloadStore.forget(download.id)

			DispatchQueue.main.async {
				// Opened while Ofuq is in the background: say it is ready (the install sheet needs Ofuq open).
				if UIApplication.shared.applicationState != .active, StoreInstaller.shared.handles(download.id) {
					OfuqNotifications.post(
						id: "ofuq.download.\(download.id.md5)",
						title: .localized("Ready to Install"),
						body: .localized("%@ is downloaded. Open Ofuq to install it.", arguments: download.title)
					)
				}
			}

			self.handlePachageFile(url: destinationURL, dl: download) { err in
				if let error = err {
					print("Error handling downloaded file: \(error.localizedDescription)")
				}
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
			download.sampleSpeed()
            if #available(iOS 26.0, *) {
                BackgroundTaskManager.shared.updateProgress(
					for: download.id,
					progress: download.overallProgress,
					title: download.title
				)
            }
			OfuqDownloadActivity.update(download)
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
			// A download cancelled or paused by the user has no task any more; a retried one has a new task.
			guard let download = self.getDownloadTask(by: downloadTask) else { return }

			let nsError = error as NSError
			// Lets the next try continue from where this one stopped, when the server supports it.
			download.resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
			download.task = nil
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
