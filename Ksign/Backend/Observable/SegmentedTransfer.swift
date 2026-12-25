//
//  SegmentedTransfer.swift
//  Ofuq
//
//  Big files are downloaded over several connections at once: each connection asks the server for its own
//  part of the file (an HTTP range request) and writes it at its place in the file. Many hosts limit the
//  speed of each connection, so this is often much faster. Measured on 2026-11-14 on app hosts used by the
//  built-in sources, one connection against four: 0.9 → 2.1 MB/s, 3.0 → 5.8 MB/s, 5.1 → 6.1 MB/s and
//  4.8 → 5.5 MB/s (GitHub).
//
//  - It starts with 4 connections and adds one at a time, up to 8, while each new one makes the download
//    faster (a host that limits each connection); it stops adding as soon as one more brings nothing.
//  - Each part has its own URLSession, so it gets its own connection: inside one session, HTTP/2 would
//    send all the parts over a single connection.
//  - Every part asks the original link, so a host that redirects to a short-lived signed link (GitHub)
//    gives each connection its own.
//  - A part that fails is asked again from where it stopped.
//  - A connection that finishes early takes over half of the part with the most left, so one slow
//    connection does not hold the whole download back.
//  - The file and what each part already has are kept (see DownloadStore), so a download that was paused,
//    lost its network, or whose app was closed continues where it stopped instead of starting over.
//  - A server that does not allow parts, a small file, or a part that keeps failing: the download goes
//    the usual way, over one connection (see DownloadManager).
//

import Foundation

final class SegmentedTransfer: NSObject {
	struct Plan {
		let total: Int64
		let suggestedFileName: String?
		/// ETag or Last-Modified of the file: a saved download only continues the same file.
		var validator: String? = nil
	}

	/// A part of the file: bytes `start...end`, of which the first `received` are written.
	struct Range: Codable, Equatable {
		var start: Int64
		var end: Int64
		var received: Int64

		var remaining: Int64 { end - start + 1 - received }
		var offset: Int64 { start + received }
	}

	enum Failure: Error {
		/// The server sent the whole file, or another part, instead of the part asked for.
		case partsRefused
		/// The server refused a part (404, ...).
		case httpStatus(Int)
		/// A part kept failing, or the file could not be made.
		case incomplete
		/// A part kept failing because there is no network: the download waits for it (see DownloadManager).
		case offline(Error)
	}

	/// Files smaller than this are downloaded over one connection.
	static let minimumSize: Int64 = 16 * 1024 * 1024
	/// Connections at the start.
	private static let _startConnections = 4
	/// Connections at most, when each one more made the download faster.
	private static let _maxConnections = 8
	/// Parts at most, counting the ones made for connections that finished early.
	private static let _maxParts = 32
	/// A part is shared with a free connection only when at least this much is left of it.
	private static let _minimumShare: Int64 = 6 * 1024 * 1024
	/// Tries in a row without receiving anything, for one part.
	private static let _maxRetries = 5
	/// How often the speed is measured to decide on one more connection.
	private static let _measureInterval: TimeInterval = 3

	private final class Part {
		let start: Int64
		/// Last byte of the part (included). Lowered when another connection takes over the rest.
		var end: Int64
		var received: Int64
		var retries = 0
		/// Last byte asked for by the running request.
		var requestedEnd: Int64 = 0
		/// Status of a refused answer, until its request ends.
		var refusedStatus: Int?
		var isDone = false
		/// A request is running (or waiting for its retry).
		var isRunning = false
		var session: URLSession?

		init(start: Int64, end: Int64, received: Int64 = 0) {
			self.start = start
			self.end = end
			self.received = received
		}

		var remaining: Int64 { end - start + 1 - received }
		var offset: Int64 { start + received }
		var range: Range { Range(start: start, end: end, received: received) }
	}

	let url: URL
	let plan: Plan
	/// Where the file is written (kept between launches, see DownloadStore).
	let file: URL

	/// Called on a background queue, a few times a second at most.
	var onProgress: ((_ received: Int64, _ total: Int64) -> Void)?
	/// Called once on a background queue: the downloaded file, or why it failed. Not called after `cancel()`
	/// or `pause(_:)`.
	var onFinish: ((Result<URL, Error>) -> Void)?
	/// What each part has, every few seconds, so a closed app continues from there. Background queue.
	var onCheckpoint: (([Range]) -> Void)?

	private let _userAgent: String?
	private let _allowsExpensive: Bool
	private let _resuming: [Range]?
	private let _queue: OperationQueue = {
		let queue = OperationQueue()
		queue.maxConcurrentOperationCount = 1
		queue.qualityOfService = .userInitiated
		return queue
	}()

	// Only touched on `_queue`.
	private var _handle: FileHandle?
	private var _parts: [Part] = []
	private var _partByTask: [ObjectIdentifier: Part] = [:]
	private var _isFinished = false
	private var _lastProgress = Date.distantPast
	private var _lastCheckpoint = Date.distantPast
	private var _targetConnections = SegmentedTransfer._startConnections
	private var _measureStart = Date()
	private var _measureBytes: Int64 = 0
	private var _lastSpeed: Double = 0
	private var _stopGrowing = false
	/// The saved file is used as it is (its parts continue).
	private var _isResumingFile = false

	/// - Parameters:
	///   - resuming: what a saved download already has; nil for a new download.
	init(
		url: URL,
		plan: Plan,
		userAgent: String?,
		file: URL,
		resuming: [Range]? = nil,
		allowsExpensive: Bool = true
	) {
		self.url = url
		self.plan = plan
		self.file = file
		self._userAgent = userAgent
		self._resuming = resuming
		self._allowsExpensive = allowsExpensive
		super.init()
	}

	// MARK: Probe

	private static let _probeSession: URLSession = {
		let configuration = URLSessionConfiguration.default
		configuration.timeoutIntervalForRequest = 15
		configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
		configuration.urlCache = nil
		return URLSession(configuration: configuration)
	}()

	/// Asks for the first byte of the file. A server that answers with that byte alone ("206 Partial Content")
	/// and the size of the file allows downloading it in parts. Nil: download it over one connection.
	static func probe(_ url: URL, userAgent: String?, allowsExpensive: Bool = true) async -> Plan? {
		var request = URLRequest(url: url)
		request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
		request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
		// "Download on Wi-Fi Only": not over mobile data or a personal hotspot.
		request.allowsExpensiveNetworkAccess = allowsExpensive
		if let userAgent {
			request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
		}

		// Only the headers are read: a server that ignores the range would otherwise send the whole file here.
		let reply: (URLSession.AsyncBytes, URLResponse)
		do {
			reply = try await _probeSession.bytes(for: request)
		} catch {
			return nil
		}
		reply.0.task.cancel()

		guard
			let http = reply.1 as? HTTPURLResponse,
			http.statusCode == 206,
			let range = http.value(forHTTPHeaderField: "Content-Range"),
			rangeStart(range) == 0,
			let total = _rangeTotal(range),
			total >= minimumSize
		else {
			return nil
		}
		let etag = http.value(forHTTPHeaderField: "ETag")
		let modified = http.value(forHTTPHeaderField: "Last-Modified")
		return Plan(total: total, suggestedFileName: http.suggestedFilename, validator: etag ?? modified)
	}

	/// "bytes 1000-1999/123456" → 1000
	static func rangeStart(_ header: String) -> Int64? {
		guard
			let range = header.split(separator: " ").last?.split(separator: "/").first,
			let start = range.split(separator: "-").first
		else {
			return nil
		}
		return Int64(start)
	}

	/// "bytes 1000-1999/123456" → 123456
	private static func _rangeTotal(_ header: String) -> Int64? {
		guard let total = header.split(separator: "/").last else { return nil }
		return Int64(total.trimmingCharacters(in: .whitespaces))
	}

	// MARK: Start / pause / cancel

	func start() {
		_queue.addOperation { [self] in
			guard !_isFinished else { return }
			do {
				let fileManager = FileManager.default
				let size = (try? fileManager.attributesOfItem(atPath: file.path))?[.size] as? NSNumber
				let isNewFile = _resuming == nil || size?.int64Value != plan.total
				if isNewFile {
					// A new download (or a saved file that is not the right size any more).
					try? fileManager.removeItem(at: file)
					try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
					guard fileManager.createFile(atPath: file.path, contents: nil) else {
						throw Failure.incomplete
					}
				}
				let handle = try FileHandle(forWritingTo: file)
				if isNewFile {
					try handle.truncate(atOffset: UInt64(plan.total))
				}
				_handle = handle
				_isResumingFile = !isNewFile
			} catch {
				_finish(.failure(error))
				return
			}

			if _isResumingFile, let saved = _resuming, existingMatches(saved) {
				for range in saved {
					let part = Part(start: range.start, end: range.end, received: min(max(range.received, 0), range.end - range.start + 1))
					if part.remaining <= 0 {
						part.isDone = true
					}
					_parts.append(part)
				}
			} else {
				let size = (plan.total + Int64(Self._startConnections) - 1) / Int64(Self._startConnections)
				var start: Int64 = 0
				while start < plan.total {
					let end = min(start + size, plan.total) - 1
					_parts.append(Part(start: start, end: end))
					start = end + 1
				}
			}

			if _parts.allSatisfy(\.isDone) {
				_complete()
				return
			}

			// Unfinished parts first, then free connections take over the largest ones.
			let open = _parts.filter { !$0.isDone }
			for part in open.prefix(_targetConnections) {
				_launch(part)
			}
			while _runningCount() < _targetConnections, _shareLargestPart() {}
			_measureStart = Date()
			_measureBytes = 0
			_reportProgress(force: true)
		}
	}

	/// Whether saved parts cover the whole file without overlap (anything else starts over).
	private func existingMatches(_ saved: [Range]) -> Bool {
		guard !saved.isEmpty else { return false }
		let sorted = saved.sorted { $0.start < $1.start }
		var next: Int64 = 0
		for range in sorted {
			guard range.start == next, range.end >= range.start, range.received >= 0 else { return false }
			next = range.end + 1
		}
		return next == plan.total
	}

	/// Stops every connection and keeps the file, then gives what each part has. `onFinish` is not called.
	func pause(_ done: @escaping ([Range]) -> Void) {
		_queue.addOperation { [self] in
			guard !_isFinished else {
				done(_parts.map(\.range))
				return
			}
			_isFinished = true
			let ranges = _parts.map(\.range)
			onCheckpoint?(ranges)
			onFinish = nil
			onProgress = nil
			onCheckpoint = nil
			_cleanUp(keepFile: true)
			done(ranges)
		}
	}

	/// Stops everything and deletes the partial file. `onFinish` is not called.
	func cancel() {
		_queue.addOperation { [self] in
			guard !_isFinished else { return }
			_isFinished = true
			onFinish = nil
			onProgress = nil
			onCheckpoint = nil
			_cleanUp(keepFile: false)
		}
	}

	// MARK: Parts

	private func _makeSession() -> URLSession {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.httpCookieStorage = .shared
		configuration.waitsForConnectivity = true
		configuration.allowsExpensiveNetworkAccess = _allowsExpensive
		// No data for a minute: that part fails and is asked again from where it stopped.
		configuration.timeoutIntervalForRequest = 60
		configuration.timeoutIntervalForResource = 60 * 60 * 3
		configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
		configuration.urlCache = nil
		return URLSession(configuration: configuration, delegate: self, delegateQueue: _queue)
	}

	private func _runningCount() -> Int {
		_parts.filter { $0.isRunning && !$0.isDone }.count
	}

	/// Asks the server for what is left of `part`. On `_queue`.
	private func _launch(_ part: Part) {
		guard _handle != nil, !_isFinished, !part.isDone, part.remaining > 0 else { return }

		var request = URLRequest(url: url)
		request.setValue("bytes=\(part.offset)-\(part.end)", forHTTPHeaderField: "Range")
		request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
		request.allowsExpensiveNetworkAccess = _allowsExpensive
		if let _userAgent {
			request.setValue(_userAgent, forHTTPHeaderField: "User-Agent")
		}

		let session = part.session ?? _makeSession()
		part.session = session
		let task = session.dataTask(with: request)
		part.requestedEnd = part.end
		part.refusedStatus = nil
		part.isRunning = true
		_partByTask[ObjectIdentifier(task)] = part
		task.resume()
	}

	/// A part is complete. On `_queue`.
	private func _partDone(_ part: Part) {
		part.isDone = true
		part.isRunning = false
		// Lets its connection close; the session keeps this object until then.
		part.session?.finishTasksAndInvalidate()
		part.session = nil

		if _parts.allSatisfy({ $0.isDone }) {
			_complete()
			return
		}
		// Unfinished parts without a connection (a saved download) come first.
		if let waiting = _parts.first(where: { !$0.isDone && !$0.isRunning }) {
			_launch(waiting)
			return
		}
		_shareLargestPart()
	}

	private func _complete() {
		onProgress?(plan.total, plan.total)
		onCheckpoint?(_parts.map(\.range))
		_cleanUp(keepFile: true)
		_finish(.success(file))
	}

	/// A connection is free: it takes over the second half of the part with the most left.
	/// Returns whether a new part started.
	@discardableResult
	private func _shareLargestPart() -> Bool {
		guard
			_parts.count < Self._maxParts,
			let largest = _parts.filter({ !$0.isDone && $0.isRunning }).max(by: { $0.remaining < $1.remaining }),
			largest.remaining >= Self._minimumShare
		else {
			return false
		}

		let half = largest.remaining / 2
		let newStart = largest.end - half + 1
		let newPart = Part(start: newStart, end: largest.end)
		largest.end = newStart - 1
		_parts.append(newPart)
		_launch(newPart)
		return true
	}

	/// Every few seconds: one more connection while the last one made the download faster.
	private func _measure(adding bytes: Int64) {
		_measureBytes += bytes
		let elapsed = Date().timeIntervalSince(_measureStart)
		guard elapsed >= Self._measureInterval else { return }

		let speed = Double(_measureBytes) / elapsed
		_measureStart = Date()
		_measureBytes = 0

		guard !_stopGrowing else { return }
		if _lastSpeed > 0, speed < _lastSpeed * 1.08 {
			// The last connection brought (almost) nothing: the line, not the host, is the limit.
			_stopGrowing = true
			return
		}
		_lastSpeed = max(_lastSpeed, speed)
		if _targetConnections < Self._maxConnections, _runningCount() >= _targetConnections, _shareLargestPart() {
			_targetConnections += 1
		}
	}

	/// Asks for `part` again after a short wait, or gives up. On `_queue`.
	private func _retry(_ part: Part, error: Error) {
		part.retries += 1
		guard part.retries <= Self._maxRetries else {
			let nsError = error as NSError
			if nsError.domain == NSURLErrorDomain, Self._offlineCodes.contains(nsError.code) {
				_finish(.failure(Failure.offline(error)))
			} else {
				_finish(.failure(error))
			}
			return
		}

		let delay = min(pow(2.0, Double(part.retries - 1)), 8) // 1, 2, 4, 8, 8 seconds
		DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
			guard let self else { return }
			self._queue.addOperation {
				self._launch(part)
			}
		}
	}

	private static let _offlineCodes: Set<Int> = [
		NSURLErrorNotConnectedToInternet,
		NSURLErrorNetworkConnectionLost,
		NSURLErrorTimedOut,
		NSURLErrorCannotFindHost,
		NSURLErrorCannotConnectToHost,
		NSURLErrorDNSLookupFailed,
		NSURLErrorInternationalRoamingOff,
		NSURLErrorDataNotAllowed,
	]

	// MARK: End

	private func _reportProgress(force: Bool = false) {
		let now = Date()
		if force || now.timeIntervalSince(_lastProgress) >= 0.2 {
			_lastProgress = now
			onProgress?(_parts.reduce(0) { $0 + $1.received }, plan.total)
		}
		if force || now.timeIntervalSince(_lastCheckpoint) >= 2 {
			_lastCheckpoint = now
			onCheckpoint?(_parts.map(\.range))
		}
	}

	private func _cleanUp(keepFile: Bool) {
		try? _handle?.synchronize()
		try? _handle?.close()
		_handle = nil
		_partByTask.removeAll()
		for part in _parts {
			part.isRunning = false
			// A session keeps its delegate (this object) until it is invalidated.
			part.session?.invalidateAndCancel()
			part.session = nil
		}
		if !keepFile {
			try? FileManager.default.removeItem(at: file)
		}
	}

	private func _finish(_ result: Result<URL, Error>) {
		guard !_isFinished else { return }
		_isFinished = true
		if case .failure(let error) = result {
			// Kept for later when only the network is missing; anything else starts over next time.
			if case Failure.offline = error {
				onCheckpoint?(_parts.map(\.range))
				_cleanUp(keepFile: true)
			} else {
				_cleanUp(keepFile: false)
			}
		}
		let onFinish = self.onFinish
		self.onFinish = nil
		self.onProgress = nil
		self.onCheckpoint = nil
		onFinish?(result)
	}

	private static func _isRetryable(status: Int) -> Bool {
		// 401/403/410: usually an expired signed link, the original link gives a fresh one.
		[401, 403, 408, 410, 429].contains(status) || status >= 500
	}
}

// MARK: - URLSessionDataDelegate

extension SegmentedTransfer: URLSessionDataDelegate {
	func urlSession(
		_ session: URLSession,
		dataTask: URLSessionDataTask,
		didReceive response: URLResponse,
		completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
	) {
		guard !_isFinished, let part = _partByTask[ObjectIdentifier(dataTask)] else {
			completionHandler(.cancel)
			return
		}

		let http = response as? HTTPURLResponse
		let status = http?.statusCode ?? 0

		if
			status == 206,
			let range = http?.value(forHTTPHeaderField: "Content-Range"),
			Self.rangeStart(range) == part.offset
		{
			completionHandler(.allow)
			return
		}

		completionHandler(.cancel)
		if status == 200 || status == 206 {
			// The whole file, or another part: parts are not possible after all.
			_finish(.failure(Failure.partsRefused))
		} else {
			// Handled when the request ends, in didCompleteWithError.
			part.refusedStatus = status
		}
	}

	func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
		guard
			!_isFinished,
			let part = _partByTask[ObjectIdentifier(dataTask)],
			!part.isDone,
			let handle = _handle
		else {
			return
		}

		// A part that was shared stops at its new end: the rest comes from another connection.
		let usable = Int(min(Int64(data.count), part.remaining))
		guard usable > 0 else { return }

		do {
			try handle.seek(toOffset: UInt64(part.offset))
			try handle.write(contentsOf: usable == data.count ? data : data.prefix(usable))
		} catch {
			// No space left, ...
			_finish(.failure(error))
			return
		}

		part.received += Int64(usable)
		part.retries = 0
		_reportProgress()
		_measure(adding: Int64(usable))

		if part.remaining == 0 {
			_partByTask[ObjectIdentifier(dataTask)] = nil
			if part.requestedEnd > part.end {
				dataTask.cancel()
			}
			_partDone(part)
		}
	}

	func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
		guard
			!_isFinished,
			let part = _partByTask.removeValue(forKey: ObjectIdentifier(task)),
			!part.isDone
		else {
			return
		}

		if let status = part.refusedStatus {
			part.refusedStatus = nil
			if Self._isRetryable(status: status) {
				_retry(part, error: Failure.httpStatus(status))
			} else {
				_finish(.failure(Failure.httpStatus(status)))
			}
			return
		}

		// Dropped or slow connection, or the answer ended early.
		_retry(part, error: error ?? Failure.incomplete)
	}
}
