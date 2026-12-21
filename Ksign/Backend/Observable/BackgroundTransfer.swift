//
//  BackgroundTransfer.swift
//  Ofuq
//
//  When iOS is about to suspend Ofuq in the background, the parts still missing of each download in parts
//  are handed to iOS itself (a background URLSession): iOS downloads them even while Ofuq is suspended or
//  closed by the system, then wakes Ofuq, which writes them into the file and opens the app.
//
//  Each missing part is one background download with its HTTP range. When it ends, its bytes are copied to
//  their place in the kept file (see DownloadStore) and the saved state records the part as complete.
//

import Foundation
import UIKit

final class BackgroundTransfer: NSObject {
	static let shared = BackgroundTransfer()
	static let identifier = "\(Bundle.main.bundleIdentifier ?? "nya.asami.ofuq").downloads"

	/// One missing part of a download, kept in the task's description.
	private struct Piece: Codable {
		let id: String
		let start: Int64
		let end: Int64
	}

	/// Bytes the running parts of a download wrote so far (added to what the file already had). Main queue.
	var onProgress: ((_ id: String, _ written: Int64) -> Void)?
	/// Every part of the download is in its file. Main queue.
	var onFinished: ((_ id: String) -> Void)?
	/// A part could not be downloaded (refused, link expired, ...); the download continues in Ofuq. Main queue.
	var onFailed: ((_ id: String, _ error: Error) -> Void)?

	private let _queue: OperationQueue = {
		let queue = OperationQueue()
		queue.maxConcurrentOperationCount = 1
		queue.qualityOfService = .utility
		return queue
	}()

	// Only touched on `_queue` (but `_completionHandler`).
	/// Bytes written by each running task, with its download.
	private var _written: [Int: (id: String, bytes: Int64)] = [:]
	private var _lastReport: [String: Date] = [:]
	/// What iOS gave to be called once the events of a background launch are handled. Main queue only.
	private var _completionHandler: (() -> Void)?

	/// Created at once: iOS delivers the events of downloads that ended while Ofuq was closed to it.
	private var _session: URLSession!

	private override init() {
		super.init()
		let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
		configuration.sessionSendsLaunchEvents = true
		configuration.isDiscretionary = false
		configuration.httpMaximumConnectionsPerHost = 8
		configuration.timeoutIntervalForResource = 60 * 60 * 24
		_session = URLSession(configuration: configuration, delegate: self, delegateQueue: _queue)
	}

	// MARK: Public

	/// Hands the missing parts of `saved` to iOS. Safe from any queue.
	func handOff(_ saved: SavedDownload) {
		_queue.addOperation { [self] in
			for range in saved.ranges where range.remaining > 0 {
				let piece = Piece(id: saved.id, start: range.offset, end: range.end)
				var request = URLRequest(url: saved.url)
				request.setValue("bytes=\(piece.start)-\(piece.end)", forHTTPHeaderField: "Range")
				request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
				request.allowsExpensiveNetworkAccess = !NetworkWatcher.wifiOnly
				if saved.usesBrowserUserAgent {
					request.setValue(DownloadManager.browserUserAgent, forHTTPHeaderField: "User-Agent")
				}
				let task = _session.downloadTask(with: request)
				task.taskDescription = (try? JSONEncoder().encode(piece)).flatMap { String(data: $0, encoding: .utf8) }
				task.countOfBytesClientExpectsToReceive = piece.end - piece.start + 1
				task.resume()
			}
		}
	}

	/// The downloads iOS is still working on. `done` runs on the main queue.
	func activeDownloads(_ done: @escaping (Set<String>) -> Void) {
		_session.getAllTasks { tasks in
			let ids = Set(tasks.compactMap { Self._piece(of: $0)?.id })
			DispatchQueue.main.async { done(ids) }
		}
	}

	/// Stops the parts of a download (cancelled or paused by the user). `done` runs on the main queue.
	func cancel(_ id: String, done: (() -> Void)? = nil) {
		_session.getAllTasks { tasks in
			for task in tasks where Self._piece(of: task)?.id == id {
				task.cancel()
			}
			DispatchQueue.main.async { done?() }
		}
	}

	/// iOS woke Ofuq for finished background downloads (AppDelegate). Main queue.
	func reconnect(completionHandler: @escaping () -> Void) {
		// The session (created with `shared`) receives the waiting events; iOS is told once they are handled.
		// Kept on the main queue: the end of the events is reported there too, so neither can pass the other.
		_completionHandler = completionHandler
	}

	// MARK: Helpers

	private static func _piece(of task: URLSessionTask) -> Piece? {
		guard let text = task.taskDescription, let data = text.data(using: .utf8) else { return nil }
		return try? JSONDecoder().decode(Piece.self, from: data)
	}

	/// Copies a finished part into the kept file and records it. On `_queue`.
	private func _store(_ piece: Piece, from location: URL) throws -> SavedDownload? {
		guard var saved = DownloadStore.load(piece.id) else { return nil }
		let part = DownloadStore.partURL(for: piece.id)

		let source = try FileHandle(forReadingFrom: location)
		defer { try? source.close() }
		let destination = try FileHandle(forWritingTo: part)
		defer { try? destination.close() }

		let expected = piece.end - piece.start + 1
		var copied: Int64 = 0
		try destination.seek(toOffset: UInt64(piece.start))
		while copied < expected {
			let chunk: Data? = try autoreleasepool {
				try source.read(upToCount: Int(min(4 * 1024 * 1024, expected - copied)))
			}
			guard let chunk, !chunk.isEmpty else { break }
			try destination.write(contentsOf: chunk)
			copied += Int64(chunk.count)
		}
		try destination.synchronize()
		guard copied == expected else { throw SegmentedTransfer.Failure.incomplete }

		// The saved part this piece finishes: it started where that part had stopped.
		if let index = saved.ranges.firstIndex(where: { $0.offset == piece.start && $0.end == piece.end }) {
			saved.ranges[index].received = saved.ranges[index].end - saved.ranges[index].start + 1
		} else if let index = saved.ranges.firstIndex(where: { $0.start <= piece.start && piece.end <= $0.end }) {
			// Recorded progress went on after the hand-off: the piece covers the rest of the part.
			if piece.end == saved.ranges[index].end, piece.start <= saved.ranges[index].offset {
				saved.ranges[index].received = saved.ranges[index].end - saved.ranges[index].start + 1
			}
		}
		DownloadStore.save(saved)
		return saved
	}

	/// At most twice a second per download. On `_queue`.
	private func _reportProgress(for id: String) {
		let now = Date()
		if let last = _lastReport[id], now.timeIntervalSince(last) < 0.5 { return }
		_lastReport[id] = now
		let written = _written.values.filter { $0.id == id }.reduce(Int64(0)) { $0 + $1.bytes }
		DispatchQueue.main.async { self.onProgress?(id, written) }
	}
}

// MARK: - URLSessionDownloadDelegate

extension BackgroundTransfer: URLSessionDownloadDelegate {
	func urlSession(
		_ session: URLSession,
		downloadTask: URLSessionDownloadTask,
		didWriteData bytesWritten: Int64,
		totalBytesWritten: Int64,
		totalBytesExpectedToWrite: Int64
	) {
		guard let piece = Self._piece(of: downloadTask) else { return }
		_written[downloadTask.taskIdentifier] = (piece.id, totalBytesWritten)
		_reportProgress(for: piece.id)
	}

	func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
		guard let piece = Self._piece(of: downloadTask) else { return }
		_written[downloadTask.taskIdentifier] = nil

		let http = downloadTask.response as? HTTPURLResponse
		let range = http?.value(forHTTPHeaderField: "Content-Range")
		guard http?.statusCode == 206, let range, SegmentedTransfer.rangeStart(range) == piece.start else {
			let status = http?.statusCode ?? 0
			DispatchQueue.main.async {
				self.onFailed?(piece.id, SegmentedTransfer.Failure.httpStatus(status))
			}
			return
		}

		do {
			guard let saved = try _store(piece, from: location) else { return }
			// The last piece of this download: the file is complete.
			if saved.isComplete {
				DispatchQueue.main.async { self.onFinished?(piece.id) }
			}
		} catch {
			DispatchQueue.main.async { self.onFailed?(piece.id, error) }
		}
	}

	func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
		guard let error, let piece = Self._piece(of: task) else { return }
		_written[task.taskIdentifier] = nil
		// Cancelled on purpose (paused, cancelled, or continued in Ofuq): nothing to report.
		if (error as NSError).code == NSURLErrorCancelled { return }
		DispatchQueue.main.async { self.onFailed?(piece.id, error) }
	}

	func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
		DispatchQueue.main.async {
			let handler = self._completionHandler
			self._completionHandler = nil
			handler?()
		}
	}
}
