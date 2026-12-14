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
//  - Each part has its own URLSession, so it gets its own connection: inside one session, HTTP/2 would
//    send all the parts over a single connection.
//  - Every part asks the original link, so a host that redirects to a short-lived signed link (GitHub, whose
//    links last 30 minutes) gives each connection, and each new try, its own fresh one.
//  - A connection that finishes early takes over half of the part with the most left, so one slow
//    connection does not hold the whole download back.
//
//  Nothing received is lost (Ofuq 1.9):
//  - Every download from a server that sends parts goes through here, big or small (a small file over one
//    connection). The file is written straight into Application Support (see DownloadStore), and what each
//    part received is handed to `onCheckpoint` every few seconds to be saved next to it. A download that
//    stops (no network, Ofuq closed by iOS, paused) continues later from there, not from zero.
//  - A dropped or missing connection never ends the download: the part waits, longer each time (up to 30 s),
//    and asks again for what it is missing; `retryNow()` asks at once when the network comes back.
//  - A server that stops sending parts, or a file that changed size on the server: the download goes the
//    usual way, over one connection (see DownloadManager).
//

import Foundation

final class SegmentedTransfer: NSObject {
	struct Plan: Codable, Equatable {
		let total: Int64
		let suggestedFileName: String?
	}

	/// What a part received, as saved on disk: bytes `start ..< start + received` are in the file.
	struct PartState: Codable, Equatable {
		let start: Int64
		/// Last byte of the part (included).
		let end: Int64
		let received: Int64
	}

	enum Failure: Error {
		/// The server sent the whole file, or another part, instead of the part asked for.
		case partsRefused
		/// The file on the server is not the same any more (another size).
		case fileChanged
		/// The server refused a part (404, ...).
		case httpStatus(Int)
		/// A part kept ending early without an error.
		case incomplete
		/// The file could not be made.
		case cannotCreateFile
	}

	enum ProbeResult {
		/// The server sends parts of the file: download it here.
		case parts(Plan)
		/// The server answered, but not with a part (the whole file, an error page...). 0: an error that
		/// is not about the network (an invalid certificate...).
		case noParts(status: Int)
		/// No answer: no network, no connection to the server, timeout.
		case unreachable(Error)
	}

	/// Files smaller than this are downloaded over one connection.
	static let minimumSize: Int64 = 16 * 1024 * 1024
	/// Connections at the same time.
	private static let _connections = 4
	/// Parts at most, counting the ones made for connections that finished early.
	private static let _maxParts = 12
	/// A part is shared with a free connection only when at least this much is left of it.
	private static let _minimumShare: Int64 = 8 * 1024 * 1024
	/// Refused answers (403, 404...) or answers that end early, in a row for one part, before the download
	/// stops. Connection errors are not counted: they only make the wait before the next try longer.
	private static let _maxFailures = 5
	/// Server errors (500, 503...) in a row for one part: a server that is down for a while is waited for
	/// (about 8 minutes), one that keeps failing stops the download.
	private static let _maxServerFailures = 20
	/// What was received is handed to `onCheckpoint` at most this often while data comes in.
	private static let _checkpointInterval: TimeInterval = 2

	private final class Part {
		let start: Int64
		/// Last byte of the part (included). Lowered when another connection takes over the rest.
		var end: Int64
		var received: Int64
		/// Refused answers or answers that ended early, in a row.
		var failures = 0
		/// Server errors in a row.
		var serverFailures = 0
		/// Connection errors in a row.
		var networkFailures = 0
		/// Last byte asked for by the running request.
		var requestedEnd: Int64 = 0
		/// Status of a refused answer, until its request ends.
		var refusedStatus: Int?
		var isDone = false
		/// The running request, if any.
		var task: URLSessionDataTask?
		/// Counts the waits before asking again: a wait that was overtaken (by `retryNow`) does nothing.
		var retryGeneration = 0
		/// The running request was stopped on purpose to ask again straight away.
		var restartRequested = false
		/// When the running request started or last received data.
		var lastData = Date()
		var session: URLSession?

		init(start: Int64, end: Int64, received: Int64 = 0) {
			self.start = start
			self.end = end
			self.received = received
			self.isDone = end - start + 1 - received <= 0
		}

		var remaining: Int64 { end - start + 1 - received }
		var offset: Int64 { start + received }
		var state: PartState { PartState(start: start, end: end, received: received) }
	}

	let url: URL
	let plan: Plan
	/// Where the file is written. The transfer never deletes it: whoever owns it does (DownloadStore.remove),
	/// on the main queue, so a transfer that stops late can't delete the file of the next download of the
	/// same app.
	let file: URL

	/// Called on a background queue, a few times a second at most.
	var onProgress: ((_ received: Int64, _ total: Int64) -> Void)?
	/// Called on a background queue: true when the download waits for the network (or for the server),
	/// false when data comes in again.
	var onWaitingChange: ((Bool) -> Void)?
	/// Called on a background queue with what each part received, to be saved: every few seconds while data
	/// comes in, when a part ends or waits, and once more on `pause()`.
	var onCheckpoint: (([PartState]) -> Void)?
	/// Called once on a background queue: the downloaded file, or why it failed. Not called after `cancel()`
	/// or `pause()`.
	var onFinish: ((Result<URL, Error>) -> Void)?

	private let _userAgent: String?
	private let _queue: OperationQueue = {
		let queue = OperationQueue()
		queue.maxConcurrentOperationCount = 1
		queue.qualityOfService = .userInitiated
		return queue
	}()

	// Only touched on `_queue`.
	private let _restored: [PartState]
	private var _handle: FileHandle?
	private var _parts: [Part] = []
	private var _partByTask: [ObjectIdentifier: Part] = [:]
	private var _isFinished = false
	private var _isWaiting = false
	private var _lastProgress = Date.distantPast
	private var _lastCheckpoint = Date.distantPast

	/// `parts`: what an earlier transfer of the same file received (see `onCheckpoint`); it continues from
	/// there when `file` is still there.
	init(url: URL, plan: Plan, file: URL, restoring parts: [PartState]? = nil, userAgent: String?) {
		self.url = url
		self.plan = plan
		self.file = file
		self._restored = parts ?? []
		self._userAgent = userAgent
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
	/// and the size of the file allows downloading it in parts.
	static func probe(_ url: URL, userAgent: String?) async -> ProbeResult {
		var request = URLRequest(url: url)
		request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
		request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
		if let userAgent {
			request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
		}

		// Only the headers are read: a server that ignores the range would otherwise send the whole file here.
		let reply: (URLSession.AsyncBytes, URLResponse)
		do {
			reply = try await _probeSession.bytes(for: request)
		} catch {
			return isConnectivityError(error) ? .unreachable(error) : .noParts(status: 0)
		}
		reply.0.task.cancel()

		guard let http = reply.1 as? HTTPURLResponse else {
			return .noParts(status: 0)
		}
		guard
			http.statusCode == 206,
			let range = http.value(forHTTPHeaderField: "Content-Range"),
			_rangeStart(range) == 0,
			let total = _rangeTotal(range),
			total > 0
		else {
			return .noParts(status: http.statusCode)
		}
		return .parts(Plan(total: total, suggestedFileName: http.suggestedFilename))
	}

	/// Errors that mean "no network" or "the connection dropped", not a problem with the file or the server:
	/// worth waiting for, as long as needed.
	static func isConnectivityError(_ error: Error) -> Bool {
		let error = error as NSError
		guard error.domain == NSURLErrorDomain else { return false }
		switch error.code {
		case NSURLErrorTimedOut,
			 NSURLErrorNetworkConnectionLost,
			 NSURLErrorNotConnectedToInternet,
			 NSURLErrorCannotConnectToHost,
			 NSURLErrorCannotFindHost,
			 NSURLErrorDNSLookupFailed,
			 NSURLErrorInternationalRoamingOff,
			 NSURLErrorCallIsActive,
			 NSURLErrorDataNotAllowed:
			return true
		default:
			return false
		}
	}

	/// "bytes 1000-1999/123456" → 1000
	private static func _rangeStart(_ header: String) -> Int64? {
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

	// MARK: Start / stop

	func start() {
		_queue.addOperation { [self] in
			guard !_isFinished else { return }
			do {
				try _prepareFile()
			} catch {
				_finish(.failure(error))
				return
			}
			// Saved straight away: a file started again from zero never keeps an older description that
			// says it holds more.
			_checkpoint(force: true)

			if _parts.allSatisfy({ $0.isDone }) {
				_complete()
				return
			}
			_reportProgress(force: true)
			for part in _parts where !part.isDone {
				_launch(part)
			}
		}
	}

	/// Stops every connection and keeps the file and what was received: `onCheckpoint` gets it one last
	/// time. `onFinish` is not called. A new transfer made with these parts continues from there.
	func pause() {
		_queue.addOperation { [self] in
			guard !_isFinished else { return }
			_isFinished = true
			onCheckpoint?(_parts.map(\.state))
			_clearCallbacks()
			_cleanUp()
		}
	}

	/// Stops everything. `onFinish` is not called. The file is deleted by its owner (DownloadStore.remove).
	func cancel() {
		_queue.addOperation { [self] in
			guard !_isFinished else { return }
			_isFinished = true
			_clearCallbacks()
			_cleanUp()
		}
	}

	/// Hands what was received to `onCheckpoint` now (Ofuq goes to the background...).
	func checkpointNow() {
		_queue.addOperation { [self] in
			guard !_isFinished else { return }
			_checkpoint(force: true)
		}
	}

	/// The network came back, or Ofuq is on screen again: parts waiting before their next try ask now, and
	/// requests that receive nothing (a connection that died when the network changed) are asked again.
	func retryNow() {
		_queue.addOperation { [self] in
			guard !_isFinished else { return }
			let now = Date()
			for part in _parts where !part.isDone {
				if let task = part.task {
					if !part.restartRequested, now.timeIntervalSince(part.lastData) > 5 {
						part.restartRequested = true
						task.cancel()
					}
				} else {
					part.retryGeneration += 1
					_launch(part)
				}
			}
		}
	}

	/// Opens the file and makes the parts: the saved ones when the file is still there and they describe it,
	/// new ones (from zero) otherwise. On `_queue`.
	private func _prepareFile() throws {
		let fileManager = FileManager.default
		let size = (try? fileManager.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value
		let canContinue = !_restored.isEmpty && size == plan.total && _isValid(_restored)

		if canContinue {
			_parts = _restored.map { Part(start: $0.start, end: $0.end, received: $0.received) }
		} else {
			try? fileManager.removeItem(at: file)
			try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
			guard fileManager.createFile(atPath: file.path, contents: nil) else {
				throw Failure.cannotCreateFile
			}
			_parts = Self._newParts(total: plan.total)
		}

		let handle = try FileHandle(forWritingTo: file)
		if !canContinue {
			try handle.truncate(atOffset: UInt64(plan.total))
		}
		_handle = handle
	}

	/// True when the saved parts cover every byte of the file exactly once.
	private func _isValid(_ parts: [PartState]) -> Bool {
		var next: Int64 = 0
		for part in parts.sorted(by: { $0.start < $1.start }) {
			guard
				part.start == next,
				part.end >= part.start,
				part.received >= 0,
				part.received <= part.end - part.start + 1
			else {
				return false
			}
			next = part.end + 1
		}
		return next == plan.total
	}

	private static func _newParts(total: Int64) -> [Part] {
		let connections = Int64(total >= minimumSize ? _connections : 1)
		let size = (total + connections - 1) / connections
		var parts: [Part] = []
		var start: Int64 = 0
		while start < total {
			let end = min(start + size, total) - 1
			parts.append(Part(start: start, end: end))
			start = end + 1
		}
		return parts
	}

	// MARK: Parts

	private func _makeSession() -> URLSession {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.httpCookieStorage = .shared
		configuration.waitsForConnectivity = true
		// No data for a minute: that part fails and is asked again from where it stopped.
		configuration.timeoutIntervalForRequest = 60
		configuration.timeoutIntervalForResource = 60 * 60 * 3
		configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
		configuration.urlCache = nil
		return URLSession(configuration: configuration, delegate: self, delegateQueue: _queue)
	}

	/// Asks the server for what is left of `part`. On `_queue`.
	private func _launch(_ part: Part) {
		guard _handle != nil, !_isFinished, !part.isDone, part.task == nil, part.remaining > 0 else { return }

		var request = URLRequest(url: url)
		request.setValue("bytes=\(part.offset)-\(part.end)", forHTTPHeaderField: "Range")
		request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
		if let _userAgent {
			request.setValue(_userAgent, forHTTPHeaderField: "User-Agent")
		}

		let session = part.session ?? _makeSession()
		part.session = session
		let task = session.dataTask(with: request)
		part.task = task
		part.requestedEnd = part.end
		part.refusedStatus = nil
		part.restartRequested = false
		part.lastData = Date()
		_partByTask[ObjectIdentifier(task)] = part
		task.resume()
	}

	/// A part is complete. On `_queue`.
	private func _partDone(_ part: Part) {
		part.isDone = true
		part.task = nil
		// Lets its connection close; the session keeps this object until then.
		part.session?.finishTasksAndInvalidate()
		part.session = nil

		if _parts.allSatisfy({ $0.isDone }) {
			_complete()
			return
		}
		_shareLargestPart()
		_checkpoint(force: true)
	}

	/// A connection is free: it takes over the second half of the part with the most left.
	private func _shareLargestPart() {
		guard
			_parts.count < Self._maxParts,
			let largest = _parts.filter({ !$0.isDone }).max(by: { $0.remaining < $1.remaining }),
			largest.remaining >= Self._minimumShare
		else {
			return
		}

		let half = largest.remaining / 2
		let newStart = largest.end - half + 1
		let newPart = Part(start: newStart, end: largest.end)
		largest.end = newStart - 1
		_parts.append(newPart)
		_launch(newPart)
	}

	/// Asks for `part` again after a wait. Connection errors (`network`) make the wait longer each time, up
	/// to 30 s, but never end the download; server errors end it after a while, other errors after a few
	/// tries in a row. On `_queue`.
	private func _retry(_ part: Part, error: Error, kind: RetryKind) {
		part.task = nil

		let attempt: Int
		let longestWait: Double
		switch kind {
		case .network:
			part.networkFailures += 1
			attempt = part.networkFailures
			longestWait = 30
			_setWaiting(true)
			_checkpoint(force: true)
		case .server:
			part.serverFailures += 1
			guard part.serverFailures <= Self._maxServerFailures else {
				_finish(.failure(error))
				return
			}
			attempt = part.serverFailures
			longestWait = 30
			_setWaiting(true)
			_checkpoint(force: true)
		case .other:
			part.failures += 1
			guard part.failures <= Self._maxFailures else {
				_finish(.failure(error))
				return
			}
			attempt = part.failures
			longestWait = 8
		}

		let delay = min(pow(2.0, Double(attempt - 1)), longestWait) // 1, 2, 4, 8, 16, 30, 30... seconds
		part.retryGeneration += 1
		let generation = part.retryGeneration
		DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
			guard let self else { return }
			self._queue.addOperation {
				guard part.retryGeneration == generation else { return }
				self._launch(part)
			}
		}
	}

	private enum RetryKind {
		/// No network, a dropped connection, a timeout.
		case network
		/// The server is busy or down (408, 429, 5xx).
		case server
		/// A refused answer (401, 403, 410: usually an expired link, the original link gives a fresh one), an
		/// answer that ended early.
		case other
	}

	// MARK: End

	private func _setWaiting(_ waiting: Bool) {
		guard waiting != _isWaiting else { return }
		_isWaiting = waiting
		onWaitingChange?(waiting)
	}

	private func _reportProgress(force: Bool = false) {
		let now = Date()
		guard force || now.timeIntervalSince(_lastProgress) >= 0.2 else { return }
		_lastProgress = now
		onProgress?(_parts.reduce(0) { $0 + $1.received }, plan.total)
	}

	private func _checkpoint(force: Bool) {
		let now = Date()
		guard force || now.timeIntervalSince(_lastCheckpoint) >= Self._checkpointInterval else { return }
		_lastCheckpoint = now
		onCheckpoint?(_parts.map(\.state))
	}

	/// Every part is in the file. On `_queue`.
	private func _complete() {
		onProgress?(plan.total, plan.total)
		_checkpoint(force: true)
		_cleanUp()
		_finish(.success(file))
	}

	private func _clearCallbacks() {
		onFinish = nil
		onProgress = nil
		onWaitingChange = nil
		onCheckpoint = nil
	}

	private func _cleanUp() {
		try? _handle?.close()
		_handle = nil
		_partByTask.removeAll()
		for part in _parts {
			part.task = nil
			// A session keeps its delegate (this object) until it is invalidated.
			part.session?.invalidateAndCancel()
			part.session = nil
		}
	}

	private func _finish(_ result: Result<URL, Error>) {
		guard !_isFinished else { return }
		_isFinished = true
		if case .failure = result {
			_cleanUp()
		}
		let onFinish = self.onFinish
		_clearCallbacks()
		onFinish?(result)
	}

	/// 401/403/410: usually an expired signed link, the original link gives a fresh one.
	private static func _isRefusedButRetryable(status: Int) -> Bool {
		[401, 403, 410].contains(status)
	}

	/// The server is busy or down for now.
	private static func _isServerTrouble(status: Int) -> Bool {
		status == 408 || status == 429 || status >= 500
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
			Self._rangeStart(range) == part.offset
		{
			// Another size: the file was replaced on the server, its parts can't be put together.
			if let total = Self._rangeTotal(range), total != plan.total {
				completionHandler(.cancel)
				_finish(.failure(Failure.fileChanged))
				return
			}
			completionHandler(.allow)
			return
		}

		completionHandler(.cancel)
		if status == 200 || status == 206 {
			// The whole file, or another part: parts are not possible after all.
			_finish(.failure(Failure.partsRefused))
		} else if status == 416 {
			// The part asked for is not in the file any more: it is shorter now.
			_finish(.failure(Failure.fileChanged))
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

		// Counted only once written: what is saved as received is always in the file.
		part.received += Int64(usable)
		part.failures = 0
		part.serverFailures = 0
		part.networkFailures = 0
		part.lastData = Date()
		_setWaiting(false)
		_reportProgress()
		_checkpoint(force: false)

		if part.remaining == 0 {
			_partByTask[ObjectIdentifier(dataTask)] = nil
			if part.requestedEnd > part.end {
				dataTask.cancel()
			}
			_partDone(part)
		}
	}

	func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
		guard !_isFinished, _partByTask[ObjectIdentifier(task)] != nil else { return }
		_setWaiting(true)
	}

	func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
		guard
			!_isFinished,
			let part = _partByTask.removeValue(forKey: ObjectIdentifier(task)),
			!part.isDone
		else {
			return
		}
		part.task = nil

		// Stopped on purpose by `retryNow`: ask again straight away.
		if part.restartRequested {
			part.restartRequested = false
			_launch(part)
			return
		}

		if let status = part.refusedStatus {
			part.refusedStatus = nil
			let failure = Failure.httpStatus(status)
			if Self._isServerTrouble(status: status) {
				_retry(part, error: failure, kind: .server)
			} else if Self._isRefusedButRetryable(status: status) {
				_retry(part, error: failure, kind: .other)
			} else {
				_finish(.failure(failure))
			}
			return
		}

		if let error, Self.isConnectivityError(error) {
			_retry(part, error: error, kind: .network)
		} else {
			// The answer ended early, or another error.
			_retry(part, error: error ?? Failure.incomplete, kind: .other)
		}
	}
}
